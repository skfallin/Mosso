import CoreGraphics
import Foundation
import libwebp

/// Turns rendered frames into an animated WebP. The format stores every frame as a separate picture, so the room
/// under 500 KB comes from repainting only the 16×16 blocks that changed: the others stay transparent and keep showing
/// what was there before.
final class FrameEncoder: @unchecked Sendable {
    static let side = Limits.canvas
    static let block = 16
    static let grid = side / block
    static let failure = StickerError("Codifica WebP non riuscita.")
    /// Largest change, in brightness levels out of 255, that a block may skip.
    static let tolerance: Int32 = 4

    /// An output frame: the source frame it shows and the blocks it repaints.
    struct Step {
        let frame: Int
        let changed: [Bool]
    }

    /// YUV, a third of the memory of RGBA.
    private var pictures: [UnsafeMutablePointer<WebPPicture>] = []
    /// The part of the canvas the clip covers; outside it there are only transparent bars.
    private let x: Range<Int>, y: Range<Int>
    /// False when the source has transparency of its own: its frames then replace each other instead of adding up.
    private var isOpaque: Bool

    init(clip: CGRect) {
        func pixels(_ from: Double, _ to: Double) -> Range<Int> {
            let low = min(max(Int(from.rounded()), 0), Self.side)
            return low..<max(low, min(Int(to.rounded()), Self.side))
        }
        x = pixels(clip.minX, clip.maxX)
        y = pixels(clip.minY, clip.maxY)
        isOpaque = !x.isEmpty && !y.isEmpty
    }

    deinit {
        for picture in pictures { WebPPictureFree(picture); picture.deallocate() }
    }

    /// `pixels` is RGBA, not premultiplied.
    func add(_ pixels: Data) throws {
        let side = Self.side
        var pixels = pixels
        pixels.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt32.self)
            let alpha = UInt32(bigEndian: 0xFF)
            // The outermost pixels may be half covered, so they don't count.
            for r in y.dropFirst().dropLast() where isOpaque {
                for c in x.dropFirst().dropLast() where p[r * side + c] & alpha != alpha { isOpaque = false; break }
            }
            guard isOpaque else { return }
            // The bars continue the picture's edge under their transparency: a sharp border there would cost bytes and bleed in.
            for r in 0..<side {
                let row = min(max(r, y.lowerBound), y.upperBound - 1) * side
                if y.contains(r), x.count == side { continue }
                for c in 0..<side where !(y.contains(r) && x.contains(c)) {
                    p[r * side + c] = p[row + min(max(c, x.lowerBound), x.upperBound - 1)] | alpha
                }
            }
            for r in y { for c in x { p[r * side + c] |= alpha } }
        }
        let picture = UnsafeMutablePointer<WebPPicture>.allocate(capacity: 1)
        guard WebPPictureInit(picture) != 0 else { picture.deallocate(); throw Self.failure }
        pictures.append(picture)
        picture.pointee.width = Int32(side)
        picture.pointee.height = Int32(side)
        let imported = pixels.withUnsafeBytes {
            WebPPictureImportRGBA(picture, $0.bindMemory(to: UInt8.self).baseAddress, Int32(side * 4))
        }
        guard imported != 0 else { throw Self.failure }
    }

    // MARK: What to repaint

    /// Goes through the chosen frames in order. A frame where nothing changed is left out: the one before lasts longer.
    func plan(_ frames: [Int]) -> [Step] {
        let g = Self.grid
        // The frame each block was last painted from. Comparing with it, not with the previous frame, stops slow changes from piling up.
        var painted = [Int](repeating: frames[0], count: g * g)
        var steps = [Step(frame: frames[0], changed: [Bool](repeating: true, count: g * g))]
        for frame in frames.dropFirst() {
            var changed = (0..<g * g).map { differs(painted[$0], frame, block: $0) }
            guard changed.contains(true) else { continue }
            if isOpaque {
                // Blocks with two changed neighbours follow them: fewer seams, for few bytes.
                let moved = changed
                for b in 0..<g * g where !moved[b] {
                    let around = [b % g > 0 && moved[b - 1], b % g < g - 1 && moved[b + 1], b >= g && moved[b - g], b < g * (g - 1) && moved[b + g]]
                    changed[b] = around.filter { $0 }.count >= 2
                }
            } else {
                let (columns, rows) = Self.bounds(changed)
                for r in rows { for c in columns { changed[r * g + c] = true } }
            }
            for b in 0..<g * g where changed[b] { painted[b] = frame }
            steps.append(Step(frame: frame, changed: changed))
        }
        return steps
    }

    private static func bounds(_ changed: [Bool]) -> (columns: Range<Int>, rows: Range<Int>) {
        let g = grid
        let columns = (0..<g).filter { c in (0..<g).contains { changed[$0 * g + c] } }
        let rows = (0..<g).filter { r in changed[r * g..<(r + 1) * g].contains(true) }
        return (columns[0]..<columns[columns.count - 1] + 1, rows[0]..<rows[rows.count - 1] + 1)
    }

    private func differs(_ first: Int, _ second: Int, block: Int) -> Bool {
        guard first != second else { return false }
        let a = pictures[first].pointee, b = pictures[second].pointee
        let column = block % Self.grid, row = block / Self.grid
        if Self.differs(a.y, b.y, Int(a.y_stride), column, row, 16) || Self.differs(a.u, b.u, Int(a.uv_stride), column, row, 8)
            || Self.differs(a.v, b.v, Int(a.uv_stride), column, row, 8) { return true }
        // A frame without transparency has no alpha plane.
        guard a.a != nil || b.a != nil else { return false }
        guard let p = a.a, let q = b.a, a.a_stride == b.a_stride else { return true }
        return Self.differs(p, q, Int(a.a_stride), column, row, 16)
    }

    /// Looks at the average of each 4×4 square, so small movements count and grain doesn't, then at the block as a whole.
    private static func differs(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, _ stride: Int, _ column: Int, _ row: Int, _ size: Int) -> Bool {
        var energy: Int32 = 0
        for top in Swift.stride(from: row * size, to: (row + 1) * size, by: 4) {
            for left in Swift.stride(from: column * size, to: (column + 1) * size, by: 4) {
                var sum: Int32 = 0
                for r in top..<top + 4 {
                    for c in left..<left + 4 {
                        let d = Int32(a[r * stride + c]) - Int32(b[r * stride + c])
                        sum += d
                        energy += d * d
                    }
                }
                if abs(sum) > tolerance * 16 { return true }
            }
        }
        return energy > Int32(size * size) * 4 * tolerance * tolerance
    }

    // MARK: Encoding

    private struct Piece {
        let data: Data
        let x: Int, y: Int
        let blends: Bool
    }

    private func encode(_ step: Step, quality: Int) throws -> Piece {
        let g = Self.grid, n = Self.block
        let (columns, rows) = Self.bounds(step.changed)
        let source = pictures[step.frame].pointee
        let hasHoles = rows.contains { r in columns.contains { !step.changed[r * g + $0] } }
        let hasBars = x.count < Self.side || y.count < Self.side
        let hasAlpha = isOpaque ? hasHoles || hasBars : source.a != nil

        var picture = WebPPicture()
        guard WebPPictureInit(&picture) != 0 else { throw Self.failure }
        defer { WebPPictureFree(&picture) }
        picture.width = Int32(columns.count * n)
        picture.height = Int32(rows.count * n)
        picture.colorspace = hasAlpha ? WEBP_YUV420A : WEBP_YUV420
        guard WebPPictureAlloc(&picture) != 0 else { throw Self.failure }

        func copy(_ from: UnsafePointer<UInt8>, _ fromStride: Int32, _ to: UnsafeMutablePointer<UInt8>, _ toStride: Int32, _ size: Int) {
            for r in 0..<rows.count * size {
                memcpy(to + r * Int(toStride), from + (rows.lowerBound * size + r) * Int(fromStride) + columns.lowerBound * size, columns.count * size)
            }
            // Blocks nobody sees are flattened, except next to a visible one, where they would bleed into it.
            guard isOpaque, hasHoles else { return }
            for r in rows { for c in columns {
                let near = (max(r - 1, rows.lowerBound)...min(r + 1, rows.upperBound - 1)).contains { r in
                    (max(c - 1, columns.lowerBound)...min(c + 1, columns.upperBound - 1)).contains { step.changed[r * g + $0] }
                }
                if near { continue }
                let left = c - columns.lowerBound
                for line in 0..<size {
                    let p = to + ((r - rows.lowerBound) * size + line) * Int(toStride) + left * size
                    memset(p, Int32(left > 0 ? p[-1] : p[0]), size)
                }
            } }
        }
        copy(source.y, source.y_stride, picture.y, picture.y_stride, n)
        copy(source.u, source.uv_stride, picture.u, picture.uv_stride, n / 2)
        copy(source.v, source.uv_stride, picture.v, picture.uv_stride, n / 2)
        if hasAlpha {
            if isOpaque {
                for r in 0..<rows.count * n {
                    let line = rows.lowerBound * n + r
                    for c in 0..<columns.count * n {
                        let dot = columns.lowerBound * n + c
                        let isVisible = step.changed[line / n * g + dot / n] && y.contains(line) && x.contains(dot)
                        picture.a[r * Int(picture.a_stride) + c] = isVisible ? 255 : 0
                    }
                }
            } else {
                copy(source.a, source.a_stride, picture.a, picture.a_stride, n)
            }
        }

        var config = WebPConfig()
        guard WebPConfigInit(&config) != 0 else { throw Self.failure }
        config.quality = Float(quality)
        config.method = 4
        config.exact = isOpaque ? 1 : 0
        var writer = WebPMemoryWriter()
        WebPMemoryWriterInit(&writer)
        defer { WebPMemoryWriterClear(&writer) }
        picture.writer = WebPMemoryWrite
        let encoded = withUnsafeMutablePointer(to: &writer) {
            picture.custom_ptr = UnsafeMutableRawPointer($0)
            return WebPEncode(&config, &picture)
        }
        guard encoded != 0, let bytes = writer.mem else { throw Self.failure }
        return Piece(data: Data(bytes: bytes, count: writer.size), x: columns.lowerBound * n, y: rows.lowerBound * n, blends: isOpaque && hasAlpha)
    }

    /// Encodes the steps at `indices` on every core.
    private func encode(_ steps: [Step], at indices: [Int], quality: Int) throws -> [Piece] {
        // What never moves is painted once, by the first frame: the more there is of it, the better that frame should look.
        let repainted = steps.dropFirst().reduce(0) { $0 + $1.changed.filter { $0 }.count }
        let still = 1 - Double(repainted) / Double(max(1, steps.count - 1) * Self.grid * Self.grid)
        let firstQuality = quality + Int(Double(max(0, 88 - quality)) * still)
        var pieces = [Piece?](repeating: nil, count: indices.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: indices.count) { i in
            let piece = try? encode(steps[indices[i]], quality: indices[i] == 0 ? firstQuality : quality)
            lock.withLock { pieces[i] = piece }
        }
        return try pieces.map { piece in
            guard let piece else { throw Self.failure }
            return piece
        }
    }

    /// Size of the whole file, from a sample of its frames.
    func estimate(_ steps: [Step], quality: Int) throws -> Int {
        let every = max(1, (steps.count - 1) / 20)
        let sample = Array(Swift.stride(from: min(every, steps.count - 1), to: steps.count, by: every))
        let sizes = try encode(steps, at: [0] + sample, quality: quality).map { $0.data.count + 24 }
        return sizes[0] + sizes.dropFirst().reduce(0, +) * (steps.count - 1) / max(1, sample.count)
    }

    /// Size of each step.
    func sizes(_ steps: [Step], quality: Int) throws -> [Int] {
        try encode(steps, at: Array(steps.indices), quality: quality).map { $0.data.count + 24 }
    }

    /// `interval` is the time between two source frames, in milliseconds.
    func encode(_ steps: [Step], interval: Double, endMs: Int, quality: Int) throws -> Data {
        let pieces = try encode(steps, at: Array(steps.indices), quality: quality)
        let starts = steps.map { Int((Double($0.frame) * interval).rounded()) } + [endMs]
        guard let mux = WebPMuxNew() else { throw Self.failure }
        defer { WebPMuxDelete(mux) }
        for (i, piece) in pieces.enumerated() {
            try piece.data.withUnsafeBytes { raw in
                var frame = WebPMuxFrameInfo()
                frame.bitstream = WebPData(bytes: raw.bindMemory(to: UInt8.self).baseAddress, size: raw.count)
                frame.x_offset = Int32(piece.x)
                frame.y_offset = Int32(piece.y)
                frame.duration = Int32(starts[i + 1] - starts[i])
                frame.id = WEBP_CHUNK_ANMF
                frame.dispose_method = WEBP_MUX_DISPOSE_NONE
                frame.blend_method = piece.blends && i > 0 ? WEBP_MUX_BLEND : WEBP_MUX_NO_BLEND
                guard WebPMuxPushFrame(mux, &frame, 1) == WEBP_MUX_OK else { throw Self.failure }
            }
        }
        var params = WebPMuxAnimParams(bgcolor: 0, loop_count: 0)
        var out = WebPData()
        defer { WebPDataClear(&out) }
        guard WebPMuxSetCanvasSize(mux, Int32(Self.side), Int32(Self.side)) == WEBP_MUX_OK,
              WebPMuxSetAnimationParams(mux, &params) == WEBP_MUX_OK,
              WebPMuxAssemble(mux, &out) == WEBP_MUX_OK, let bytes = out.bytes else { throw Self.failure }
        return Data(bytes: bytes, count: out.size)
    }
}
