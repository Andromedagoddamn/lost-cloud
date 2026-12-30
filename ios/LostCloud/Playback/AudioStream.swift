import AVFoundation
import UniformTypeIdentifiers

/// A single session reuses connections across streams. Registration happens on
/// each stream's IO queue. Only the serial session delegate queue mutates a body.
private final class RangeSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = RangeSessionDelegate()

    struct Chunk {
        let response: HTTPURLResponse
        let total: Int
        let data: Data
    }

    private final class Transfer {
        let range: Range<Int>
        let knownSize: Int
        let validator: String?
        let finish: (Result<Chunk, Error>) -> Void
        var response: HTTPURLResponse?
        var total = 0
        var data = Data()

        init(range: Range<Int>, knownSize: Int, validator: String?, finish: @escaping (Result<Chunk, Error>) -> Void) {
            self.range = range
            self.knownSize = knownSize
            self.validator = validator
            self.finish = finish
        }
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]

    func register(
        _ task: URLSessionDataTask, range: Range<Int>, knownSize: Int, validator: String?,
        finish: @escaping (Result<Chunk, Error>) -> Void
    ) {
        let transfer = Transfer(range: range, knownSize: knownSize, validator: validator, finish: finish)
        lock.lock()
        transfers[task.taskIdentifier] = transfer
        lock.unlock()
    }

    private func transfer(for task: URLSessionTask, remove: Bool = false) -> Transfer? {
        lock.lock()
        defer { lock.unlock() }
        return remove ? transfers.removeValue(forKey: task.taskIdentifier) : transfers[task.taskIdentifier]
    }

    private func reject(_ task: URLSessionDataTask) {
        transfer(for: task, remove: true)?.finish(.failure(URLError(.badServerResponse)))
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let transfer = transfer(for: dataTask), transfer.response == nil,
              let http = response as? HTTPURLResponse,
              let total = AudioRangeResponse.validate(
                statusCode: http.statusCode,
                contentLength: http.expectedContentLength,
                contentRange: http.value(forHTTPHeaderField: "Content-Range"),
                expectedStart: transfer.range.lowerBound,
                maxBytes: transfer.range.count
              ),
              transfer.knownSize == 0 || transfer.knownSize == total,
              transfer.validator == nil || transfer.validator == http.value(forHTTPHeaderField: "ETag")
        else {
            completionHandler(.cancel)
            reject(dataTask)
            return
        }
        transfer.response = http
        transfer.total = total
        transfer.data.reserveCapacity(Int(http.expectedContentLength))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = transfer(for: dataTask), let response = transfer.response,
              data.count <= AudioRanges.block - transfer.data.count,
              data.count <= Int(response.expectedContentLength) - transfer.data.count else {
            dataTask.cancel()
            reject(dataTask)
            return
        }
        transfer.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = transfer(for: task, remove: true) else { return }
        if let error {
            transfer.finish(.failure(error))
        } else if let response = transfer.response, transfer.data.count == Int(response.expectedContentLength) {
            transfer.finish(.success(Chunk(response: response, total: transfer.total, data: transfer.data)))
        } else {
            transfer.finish(.failure(URLError(.badServerResponse)))
        }
    }
}

/// AVFoundation and the offline writer consume the same sparse file. All
/// requests and file offsets are serialized on `io`. A seek never creates holes
/// that can be mistaken for downloaded audio.
final class AudioStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let io = DispatchQueue(label: "LostCloud.audio.io", qos: .userInitiated)
    private let source: URL
    private let file: URL
    private var handle: FileHandle?
    private var pending: [AVAssetResourceLoadingRequest] = []
    private var ranges = AudioRanges()
    private var latestChunk: (range: Range<Int>, data: Data)?
    private var transfer: URLSessionDataTask?
    private var response: HTTPURLResponse?
    private var validator: String?
    private var failure: Error?
    private var completed = false
    @MainActor private var cachedAsset: AVURLAsset?
    @MainActor var acceptsSave = true
    private let completion: (AudioStream, URL, HTTPURLResponse) -> Void
    private let onFailure: (AudioStream, Error) -> Void

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: RangeSessionDelegate.shared, delegateQueue: nil)
    }()

    init(
        source: URL,
        onFailure: @escaping (AudioStream, Error) -> Void,
        completion: @escaping (AudioStream, URL, HTTPURLResponse) -> Void
    ) {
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

    @MainActor
    func makeAsset() -> AVURLAsset {
        if let cachedAsset { return cachedAsset }
        var components = URLComponents(url: source, resolvingAgainstBaseURL: false)
        components?.scheme = "lostcloud"
        let assetURL = components?.url ?? source
        let asset = AVURLAsset(url: assetURL)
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

    func resourceLoader(
        _ loader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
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
            let end = data.requestsAllDataToEndOfResource
                ? length
                : data.requestedOffset + min(length - data.requestedOffset, Int64(data.requestedLength))
            var offset = max(data.requestedOffset, data.currentOffset)
            while offset < end {
                let count = min(Int(end - offset), ranges.available(at: Int(offset)))
                guard count > 0 else { return false }
                // available(at:) stops at the block boundary even across adjacent cached blocks.
                if let chunk = latestChunk, chunk.range.contains(Int(offset)),
                   Int(offset) + count <= chunk.range.upperBound {
                    let start = Int(offset) - chunk.range.lowerBound
                    data.respond(with: chunk.data[start..<(start + count)])
                } else {
                    let fh = try ensureHandle()
                    try fh.seek(toOffset: UInt64(offset))
                    guard let bytes = try fh.read(upToCount: count), bytes.count == count else {
                        throw URLError(.cannotOpenFile)
                    }
                    data.respond(with: bytes)
                }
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
        } catch {
            fail(error)
        }
    }

    private func fetch(_ range: Range<Int>, retry: Bool) {
        var request = URLRequest(url: source)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let validator { request.setValue(validator, forHTTPHeaderField: "If-Match") }
        let task = Self.session.dataTask(with: request)
        RangeSessionDelegate.shared.register(
            task, range: range, knownSize: ranges.size, validator: validator
        ) { [weak self] result in
            self?.io.async { [weak self] in
                guard let self, self.failure == nil else { return }
                self.transfer = nil
                switch result {
                case .failure(let error):
                    let code = (error as? URLError)?.code
                    if retry && code != .cancelled && code != .badServerResponse {
                        self.fetch(range, retry: false)
                    } else {
                        self.fail(error)
                    }
                case .success(let chunk):
                    do {
                        try self.cache(chunk, at: range.lowerBound)
                        self.pump()
                    } catch {
                        self.fail(error)
                    }
                }
            }
        }
        transfer = task
        task.resume()
    }

    private func cache(_ chunk: RangeSessionDelegate.Chunk, at offset: Int) throws {
        if response == nil {
            response = chunk.response
            if let tag = chunk.response.value(forHTTPHeaderField: "ETag"), !tag.hasPrefix("W/") {
                validator = tag
            }
        }
        let fh = try ensureHandle()
        if ranges.size == 0,
           let available = try? file.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           available < chunk.total + (128 << 20) {
            throw URLError(.cannotWriteToFile)
        }
        try fh.seek(toOffset: UInt64(offset))
        try fh.write(contentsOf: chunk.data)
        let received = offset..<(offset + chunk.data.count)
        try ranges.record(received, total: chunk.total)
        latestChunk = (received, chunk.data)
        if ranges.complete && !completed {
            completed = true
            completion(self, file, chunk.response)
        }
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        latestChunk = nil
        transfer?.cancel()
        transfer = nil
        for request in pending where !request.isCancelled && !request.isFinished {
            request.finishLoading(with: error)
        }
        pending.removeAll()
        if !completed { onFailure(self, error) }
    }
}
