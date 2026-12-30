import Foundation

@main
struct PlayerLayoutTests {
    static func main() {
        for overflow: CGFloat in [0, 1, 1.5, 2, 32, 500] {
            let period = PlayerMarqueeMath.cycleDuration(overflow: overflow)
            precondition(PlayerMarqueeMath.offset(elapsed: period, overflow: overflow) == 0)
            precondition(PlayerMarqueeMath.offset(elapsed: period * 0.1, overflow: overflow) == 0)
            precondition(PlayerMarqueeMath.offset(elapsed: -1, overflow: overflow) == 0)
            precondition(PlayerMarqueeMath.offset(elapsed: .nan, overflow: overflow) == 0)
            precondition(PlayerMarqueeMath.offset(elapsed: .infinity, overflow: overflow) == 0)
            let end = PlayerMarqueeMath.offset(elapsed: period * 0.5, overflow: overflow)
            precondition(end == (overflow > 1.5 ? -(overflow + 24) : 0))
            if overflow > 1.5 {
                let midForward = PlayerMarqueeMath.offset(elapsed: period * 0.285, overflow: overflow)
                let midReturn = PlayerMarqueeMath.offset(elapsed: period * 0.77, overflow: overflow)
                precondition(midForward < 0 && midForward > end)
                precondition(midReturn < 0 && midReturn > end)
                precondition(PlayerMarqueeMath.offset(elapsed: period * 0.96, overflow: overflow) == 0)
                let customEnd = PlayerMarqueeMath.offset(elapsed: period * 0.5, overflow: overflow, trailingPadding: 10)
                precondition(customEnd == -(overflow + 10))
            } else {
                precondition(period == 0)
            }
        }
        for (w, h) in [(320,548),(375,647),(390,763),(430,839),(568,320),(667,375),(724,354),(1024,728)] {
            for error in [true, false] {
                for twoLines in [true, false] {
                    let layout = PlayerExpandedLayout(size: CGSize(width: w, height: h),
                        titleSize: 25, artistSize: 18, hasError: error, twoLines: twoLines)
                    precondition(layout.artY - layout.artSize / 2 >= layout.topBarY + 22)
                    precondition(layout.extrasY + 22 <= CGFloat(h))
                    precondition(layout.transportY + 27 <= layout.extrasY - 22)
                    precondition(layout.detailX + layout.detailWidth / 2 <= CGFloat(w))
                    precondition(layout.progressY + 23 <= layout.transportY - 27)
                }
            }
        }
        print("Player geometry and title motion OK")
    }
}
