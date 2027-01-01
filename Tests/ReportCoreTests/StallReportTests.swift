import Testing
@testable import ReportCore

@Suite struct StallReportTests {
    private func frame(_ symbol: String?, _ image: String = "RunTime") -> CrashReport.Frame {
        .init(image: image, symbol: symbol, location: nil, offset: 16, inApp: image == "RunTime")
    }

    @Test func busiestPlaceComesFirst() {
        let draw = [frame("memcpy", "libsystem"), frame("draw()"), frame("main")]
        let load = [frame("load()"), frame("open()"), frame("main")]
        let line = StallReport.line(screen: "러너", seconds: 1.52, samples: [load, draw, draw], system: "시스템: 정상")
        #expect(line == "러너 1.5초 · 3번 뜸: 2번 draw() (libsystem) | 1번 load() ← open() · 시스템: 정상")
    }

    @Test func sameCountsKeepTheOrderTheyHappened() {
        let line = StallReport.line(screen: "러너", seconds: 1, samples: [[frame("b()")], [frame("a()")]], system: nil)
        #expect(line == "러너 1.0초 · 2번 뜸: 1번 b() | 1번 a()")
    }

    @Test func samplesWithoutAppCodeShowTheSystemFrames() {
        #expect(StallReport.place([frame("x", "QuartzCore"), frame(nil, "AppKit"), frame("main")])
            == "앱 코드 없음: QuartzCore x ← AppKit ?")
        #expect(StallReport.place([]) == "앱 코드 없음: ")
    }

    @Test func longNamesAreCut() {
        #expect(StallReport.place([frame(String(repeating: "a", count: 500))]).count == 121)
    }

    @Test func privateNamesLoseTheFileHash() {
        #expect(StallReport.place([frame("AppDelegate.(showMain in _D625C056E5641883815ACC8E322598D2)(MainPage) -> ()")])
            == "AppDelegate.showMain(MainPage) -> ()")
    }
}
