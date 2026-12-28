import Testing
@testable import SearchCore

@Suite struct JosaTests {
    @Test func followsTheFinalConsonant() {
        #expect(Josa.of("토끼", .eul) == "를" && Josa.of("공룡", .eul) == "을")
        #expect(Josa.of("나", .i) == "가" && Josa.of("홍길동", .i) == "이")
        #expect(Josa.of("진척률", .eun) == "은" && Josa.of("담당자", .eun) == "는")
    }

    @Test func roSkipsEuAfterRieul() {
        #expect(Josa.of("할일", .ro) == "로" && Josa.of("완료", .ro) == "로" && Josa.of("처리중", .ro) == "으로")
    }

    @Test func readsDigitsAndLooksPastClosingMarks() {
        #expect(Josa.of("버전 3", .eul) == "을" && Josa.of("버전 2", .eul) == "를" && Josa.of("7", .ro) == "로")
        #expect(Josa.of("처리중 (검토)", .ro) == "로")
    }

    @Test func unknownReadingKeepsBoth() {
        #expect(Josa.of("Snoopy", .eul) == "을(를)" && Josa.of("Kim", .i) == "이(가)" && Josa.of("Done", .ro) == "(으)로")
        #expect(Josa.of("", .eun) == "은(는)")
    }
}
