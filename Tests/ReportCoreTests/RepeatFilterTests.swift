import Foundation
import Testing
@testable import ReportCore

@Suite struct RepeatFilterTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func repeatsAreWrittenOnceInAWhileWithTheCount() {
        var filter = RepeatFilter()
        var written: [String] = []
        // 5분마다 7시간
        for step in 0..<84 {
            if let text = filter.pass("응답 없음", at: start.addingTimeInterval(Double(step) * 300)) { written.append(text) }
        }
        #expect(written == ["응답 없음", "응답 없음 (앞서 71번 되풀이)"])
    }

    @Test func otherMessagesAndQuietPeriodsPassThrough() {
        var filter = RepeatFilter()
        #expect(filter.pass("가", at: start) == "가")
        #expect(filter.pass("나", at: start.addingTimeInterval(1)) == "나")
        #expect(filter.pass("가", at: start.addingTimeInterval(2)) == nil)
        #expect(filter.pass("가", at: start.addingTimeInterval(2 + 3600)) == "가 (앞서 1번 되풀이)")
    }
}
