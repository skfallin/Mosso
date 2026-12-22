import StickerKit
import SwiftUI

/// Maps seconds to points for whatever part of the media is on screen.
struct TimeScale {
    /// Time at the left edge; negative when the media starts further right.
    var origin: Double
    var pointsPerSecond: Double
    func x(_ time: Double) -> CGFloat { (time - origin) * pointsPerSecond }
    func time(_ x: CGFloat) -> Double { origin + x / pointsPerSecond }
}

/// Chooses a piece of a video or a sound. The piece sits in a frame with two handles; ten seconds fill the width,
/// so a longer media slides under the frame, and a map of the whole of it appears below.
/// A handle pushed towards the edge pulls the film along, so one drag reaches the longest piece.
struct RangeTimeline<Strip: View>: View {
    let name: String
    let range: ClipRange
    let duration: Double
    let limits: ClosedRange<Double>
    var dimsOutside = true
    let playhead: () -> Double?
    /// The new range and the moment under the finger.
    let onChange: (ClipRange, Double) -> Void
    let onEnd: () -> Void
    @ViewBuilder let strip: (TimeScale) -> Strip

    private enum Part { case start, end, all }
    @State private var drag: (part: Part, range: ClipRange, origin: Double, room: Double)?
    /// How far the film slid under the handle being dragged, in points.
    @State private var slid = 0.0
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let height: CGFloat = 60
    private let inset: CGFloat = 28
    private let handleWidth: CGFloat = 16
    private var isLong: Bool { duration > Limits.maxDuration }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                let pps = max(1, geo.size.width - 2 * inset) / max(min(duration, Limits.maxDuration), 0.01)
                Sliding(origin: origin(width: geo.size.width, pps: pps)) { origin in
                    stage(TimeScale(origin: origin, pointsPerSecond: pps), width: geo.size.width)
                }
                .contentShape(.rect)
                .gesture(mainDrag(width: geo.size.width, pps: pps))
            }
            .frame(height: height)
            if isLong { map.frame(height: 26).padding(.horizontal, 16) }
        }
        .onChange(of: touching) { _, now in
            // Also runs when the system takes the touch away, which skips onEnded.
            guard !now, drag != nil else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { drag = nil; slid = 0 }
            onEnd()
        }
        .sensoryFeedback(.selection, trigger: drag == nil) { _, idle in !idle }
        .accessibilityElement(children: .contain)
    }

    private func origin(width: CGFloat, pps: Double) -> Double {
        guard isLong else { return -inset / pps }
        // While a handle moves it stays under the finger, whatever the length.
        if let drag, drag.part != .all { return drag.origin + slid / pps }
        return range.start + range.length / 2 - width / 2 / pps
    }

    private func stage(_ scale: TimeScale, width: CGFloat) -> some View {
        let x0 = scale.x(range.start), x1 = scale.x(range.end)
        return ZStack(alignment: .topLeading) {
            strip(scale).frame(width: width, height: height)
            if dimsOutside {
                Rectangle().fill(Color(.systemBackground).opacity(0.4)).frame(width: max(0, x0), height: height)
                Rectangle().fill(Color(.systemBackground).opacity(0.4)).frame(width: max(0, width - x1), height: height).offset(x: x1)
            }
            TimelineView(.animation) { _ in
                if let t = playhead(), t >= range.start, t <= range.end {
                    Capsule().fill(.white).frame(width: 3, height: height - 8)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .offset(x: scale.x(t) - 1.5, y: 4)
                }
            }
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.accent, lineWidth: 3)
                .frame(width: max(x1 - x0, 1) + handleWidth, height: height - 3)
                .offset(x: x0 - handleWidth / 2, y: 1.5)
            handle(leading: true).offset(x: x0 - handleWidth)
            handle(leading: false).offset(x: x1)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityRepresentation { accessibleControls }
    }

    private func handle(leading: Bool) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: leading ? 10 : 0, bottomLeadingRadius: leading ? 10 : 0,
                               bottomTrailingRadius: leading ? 0 : 10, topTrailingRadius: leading ? 0 : 10)
            .fill(Color.accent)
            .frame(width: handleWidth, height: height)
            .overlay { Capsule().fill(.white).frame(width: 3, height: 20) }
    }

    private func mainDrag(width: CGFloat, pps: Double) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                if drag == nil {
                    let scale = TimeScale(origin: origin(width: width, pps: pps), pointsPerSecond: pps)
                    let part = part(at: value.startLocation.x, scale)
                    // The handle stops where a ten-second piece would, and the finger must not run off the screen.
                    let room = part == .start ? min(scale.x(range.start) - inset, value.startLocation.x - 8)
                        : min(width - inset - scale.x(range.end), width - 8 - value.startLocation.x)
                    drag = (part, range, scale.origin, max(0, room))
                }
                guard let drag else { return }
                var dt = value.translation.width / pps
                if isLong, drag.part != .all {
                    let side: Double = drag.part == .start ? -1 : 1
                    let available = drag.part == .start ? drag.range.start : duration - drag.range.end
                    let needed = min(limits.upperBound - drag.range.length, available) * pps
                    slid = side * ClipRange.filmShift(travel: side * value.translation.width, room: drag.room, needed: needed)
                    dt += slid / pps
                }
                switch drag.part {
                case .start:
                    let new = drag.range.withStart(drag.range.start + dt, limits: limits)
                    onChange(new, new.start)
                case .end:
                    let new = drag.range.withEnd(drag.range.end + dt, duration: duration, limits: limits)
                    onChange(new, new.end - 1 / 30)
                case .all:
                    // Long media: the film follows the finger under the frame. Short: the frame does, over the film.
                    let new = drag.range.moved(to: drag.range.start + (isLong ? -dt : dt), duration: duration)
                    onChange(new, new.start)
                }
            }
    }

    private func part(at x: CGFloat, _ scale: TimeScale) -> Part {
        let x0 = scale.x(range.start), x1 = scale.x(range.end)
        let inside = min(12, (x1 - x0) / 3)
        if x > x0 - 34, x < x0 + inside { return .start }
        if x < x1 + 34, x > x1 - inside { return .end }
        return .all
    }

    /// The whole media: drag or tap to jump anywhere.
    private var map: some View {
        GeometryReader { geo in
            let scale = TimeScale(origin: 0, pointsPerSecond: geo.size.width / duration)
            let boxWidth = max(10, range.length * scale.pointsPerSecond)
            ZStack(alignment: .topLeading) {
                strip(scale)
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.accent, lineWidth: 3)
                    .frame(width: boxWidth, height: geo.size.height + 6)
                    .offset(x: min(scale.x(range.start), geo.size.width - boxWidth), y: -3)
            }
            .contentShape(.rect.inset(by: -9))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { value in
                        if drag == nil { drag = (.all, range, 0, 0) }
                        let new = range.moved(to: scale.time(value.location.x) - range.length / 2, duration: duration)
                        onChange(new, new.start)
                    }
            )
        }
        .accessibilityHidden(true)
    }

    private var accessibleControls: some View {
        VStack {
            adjustable("Posizione del tratto, \(name)", value: "da \(range.start.seconds) a \(range.end.seconds)") {
                range.moved(to: range.start + $0 * 5, duration: duration)
            }
            adjustable("Inizio, \(name)", value: range.start.seconds) { range.withStart(range.start + $0, limits: limits) }
            adjustable("Fine, \(name)", value: range.end.seconds) { range.withEnd(range.end + $0, duration: duration, limits: limits) }
        }
    }

    private func adjustable(_ label: String, value: String, change: @escaping (Double) -> ClipRange) -> some View {
        Color.clear
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(value)
            .accessibilityAdjustableAction { direction in
                let new = change(direction == .increment ? 0.1 : -0.1)
                onChange(new, new.start)
                onEnd()
            }
    }
}

/// Redraws its content at every step while the origin animates.
private struct Sliding<Content: View>: View, Animatable {
    var origin: Double
    let content: (Double) -> Content
    var animatableData: Double { get { origin } set { origin = newValue } }
    var body: some View { content(origin) }
}

/// The frames of the video, side by side.
struct FilmStrip: View {
    let model: EditorModel
    let scale: TimeScale

    var body: some View {
        Canvas { ctx, size in
            let duration = model.source.duration
            let film = CGRect(x: scale.x(0), y: 0, width: duration * scale.pointsPerSecond, height: size.height)
            ctx.clip(to: Path(roundedRect: film, cornerRadius: 6))
            ctx.fill(Path(film), with: .color(Color(.tertiarySystemFill)))
            // Tiles about as wide as they are tall, on the times the frames were read at.
            let step = model.thumbnailStep
            let tile = step * max(1, (size.height * 0.8 / scale.pointsPerSecond / step).rounded())
            var index = max(0, Int(scale.origin / tile))
            while Double(index) * tile < min(duration, scale.time(size.width)) {
                let start = Double(index) * tile
                let rect = CGRect(x: scale.x(start), y: 0, width: tile * scale.pointsPerSecond - 1, height: size.height)
                if let image = model.thumbnail(at: start + tile / 2) {
                    let k = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
                    let w = CGFloat(image.width) * k, h = CGFloat(image.height) * k
                    var cell = ctx
                    cell.clip(to: Path(rect))
                    cell.draw(Image(decorative: image, scale: 1), in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
                }
                index += 1
            }
        }
    }
}

/// The loudness of the sound, coloured where it is chosen.
struct WaveStrip: View {
    let waveform: Waveform?
    let duration: Double
    let range: ClipRange
    let scale: TimeScale

    var body: some View {
        Canvas { ctx, size in
            let area = CGRect(x: scale.x(0), y: 0, width: duration * scale.pointsPerSecond, height: size.height)
            ctx.fill(Path(roundedRect: area, cornerRadius: 6), with: .color(Color(.tertiarySystemFill)))
            guard let waveform, !waveform.peaks.isEmpty else { return }
            let group = max(1, Int((3.5 / (scale.pointsPerSecond / waveform.perSecond)).rounded()))
            let seconds = Double(group) / waveform.perSecond
            var index = max(0, Int(scale.origin / seconds))
            while index * group < waveform.peaks.count, Double(index) * seconds < scale.time(size.width) {
                let peak = waveform.peaks[index * group..<min((index + 1) * group, waveform.peaks.count)].max() ?? 0
                let h = max(2, CGFloat(peak / waveform.loudest) * (size.height - 12))
                let start = Double(index) * seconds
                let bar = CGRect(x: scale.x(start) + 0.5, y: (size.height - h) / 2, width: max(1.5, seconds * scale.pointsPerSecond - 1.5), height: h)
                let chosen = start + seconds / 2 >= range.start && start + seconds / 2 <= range.end
                ctx.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(chosen ? .accent : Color(.systemGray)))
                index += 1
            }
        }
    }
}
