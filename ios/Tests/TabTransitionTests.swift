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
                    let slide = motion!
                    precondition(slide.duration <= 0.24)
                    precondition(TabSlide.progress(at: 0) == 0 && TabSlide.progress(at: 1) == 1)
                    for hz in [60, 120] {
                        let frames = CGFloat(hz) * CGFloat(slide.duration)
                        precondition(TabSlide.progress(at: 1 / frames) > 0.06)
                        var previous: CGFloat = 0
                        for tick in 1...Int(ceil(frames)) {
                            let p = TabSlide.progress(at: CGFloat(tick) / frames)
                            precondition(p > previous && p <= 1)
                            previous = p
                        }
                    }
                    precondition(slide.style == (to == 3 ? .openSettings : from == 3 ? .closeSettings : .prism))
                    for width: CGFloat in [320, 393, 430, 852, 1024, 1366] {
                        precondition(slide.poses(at: 0, width: width).outgoing == TabSlide.Pose())
                        precondition(slide.poses(at: 1, width: width).incoming == TabSlide.Pose())
                        let mid = slide.poses(at: 0.5, width: width)
                        precondition((mid.incoming.x > 0) == (rtl ? from > to : from < to))
                        precondition(abs(mid.fringe) == (slide.style == .prism ? 1 : 0))
                        for i in 0...128 {
                            let t = CGFloat(i) / 128
                            let a = slide.poses(at: t, width: width)
                            let b = reverse.poses(at: 1 - t, width: width)
                            precondition(a.outgoing == b.incoming && a.incoming == b.outgoing)
                            precondition(a.fringe == -b.fringe)
                        }
                    }
                }
            }
        }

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
