import AVFoundation
import CoreGraphics
import Foundation

/// Photo-finish analysis of a race video along the finish line (Labs).
///
/// Every frame, the brightness of the picture is read at points along the neon line. Laid side by
/// side those columns make a photo-finish strip: time across, the line from end to end down.
/// Boats are then found as lasting changes against the water, lane by lane.
enum LineScan {
    struct Crossing: Equatable {
        /// Seconds into the video when the boat reached the line.
        let time: Double
        /// Where along the line it crossed, 0...1 from the line's first end.
        let from: Double
        let to: Double
    }

    struct Result {
        /// Seconds into the video of each column.
        let times: [Double]
        /// Points read along the line in each column.
        let points: Int
        /// Brightness, column after column (`times.count * points`).
        let luma: [UInt8]
        let crossings: [Crossing]
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Reads the strip under the line between `from` and `to` (seconds into the video).
    /// `line` ends are in 0...1 picture coordinates of the upright picture, top-left origin.
    static func scan(url: URL, line: (CGPoint, CGPoint), from: Double, to: Double, points: Int = 160,
                     progress: ((Double) -> Void)? = nil) async throws -> Result {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure(errorDescription: "The video has no picture.")
        }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let upright = CGRect(origin: .zero, size: size).applying(transform)
        let back = transform.inverted()
        // Where each point along the line falls in the stored (unrotated) frame.
        var spots: [(x: Int, y: Int)] = []
        for i in 0..<points {
            let f = Double(i) / Double(max(points - 1, 1))
            let u = line.0.x + (line.1.x - line.0.x) * f
            let v = line.0.y + (line.1.y - line.0.y) * f
            let p = CGPoint(x: upright.minX + u * upright.width, y: upright.minY + v * upright.height).applying(back)
            spots.append((min(max(0, Int(p.x)), Int(size.width) - 1), min(max(0, Int(p.y)), Int(size.height) - 1)))
        }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from), preferredTimescale: 240_000),
                                       end: CMTime(seconds: to, preferredTimescale: 240_000))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure(errorDescription: "Could not read the video.") }

        var frames: [(time: Double, column: [UInt8])] = []
        let span = max(0.001, to - from)
        while let sample = output.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            if let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) {
                let row = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
                let w = CVPixelBufferGetWidthOfPlane(pixels, 0), h = CVPixelBufferGetHeightOfPlane(pixels, 0)
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                var column = [UInt8](repeating: 0, count: points)
                for (i, s) in spots.enumerated() {
                    // A small 3x3 average steadies the reading against sensor noise.
                    var total = 0, count = 0
                    for dy in -1...1 {
                        let y = s.y + dy
                        guard y >= 0, y < h else { continue }
                        for dx in -1...1 {
                            let x = s.x + dx
                            guard x >= 0, x < w else { continue }
                            total += Int(bytes[y * row + x])
                            count += 1
                        }
                    }
                    column[i] = UInt8(total / max(count, 1))
                }
                frames.append((time, column))
            }
            CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
            if frames.count % 120 == 0 { progress?(min(1, (time - from) / span)) }
        }
        frames.sort { $0.time < $1.time }
        let times = frames.map(\.time)
        let luma = frames.flatMap(\.column)
        return Result(times: times, points: points, luma: luma,
                      crossings: findCrossings(times: times, points: points, luma: luma))
    }

    /// Boats crossing: lasting, sizeable changes against the water, found lane by lane.
    static func findCrossings(times: [Double], points: Int, luma: [UInt8]) -> [Crossing] {
        let n = times.count
        guard n > 30, points > 4 else { return [] }
        let rate = Double(n - 1) / max(0.001, times[n - 1] - times[0])

        // 1. Background water for each point, and how much it normally wobbles. First watch the water
        //    for half a second without judging, so ripples aren't mistaken for boats.
        let warmup = min(n - 1, max(10, Int(rate * 0.5)))
        var background = [Double](repeating: 0, count: points)
        var wobble = [Double](repeating: 0, count: points)
        for k in 0..<points {
            let values = (0..<warmup).map { Double(luma[$0 * points + k]) }
            let mean = values.reduce(0, +) / Double(values.count)
            background[k] = mean
            wobble[k] = max(3, values.map { abs($0 - mean) }.reduce(0, +) / Double(values.count))
        }
        var changed = [Bool](repeating: false, count: n * points)
        let learn = 1.0 / max(10, rate * 0.6)
        for t in warmup..<n {
            for k in 0..<points {
                let x = Double(luma[t * points + k])
                let difference = abs(x - background[k])
                let limit = max(16, 3.5 * wobble[k])
                if difference > limit {
                    changed[t * points + k] = true
                    background[k] += (x - background[k]) * learn * 0.05 // something is there: barely adapt
                } else {
                    background[k] += (x - background[k]) * learn
                    wobble[k] += (difference - wobble[k]) * learn
                }
            }
        }

        // 2. Join neighbouring changes (along the line, and across a frame or two of time) into shapes.
        var parent = Array(0..<(n * points))
        func find(_ a: Int) -> Int {
            var a = a
            while parent[a] != a { parent[a] = parent[parent[a]]; a = parent[a] }
            return a
        }
        func join(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }
        for t in 0..<n {
            for k in 0..<points where changed[t * points + k] {
                let i = t * points + k
                if k > 0, changed[i - 1] { join(i, i - 1) }
                for back in 1...2 where t - back >= 0 {
                    for dk in -1...1 {
                        let kk = k + dk
                        if kk >= 0, kk < points, changed[(t - back) * points + kk] { join(i, (t - back) * points + kk) }
                    }
                }
            }
        }

        // 3. Measure each shape: when it starts, how long it lasts, how much of the line it covers.
        struct Shape { var first = Int.max, last = 0, low = Int.max, high = 0, cells = 0; var perFrame: [Int: Int] = [:] }
        var shapes: [Int: Shape] = [:]
        for t in 0..<n {
            for k in 0..<points where changed[t * points + k] {
                let r = find(t * points + k)
                var s = shapes[r] ?? Shape()
                s.first = min(s.first, t); s.last = max(s.last, t)
                s.low = min(s.low, k); s.high = max(s.high, k)
                s.cells += 1
                s.perFrame[t, default: 0] += 1
                shapes[r] = s
            }
        }

        // 4. Keep boat-like shapes (lasting, wide); paddles and splashes are brief or thin.
        var found: [Crossing] = []
        for s in shapes.values {
            let duration = times[s.last] - times[s.first]
            let width = s.high - s.low + 1
            guard duration >= 0.12, Double(width) >= Double(points) * 0.06, s.cells >= 40 else { continue }
            // The bow: the first frame where the shape is properly there, not a blade tip ahead of it.
            let peak = s.perFrame.values.max() ?? 1
            let bow = (s.first...s.last).first { (s.perFrame[$0] ?? 0) >= max(2, Int(Double(peak) * 0.3)) } ?? s.first
            found.append(Crossing(time: times[bow], from: Double(s.low) / Double(points - 1),
                                  to: Double(s.high) / Double(points - 1)))
        }
        return found.sorted { $0.time < $1.time }
    }

    /// The strip as a picture: time left to right, the line from its first end at the top.
    static func stripImage(_ result: Result) -> CGImage? {
        let width = result.times.count, height = result.points
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        for t in 0..<width {
            for k in 0..<height { pixels[k * width + t] = result.luma[t * height + k] }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
