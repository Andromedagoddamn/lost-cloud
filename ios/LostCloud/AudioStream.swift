import AVFoundation
import UniformTypeIdentifiers

/// Reject ignored ranges before the full response can accumulate in RAM.
private final class RangeGuard: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = RangeGuard()
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let partial = (response as? HTTPURLResponse)?.statusCode == 206
        completionHandler(partial && response.expectedContentLength <= AudioRanges.block ? .allow : .cancel)
    }
}

/// AVFoundation and the offline writer consume the same sparse file. All
/// requests and file offsets are serialized on io. A seek never creates holes
/// that can be mistaken for downloaded audio.
final class AudioStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let io = DispatchQueue(label: "LostCloud.audio.io", qos: .userInitiated)
    private let source: URL
    private let file: URL
    private var handle: FileHandle?
    private var pending: [AVAssetResourceLoadingRequest] = []
    private var ranges = AudioRanges()
    private var transfer: URLSessionDataTask?
    private var response: HTTPURLResponse?
    private var validator: String?
    private var failure: Error?
    private var completed = false
    private var cachedAsset: AVURLAsset?
    // Owned by the main actor, which also registers manual saves and preload waiters.
    @MainActor var acceptsSave = true
    private let completion: (AudioStream, URL, HTTPURLResponse) -> Void
    private let onFailure: (AudioStream) -> Void
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: RangeGuard.shared, delegateQueue: nil)
    }()

    init(source: URL, onFailure: @escaping (AudioStream) -> Void, completion: @escaping (AudioStream, URL, HTTPURLResponse) -> Void) throws {
        self.source = source
        self.onFailure = onFailure
        self.completion = completion
        self.file = FileManager.default.temporaryDirectory.appendingPathComponent("lc-stream-" + UUID().uuidString)
        super.init()
    }

    deinit {
        transfer?.cancel()
        let closedHandle = handle
        let fileToRemove = file
        DispatchQueue.global(qos: .utility).async {
            try? closedHandle?.close()
            try? FileManager.default.removeItem(at: fileToRemove)
        }
    }

    private func ensureHandle() throws -> FileHandle {
        if let handle { return handle }
        try Data().write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
        let opened = try FileHandle(forUpdating: file)
        handle = opened
        return opened
    }

    func makeAsset() -> AVURLAsset {
        if let cachedAsset { return cachedAsset }
        var components = URLComponents(url: source, resolvingAgainstBaseURL: false)!
        components.scheme = "lostcloud"
        let asset = AVURLAsset(url: components.url!)
        asset.resourceLoader.setDelegate(self, queue: io)
        cachedAsset = asset
        return asset
    }

    /// Starts sequential 512 KB range preloading in the background even before
    /// an AVPlayerItem begins requesting bytes.
    func warm() {
        io.async { [weak self] in
            guard let self, self.failure == nil, !self.completed else { return }
            self.pump()
        }
    }

    func resourceLoader(_ loader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let failure { request.finishLoading(with: failure); return true }
        pending.append(request)
        pump()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        pending.removeAll { $0 === request }
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) throws -> Bool {
        if request.isCancelled || request.isFinished { return true }
        guard let response else { return false }
        if let info = request.contentInformationRequest {
            let mime = response.mimeType ?? ""
            info.contentType = UTType(mimeType: mime)?.identifier ?? UTType.audio.identifier
            info.contentLength = Int64(ranges.size)
            info.isByteRangeAccessSupported = true
        }
        if let data = request.dataRequest {
            let length = Int64(ranges.size)
            guard data.requestedOffset >= 0, data.requestedOffset <= length else {
                throw URLError(.badServerResponse)
            }
            let end = data.requestsAllDataToEndOfResource ? length :
                data.requestedOffset + min(length - data.requestedOffset, Int64(data.requestedLength))
            var offset = max(data.requestedOffset, data.currentOffset)
            while offset < end {
                let count = min(Int(end - offset), ranges.available(at: Int(offset)))
                guard count > 0 else { return false }
                let fh = try ensureHandle()
                try fh.seek(toOffset: UInt64(offset))
                guard let bytes = try fh.read(upToCount: count), bytes.count == count else {
                    throw URLError(.cannotOpenFile)
                }
                data.respond(with: bytes)
                offset += Int64(count)
            }
        }
        request.finishLoading()
        return true
    }

    private func pump() {
        do {
            var waiting: [AVAssetResourceLoadingRequest] = []
            for item in pending {
                if try !serve(item) { waiting.append(item) }
            }
            pending = waiting
            let offsets = pending.reversed().compactMap { $0.dataRequest.map { Int(max($0.currentOffset, $0.requestedOffset)) } }
            guard transfer == nil, let range = ranges.request(prioritizing: offsets) else { return }
            fetch(range, retry: true)
        } catch { fail(error) }
    }

    private func fetch(_ range: Range<Int>, retry: Bool) {
        var request = URLRequest(url: source)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let validator { request.setValue(validator, forHTTPHeaderField: "If-Match") }
        let task = Self.session.dataTask(with: request) { [weak self] data, reply, error in
            self?.io.async { [weak self] in
                guard let self, self.failure == nil else { return }
                self.transfer = nil
                if let error {
                    if retry && (error as? URLError)?.code != .cancelled {
                        self.fetch(range, retry: false)
                    } else { self.fail(error) }
                    return
                }
                do {
                    guard let reply = reply as? HTTPURLResponse, let data,
                          reply.statusCode == 206,
                          let header = reply.value(forHTTPHeaderField: "Content-Range"),
                          let total = Int(header.split(separator: "/").last ?? ""),
                          (1...AudioRanges.maximumSize).contains(total), data.count <= range.count,
                          header == "bytes \(range.lowerBound)-\(range.lowerBound + data.count - 1)/\(total)",
                          self.validator == nil || self.validator == reply.value(forHTTPHeaderField: "ETag")
                    else { throw URLError(.badServerResponse) }
                    if self.response == nil {
                        self.response = reply
                        if let tag = reply.value(forHTTPHeaderField: "ETag"), !tag.hasPrefix("W/") {
                            self.validator = tag
                        }
                    }
                    let fh = try self.ensureHandle()
                    if self.ranges.size == 0,
                       let available = try? self.file.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
                       available < total + (128 << 20) {
                        throw URLError(.cannotWriteToFile)
                    }
                    try fh.seek(toOffset: UInt64(range.lowerBound))
                    try fh.write(contentsOf: data)
                    try self.ranges.record(range.lowerBound..<(range.lowerBound + data.count), total: total)
                    if self.ranges.complete && !self.completed {
                        self.completed = true
                        self.completion(self, self.file, reply)
                    }
                    self.pump()
                } catch { self.fail(error) }
            }
        }
        transfer = task
        task.resume()
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        if !completed { onFailure(self) }
        failure = error
        transfer?.cancel()
        transfer = nil
        for request in pending where !request.isCancelled && !request.isFinished {
            request.finishLoading(with: error)
        }
        pending.removeAll()
    }
}
