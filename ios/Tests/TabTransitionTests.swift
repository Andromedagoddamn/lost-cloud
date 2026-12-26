import Foundation

@main
struct TabTransitionTests {
    static func main() {
        for from in 0..<4 {
            for to in 0..<4 {
                for rtl in [false, true] {
                    precondition(TabSlide(from: from, to: to, rightToLeft: rtl, reduceMotion: true) == nil)
                    let motion = TabSlide(from: from, to: to, rightToLeft: rtl, reduceMotion: false)
                    if from == to {
                        precondition(motion == nil)
                        continue
                    }
                    let reverse = TabSlide(from: to, to: from, rightToLeft: rtl, reduceMotion: false)!
                    for width: CGFloat in [320, 393, 430, 852, 1024, 1366] {
                        let travel = motion!.distance(width: width)
                        precondition(abs(travel) == width && reverse.distance(width: width) == -travel)
                        precondition((travel > 0) == (rtl ? from > to : from < to))
                    }
                }
            }
        }
        for hz in [30, 60, 90, 120] {
            var peak: CGFloat = 0
            var previous: CGFloat = 0
            var fading = false
            for frame in 0...Int(ceil(Double(hz) * TabSlide.duration)) {
                let t = Double(frame) / Double(hz) / TabSlide.duration
                let blur = TabSlide.blur(at: t)
                precondition(blur >= 0 && blur < 2)
                if blur < previous { fading = true }
                if fading { precondition(blur <= previous) }
                previous = blur
                peak = max(peak, blur)
            }
            precondition(peak > 1.5 && previous == 0)
        }
        precondition(TabSlide.blur(at: 0) == 0 && TabSlide.blur(at: 1) == 0)

        // Include cancellation back to the source, tapping the same tab again,
        // and a final tap that supersedes a previously queued destination.
        var selection = TabSelection()
        let frame = CGRect(x: 0, y: 680, width: 393, height: 76)
        precondition(selection.playerFrame(.zero, from: 0, selected: 0) == nil)
        precondition(selection.playerFrame(frame, from: 1, selected: 0) == nil)
        precondition(selection.playerFrame(frame, from: 0, selected: 0) == frame)
        for selected in 0..<4 {
            for taps in 0...40 {
                precondition(selection.shouldSelect((selected + 1) % 4))
                selection.begin()
                for tab in 0..<4 {
                    let moving = frame.offsetBy(dx: 160, dy: -75)
                    precondition(selection.playerFrame(moving, from: tab, selected: selected) == nil)
                }
                var last: Int?
                for i in 0..<taps {
                    let index = (i * 3 + selected) % 4
                    precondition(!selection.shouldSelect(index))
                    last = index
                }
                let next = selection.finish(selected: selected)
                precondition(selection.playerFrame(frame, from: selected, selected: selected) == frame)
                precondition(next == (last == selected ? nil : last))
                precondition(selection.shouldSelect(selected))
                selection.begin()
                precondition(selection.finish(selected: selected) == nil)
            }
        }
        print("Tab transition tests OK")
    }
}
