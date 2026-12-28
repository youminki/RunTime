import Foundation
import Testing
@testable import WindowKit

@MainActor @Suite struct AXPatienceTests {
    @Test func runsOutOnlyInsideTheLimit() {
        #expect(!AXPatience.isOut)
        let out = AXPatience.limited(total: 0.02, each: 0.01) {
            let before = AXPatience.isOut
            Thread.sleep(forTimeInterval: 0.04)
            return (before, AXPatience.isOut)
        }
        #expect(out == (false, true))
        #expect(!AXPatience.isOut)
    }

    @Test func nestedLimitKeepsTheOuterDeadline() {
        AXPatience.limited(total: 0.02, each: 0.01) {
            Thread.sleep(forTimeInterval: 0.04)
            #expect(AXPatience.limited(total: 10, each: 1) { AXPatience.isOut })
            // 안쪽이 끝나도 바깥 제한은 남는다
            #expect(AXPatience.isOut)
        }
    }

    @Test func spentPatienceDoesNotStopOtherThreads() async {
        let task = AXPatience.limited(total: 0, each: 0.01) {
            let done = DispatchSemaphore(value: 0)
            var out = true
            DispatchQueue.global().async { out = AXPatience.isOut; done.signal() }
            done.wait()
            return out
        }
        #expect(!task)
    }
}
