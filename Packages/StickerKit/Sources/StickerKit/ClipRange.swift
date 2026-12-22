/// A piece of a video or a sound, in seconds, and the edits a timeline makes to it.
public struct ClipRange: Codable, Equatable, Sendable {
    public var start: Double
    public var length: Double
    public var end: Double { start + length }

    public init(start: Double, length: Double) { self.start = start; self.length = length }

    /// Same length, elsewhere in the media.
    public func moved(to start: Double, duration: Double) -> ClipRange {
        ClipRange(start: min(max(start, 0), max(0, duration - length)), length: length)
    }

    /// The end stays where it is.
    public func withStart(_ start: Double, limits: ClosedRange<Double>) -> ClipRange {
        let s = min(max(start, 0, end - limits.upperBound), max(0, end - limits.lowerBound))
        return ClipRange(start: s, length: end - s)
    }

    /// The start stays where it is.
    public func withEnd(_ end: Double, duration: Double, limits: ClosedRange<Double>) -> ClipRange {
        let longest = min(limits.upperBound, duration - start)
        return ClipRange(start: start, length: min(max(end - start, limits.lowerBound), longest))
    }

    /// The part of it that fits in `longest` and in the media.
    public func capped(to longest: Double, duration: Double) -> ClipRange {
        ClipRange(start: start, length: min(length, longest, max(0, duration - start)))
    }

    /// How far the film slides under a handle dragged by `travel` points, so that it can still grow by `needed` points
    /// when only `room` points are left before the edge. The first half of the room is one to one, for fine choices.
    public static func filmShift(travel: Double, room: Double, needed: Double) -> Double {
        guard needed > room else { return 0 }
        let pushed = min(max(0, travel / max(room, 1) - 0.5) * 2, 1)
        return (needed - room) * pushed * pushed
    }
}
