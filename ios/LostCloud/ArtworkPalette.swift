import CoreGraphics
import SwiftUI
import UIKit

struct ArtworkRGB: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let r = min(1, max(0, red))
        let g = min(1, max(0, green))
        let b = min(1, max(0, blue))
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        var hue = 0.0
        if delta > 0.0001 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        let saturation = maxC > 0.0001 ? delta / maxC : 0
        return (hue, saturation, maxC)
    }
}

struct ArtworkPalette: Equatable, Sendable {
    let primary: ArtworkRGB
    let secondary: ArtworkRGB

    /// Produces restrained ambient glow colors tuned to preserve text and control contrast
    /// in both dark and light appearances.
    func ambientColors(for scheme: ColorScheme) -> (primary: Color, secondary: Color) {
        let p = primary.hsb
        let s = secondary.hsb

        if scheme == .dark {
            let pSat = p.saturation < 0.08 ? 0.05 : min(0.58, max(0.20, p.saturation * 0.78))
            let pBri = min(0.36, max(0.20, 0.22 + p.brightness * 0.16))
            let sSat = s.saturation < 0.08 ? 0.04 : min(0.48, max(0.16, s.saturation * 0.70))
            let sBri = min(0.26, max(0.13, 0.14 + s.brightness * 0.12))
            return (
                Color(hue: p.hue, saturation: pSat, brightness: pBri),
                Color(hue: s.hue, saturation: sSat, brightness: sBri)
            )
        } else {
            let pSat = p.saturation < 0.08 ? 0.04 : min(0.52, max(0.18, p.saturation * 0.68))
            let pBri = min(0.82, max(0.52, 0.56 + p.brightness * 0.24))
            let sSat = s.saturation < 0.08 ? 0.03 : min(0.42, max(0.14, s.saturation * 0.58))
            let sBri = min(0.84, max(0.56, 0.60 + s.brightness * 0.22))
            return (
                Color(hue: p.hue, saturation: pSat, brightness: pBri),
                Color(hue: s.hue, saturation: sSat, brightness: sBri)
            )
        }
    }
}

/// Extracts one or two dominant, muted tones from a downscaled 16x16 artwork sample off the main thread.
enum ArtworkPaletteExtractor {
    private struct Bucket {
        var weight = 0.0
        var r = 0.0
        var g = 0.0
        var b = 0.0

        mutating func add(r: Double, g: Double, b: Double, weight: Double) {
            self.weight += weight
            self.r += r * weight
            self.g += g * weight
            self.b += b * weight
        }

        var color: ArtworkRGB? {
            guard weight > 0 else { return nil }
            return ArtworkRGB(red: r / weight, green: g / weight, blue: b / weight)
        }
    }

    static func extract(from image: UIImage) -> ArtworkPalette? {
        guard let cgImage = image.cgImage else { return nil }
        return extract(from: cgImage)
    }

    static func extract(from cgImage: CGImage) -> ArtworkPalette? {
        let side = 16
        let bytesPerPixel = 4
        let bytesPerRow = side * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: side * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: colorSpace, bitmapInfo: bitmapInfo
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        let binCount = 12
        var hueBuckets = Array(repeating: Bucket(), count: binCount)
        var neutralBucket = Bucket()

        for offset in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            let alpha = Double(pixels[offset + 3]) / 255.0
            guard alpha > 0.5 else { continue }
            let r = min(1.0, Double(pixels[offset]) / 255.0 / alpha)
            let g = min(1.0, Double(pixels[offset + 1]) / 255.0 / alpha)
            let b = min(1.0, Double(pixels[offset + 2]) / 255.0 / alpha)

            let sample = ArtworkRGB(red: r, green: g, blue: b)
            let hsb = sample.hsb
            let midToneBias = max(0.18, 1.0 - abs(hsb.brightness - 0.50) * 1.15)

            if hsb.saturation < 0.12 {
                neutralBucket.add(r: r, g: g, b: b, weight: midToneBias)
            } else {
                let bin = min(binCount - 1, max(0, Int(hsb.hue * Double(binCount)) % binCount))
                let weight = (0.35 + hsb.saturation * 1.45) * midToneBias
                hueBuckets[bin].add(r: r, g: g, b: b, weight: weight)
            }
        }

        let rankedChromatic = hueBuckets.enumerated()
            .filter { $0.element.weight > 0.4 }
            .sorted { $0.element.weight > $1.element.weight }

        guard let best = rankedChromatic.first, let primary = best.element.color else {
            guard let neutral = neutralBucket.color else { return nil }
            let secondary = ArtworkRGB(
                red: max(0, neutral.red * 0.78),
                green: max(0, neutral.green * 0.78),
                blue: min(1, neutral.blue * 0.86 + 0.04)
            )
            return ArtworkPalette(primary: neutral, secondary: secondary)
        }

        let secondChoice = rankedChromatic.dropFirst().first { candidate in
            let distance = abs(candidate.offset - best.offset)
            let circular = min(distance, binCount - distance)
            return circular >= 2 && candidate.element.weight >= best.element.weight * 0.22
        }

        let secondary: ArtworkRGB
        if let chosen = secondChoice?.element.color {
            secondary = chosen
        } else {
            secondary = ArtworkRGB(
                red: max(0, primary.red * 0.72),
                green: max(0, primary.green * 0.72),
                blue: max(0, primary.blue * 0.78)
            )
        }
        return ArtworkPalette(primary: primary, secondary: secondary)
    }
}

/// Thread-safe synchronous RAM cache backed by an actor for deduplicated off-main extraction.
private final class ArtworkPaletteMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (palette: ArtworkPalette, stamp: UInt64)] = [:]
    private var tick: UInt64 = 0
    private let limit = 160

    func get(_ key: String) -> ArtworkPalette? {
        lock.lock(); defer { lock.unlock() }
        guard var entry = entries[key] else { return nil }
        tick &+= 1
        entry.stamp = tick
        entries[key] = entry
        return entry.palette
    }

    func set(_ palette: ArtworkPalette, for key: String) {
        lock.lock(); defer { lock.unlock() }
        tick &+= 1
        entries[key] = (palette, tick)
        guard entries.count > limit else { return }
        for (oldestKey, _) in entries.sorted(by: { $0.value.stamp < $1.value.stamp }).prefix(entries.count - limit + 16) {
            entries.removeValue(forKey: oldestKey)
        }
    }
}

actor ArtworkPaletteStore {
    static let shared = ArtworkPaletteStore()

    private struct Flight {
        let task: Task<ArtworkPalette?, Never>
        var users: Set<UUID>
    }

    nonisolated private static let memory = ArtworkPaletteMemory()
    private var flights: [String: Flight] = [:]

    nonisolated static func sourceKey(local: URL?, remote: URL?) -> String? {
        if let local { return "local:\(local.absoluteString)" }
        if let remote { return "remote:\(remote.absoluteString)" }
        return nil
    }

    nonisolated static func cached(local: URL?, remote: URL?) -> ArtworkPalette? {
        guard let key = sourceKey(local: local, remote: remote) else { return nil }
        return memory.get(key)
    }

    func palette(local: URL?, remote: URL?) async -> ArtworkPalette? {
        guard !Task.isCancelled, let key = Self.sourceKey(local: local, remote: remote) else { return nil }
        if let hit = Self.memory.get(key) { return hit }

        let user = UUID()
        let task: Task<ArtworkPalette?, Never>
        if var existing = flights[key] {
            existing.users.insert(user)
            flights[key] = existing
            task = existing.task
        } else {
            task = Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return nil }
                let image: UIImage?
                if let cached = ArtworkLoader.bestCachedImage(local: local, remote: remote, pixels: 192) {
                    image = cached
                } else {
                    image = await ArtworkLoader.image(local: local, remote: remote, pixels: 192, priority: .utility)
                }
                guard !Task.isCancelled, let image else { return nil }
                return ArtworkPaletteExtractor.extract(from: image)
            }
            flights[key] = Flight(task: task, users: [user])
        }

        return await withTaskCancellationHandler(operation: {
            let result = await task.value
            let cancelled = Task.isCancelled
            finish(key: key, user: user, palette: result, cancelled: cancelled)
            return cancelled ? nil : result
        }, onCancel: {
            Task { await self.finish(key: key, user: user, palette: nil, cancelled: true) }
        })
    }

    private func finish(key: String, user: UUID, palette: ArtworkPalette?, cancelled: Bool) {
        guard var flight = flights[key], flight.users.remove(user) != nil else { return }
        if !cancelled, let palette {
            Self.memory.set(palette, for: key)
        }
        if flight.users.isEmpty {
            if cancelled { flight.task.cancel() }
            flights.removeValue(forKey: key)
        } else {
            flights[key] = flight
        }
    }
}
