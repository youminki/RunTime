import Foundation
import Testing
@testable import HostsCore

// 예시 주소(RFC 5737)와 example 도메인만 쓴다
private let sample = """
##
# Host Database
##
127.0.0.1\tlocalhost
255.255.255.255\tbroadcasthost
::1             localhost
203.0.113.5 solo.example.com

## Local - Start ##
127.0.0.1 app.local #Local Site
- End ##
198.51.100.7 a.example.org b.example.org
#198.51.100.8 off.example.org
## other
198.51.100.7  a.example.org
198.51.100.9 a.example.org
191.168.10.40 typo.example.net

"""

@Suite struct HostsFileTests {
    @Test func readsAndWritesBackUnchanged() {
        #expect(HostsFile(sample).text == sample)
        #expect(HostsFile("a\nb").text == "a\nb")
        #expect(HostsFile("").text == "")
    }

    @Test func keepsSystemHeaderOutOfSections() {
        let file = HostsFile(sample)
        #expect(file.headerEnd == 6)
        let sections = file.sections
        #expect(sections.map(\.title) == [nil, "Local", nil, "other"])
        #expect(sections[2].items.map(\.name) == ["a.example.org", "b.example.org", "off.example.org"])
        #expect(sections[2].items.last?.enabled == false)
        #expect(sections[1].items.first?.note == "Local Site")
    }

    @Test func doesNotReadProseCommentsAsEntries() {
        #expect(HostsFile.parse("# 10.0.0.1 is gateway") == .comment("10.0.0.1 is gateway"))
        #expect(HostsFile.parse("192.168.1.300 a.example.com") == .invalid)
        #expect(HostsFile.parse("fe80::1%lo0 localhost") != .invalid)
        #expect(HostsFile.parse("fe80::1 v6.example.com") != .invalid)
    }

    @Test func togglesOneNameBySplittingTheLine() {
        var file = HostsFile(sample)
        let b = file.items.first { $0.name == "b.example.org" }!
        file.setEnabled(b, false)
        #expect(file.lines[b.line].raw == "198.51.100.7\ta.example.org")
        #expect(file.lines[b.line + 1].raw == "#198.51.100.7\tb.example.org")

        let solo = file.items.first { $0.name == "solo.example.com" }!
        file.setEnabled(solo, false)
        #expect(file.lines[solo.line].raw == "#203.0.113.5 solo.example.com")
        file.setEnabled(file.items.first { $0.name == "solo.example.com" }!, true)
        #expect(file.lines[solo.line].raw == "203.0.113.5 solo.example.com")
    }

    @Test func togglesWholeGroupWithoutSplittingLines() {
        var file = HostsFile(sample)
        let count = file.lines.count
        file.setEnabled(file.sections[2].items, false)
        #expect(file.sections[2].items.allSatisfy { !$0.enabled })
        #expect(file.sections[2].items.count == 3)
        #expect(file.lines.count == count)
        #expect(file.lines[11].raw == "#198.51.100.7 a.example.org b.example.org")
    }

    @Test func staleItemsFindTheirLineOrDoNothing() {
        var file = HostsFile(sample)
        let solo = file.items.first { $0.name == "solo.example.com" }!
        file.lines.insert(HostsFile.Line("203.0.113.99 pushed.example.com"), at: file.headerEnd)
        file.remove(solo)
        #expect(!file.items.contains { $0.name == "solo.example.com" })
        #expect(file.items.contains { $0.name == "pushed.example.com" })
        let before = file
        file.remove(solo)
        file.update(HostsFile.Item(line: 999, slot: 5, ip: "203.0.113.5", name: "gone.example.com", enabled: true, note: nil),
                    ip: "203.0.113.6", name: "x.example.com", note: nil)
        #expect(file == before)
    }

    @Test func notesCannotAddLines() {
        var file = HostsFile("127.0.0.1 localhost\n203.0.113.1 a.example.com\n")
        file.update(file.items[0], ip: "203.0.113.1", name: "a.example.com", note: "one\n203.0.113.66 evil.example.com")
        #expect(file.text == "127.0.0.1 localhost\n203.0.113.1\ta.example.com # one 203.0.113.66 evil.example.com\n")
    }

    @Test func addsToExistingOrNewGroup() {
        var file = HostsFile(sample)
        let pasted = HostsFile.records(fromPasted: "203.0.113.20 new.example.com x.example.com\nnot a line\n# memo")
        #expect(pasted.records.count == 1)
        #expect(pasted.skipped == ["not a line"])
        file.add(pasted.records, to: "Local")
        #expect(file.sections[1].items.map(\.name) == ["app.local", "new.example.com", "x.example.com"])

        file.add([.init(ip: "203.0.113.30", names: ["z.example.com"])], to: "새 묶음")
        #expect(file.sections.last?.title == "새 묶음")
        #expect(file.text.hasSuffix("\n\n## 새 묶음\n203.0.113.30\tz.example.com\n"))
    }

    @Test func removesAndUpdatesOneName() {
        var file = HostsFile(sample)
        file.remove(file.items.first { $0.name == "a.example.org" }!)
        #expect(file.items.first { $0.ip == "198.51.100.7" }?.name == "b.example.org")
        file.update(file.items.first { $0.name == "solo.example.com" }!, ip: "203.0.113.6", name: "solo.example.com", note: "메모")
        #expect(file.text.contains("203.0.113.6\tsolo.example.com # 메모\n"))
    }
}

@Suite struct HostsDoctorTests {
    @Test func findsProblems() {
        let issues = HostsDoctor.issues(in: HostsFile(sample))
        let kinds = issues.map(\.kind)
        #expect(kinds.contains(.brokenMarker))
        #expect(issues.contains { $0.kind == .duplicate && $0.line == 14 })
        #expect(issues.contains { $0.kind == .conflict && $0.line == 15 })
        #expect(issues.contains { $0.kind == .suspiciousIP && $0.message.contains("192.168.10.40") })
        #expect(issues.contains { $0.kind == .mdns })
        #expect(!issues.contains { $0.line < 6 })
    }

    /// 줄 옆 꼬리표는 그 줄, 그 이름에만 붙는다. 한 줄에 이름이 여럿이어도 다른 이름에 번지지 않는다.
    @Test func attachesIssuesToTheirItems() {
        let file = HostsFile(sample)
        let issues = HostsDoctor.issues(in: file)
        let items = file.sections.flatMap(\.items)
        func labels(_ name: String, line: Int) -> [String] {
            issues.filter { $0.concerns(line: line, name: name) }.map(\.label)
        }
        #expect(labels("a.example.org", line: 14) == ["중복"])
        #expect(labels("a.example.org", line: 15) == ["주소 충돌"])
        #expect(labels("typo.example.net", line: 16) == ["주소 오타?"])
        #expect(labels("b.example.org", line: 12).isEmpty)
        // 깨진 묶음 표시는 항목이 아니라 줄에 대한 것이라 어느 항목에도 붙지 않는다
        #expect(!items.contains { item in issues.contains { $0.kind == .brokenMarker && $0.concerns(line: item.line, name: item.name) } })
        // 숫자로 끝나는 주소 뒤에 조사를 붙이지 않는다 (191.168.10.40는 → 틀린 조사)
        #expect(issues.allSatisfy { !$0.message.contains(".40는") && !$0.message.contains(".40를") && !$0.message.contains(".7)과") })
    }

    @Test func cleanFileHasNoIssues() {
        #expect(HostsDoctor.issues(in: HostsFile("127.0.0.1 localhost\n203.0.113.1 a.example.com\n")).isEmpty)
    }
}

@Suite struct HostsFormatterTests {
    @Test func organizesWithoutChangingWhereNamesResolve() {
        let before = HostsFile(sample)
        let after = HostsFormatter.organized(before)
        #expect(after.text == """
        ##
        # Host Database
        ##
        127.0.0.1\tlocalhost
        255.255.255.255\tbroadcasthost
        ::1             localhost

        ## example.com
        203.0.113.5 solo.example.com

        ## Local
        127.0.0.1 app.local # Local Site

        ## example.org
        198.51.100.7  a.example.org
        198.51.100.7  b.example.org
        #198.51.100.8 off.example.org

        ## other
        191.168.10.40 typo.example.net
        198.51.100.9  a.example.org

        """)
        #expect(HostsFormatter.enabledAddresses(before) == HostsFormatter.enabledAddresses(after))
        let left = HostsDoctor.issues(in: after).filter(\.fixable)
        #expect(left.isEmpty)
        // 두 번 정리해도 같다
        #expect(HostsFormatter.organized(after).text == after.text)
    }

    @Test func keepsUnreadableLinesAsComments() {
        let after = HostsFormatter.organized(HostsFile("127.0.0.1 localhost\n## A\n203.0.113.1 a.example.com\noops\n"))
        #expect(after.text.hasSuffix("## A\n203.0.113.1 a.example.com\noops\n"))
    }

    @Test func keepsGroupNotesAndDotlessDisabledEntries() {
        let text = "127.0.0.1 localhost\n## Dev\n# VPN 필요\n203.0.113.1 a.example.com\n#203.0.113.5 nas\n"
        let file = HostsFile(text)
        #expect(file.sections.map(\.title) == ["Dev"])
        #expect(file.items.map(\.name) == ["a.example.com", "nas"])
        #expect(HostsFormatter.organized(file).text == "127.0.0.1 localhost\n\n## Dev\n# VPN 필요\n203.0.113.1  a.example.com\n#203.0.113.5 nas\n")
    }

    @Test func keepsCRLFAndTrailingDotEntriesWorking() {
        let file = HostsFile("127.0.0.1 localhost\r\n203.0.113.1 a.example.com\r\n203.0.113.2 b.example.com.\r\n")
        #expect(file.items.map(\.name) == ["a.example.com", "b.example.com."])
        #expect(HostsDoctor.issues(in: file).isEmpty)
        #expect(HostsFormatter.organized(file).text == "127.0.0.1 localhost\n\n## example.com\n203.0.113.1 a.example.com\n203.0.113.2 b.example.com.\n")
    }

    @Test func titlesEndingInEndAreNotMarkers() {
        #expect(!HostsFile.isEndMarker("Back-end"))
        #expect(!HostsFile.isEndMarker("Front end"))
        #expect(!HostsFile.isEndMarker("Weekend"))
        #expect(HostsFile.isEndMarker("Local - End ##"))
        #expect(HostsFile.isEndMarker("- End ##"))
        #expect(HostsFile.isEndMarker("END"))
        var file = HostsFile("127.0.0.1 localhost\n## Back-end\n203.0.113.1 a.example.com\n")
        #expect(file.sections.map(\.title) == ["Back-end"])
        file.add([.init(ip: "203.0.113.2", names: ["b.example.com"])], to: "Back-end")
        #expect(file.sections.count == 1)
    }

    @Test func diffStaysSmallForLargeFiles() {
        let big = (0..<50_000).map { "10.0.\($0 / 250).\($0 % 250) h\($0).example.com" }
        var edited = big
        edited[25_000] = "#" + edited[25_000]
        let changes = LineDiff.changes(from: big.joined(separator: "\n"), to: edited.joined(separator: "\n"))
        #expect(changes.count == 50_001)
        #expect(changes.filter { $0.kind != .same }.map(\.text) == [big[25_000], edited[25_000]])
        // 통째로 바뀐 판은 표를 만들지 않고 뺀 줄·더한 줄로 보인다
        let other = (0..<3000).map { "x\($0)" }.joined(separator: "\n")
        let rewritten = LineDiff.changes(from: big.prefix(3000).joined(separator: "\n"), to: other)
        #expect(rewritten.filter { $0.kind == .removed }.count == 3000)
    }

    @Test func diffMarksChangedLines() {
        let changes = LineDiff.changes(from: "a\nb\nc", to: "a\nx\nc")
        #expect(changes.map(\.kind) == [.same, .removed, .added, .same])
    }

    @Test func countsEditedLineOnce() {
        #expect(LineDiff.count(from: "a\nb\nc", to: "a\nb\nc") == 0)
        #expect(LineDiff.count(from: "a\nb\nc", to: "a\n#b\nc") == 1)
        #expect(LineDiff.count(from: "a\nb\nc\nd", to: "#a\nb\n#c\nd\ne") == 3)
        #expect(LineDiff.count(from: "a\nb\nc", to: "a\nc") == 1)
    }
}

@Suite struct HostsToolsTests {
    @Test func readsExpiryAndFindsExpired() {
        let file = HostsFile("127.0.0.1 localhost\n203.0.113.1 a.example.com # 2026-10-01 추가 · ~2026-10-27\n#203.0.113.2 b.example.com # ~2026-10-01\n203.0.113.3 c.example.com # ~2026-10-28\n")
        #expect(file.items.map(\.expiry) == ["2026-10-27", "2026-10-01", "2026-10-28"])
        #expect(file.expired(on: "2026-10-28").map(\.name) == ["a.example.com"])
    }

    @Test func switchesGroupAddressKeepingLayout() {
        var file = HostsFile("127.0.0.1 localhost\n## Dev\n203.0.113.1    a.example.com b.example.com\n203.0.113.1    c.example.com\n203.0.113.9    other.example.com\n## Prod\n203.0.113.1 z.example.com\n")
        let dev = file.sections[0].items
        file.replaceIP(in: dev, from: "203.0.113.1", to: "198.51.100.1")
        #expect(file.text == "127.0.0.1 localhost\n## Dev\n198.51.100.1    a.example.com b.example.com\n198.51.100.1    c.example.com\n203.0.113.9    other.example.com\n## Prod\n203.0.113.1 z.example.com\n")
        // 한 줄의 이름 일부만 고르면 그 이름만 떼어 바꾼다
        file.replaceIP(in: [file.sections[0].items[1]], from: "198.51.100.1", to: "203.0.113.50")
        #expect(file.sections[0].items.map(\.ip) == ["198.51.100.1", "203.0.113.50", "198.51.100.1", "203.0.113.9"])
    }

    @Test func swapsTwoAddressesWithoutMixing() {
        var file = HostsFile("## Dev\n203.0.113.1 a.example.com\n203.0.113.2 b.example.com c.example.com\n")
        let before = file.items
        file.replaceIP(in: before.filter { $0.ip == "203.0.113.1" }, from: "203.0.113.1", to: "203.0.113.2")
        file.replaceIP(in: before.filter { $0.ip == "203.0.113.2" }, from: "203.0.113.2", to: "203.0.113.1")
        #expect(file.items.map { "\($0.name)=\($0.ip)" } == ["a.example.com=203.0.113.2", "b.example.com=203.0.113.1", "c.example.com=203.0.113.1"])
    }

    @Test func ignoresImpossibleOrNonASCIIDates() {
        #expect(HostsFile.isDay("2028-02-29"))
        #expect(!HostsFile.isDay("2026-02-29"))
        #expect(!HostsFile.isDay("2026-13-01"))
        let file = HostsFile("203.0.113.1 a.example.com # ~2026-13-45\n203.0.113.2 b.example.com # ~٢٠٢٦-١٠-٠١\n")
        #expect(file.items.map(\.expiry) == [nil, nil])
    }

    @Test func replacesExistingExpiryInNote() {
        #expect(HostsFile.note("2026-10-28 추가 · ~2026-11-01", until: "2026-12-01") == "2026-10-28 추가 · ~2026-12-01")
        #expect(HostsFile.note(nil, until: "2026-12-01") == "~2026-12-01")
        #expect(HostsFile.note("~2026-11-01", until: nil) == nil)
    }

    @Test func findsSameSectionAfterLinesShift() {
        let old = HostsFile("## Dev\n203.0.113.1 a.example.com\n## Prod\n203.0.113.1 a.example.com\n")
        var moved = old
        moved.lines.insert(HostsFile.Line("203.0.113.9 new.example.com"), at: 0)
        let dev = moved.section(matching: old.sections[0])
        #expect(dev?.title == "Dev")
        #expect(dev?.items.first?.line == 2)
        var renamed = old
        renamed.remove(renamed.items[0])
        #expect(renamed.section(matching: old.sections[0]) == nil)
        #expect(renamed.sections.map(\.title) == ["Prod"])
    }

    @Test func readsNameFirstPastedLines() {
        let pasted = HostsFile.records(fromPasted: "api.example.com 203.0.113.4 # 받은 것\nexample 문서\n")
        #expect(pasted.records == [.init(ip: "203.0.113.4", names: ["api.example.com"], note: "받은 것")])
        #expect(pasted.skipped == ["example 문서"])
    }

    @Test func plansAdditionAgainstExistingNames() {
        let file = HostsFile("## Dev\n203.0.113.1 on.example.com\n#203.0.113.2 off.example.com\n203.0.113.3 moved.example.com\n")
        let plan = file.additionPlan([
            .init(ip: "203.0.113.1", names: ["ON.example.com", "fresh.example.com"]),
            .init(ip: "203.0.113.2", names: ["off.example.com"]),
            .init(ip: "203.0.113.9", names: ["moved.example.com", "fresh.example.com"]),
            .init(ip: "203.0.113.1", names: ["fresh.example.com"]),
        ])
        #expect(plan.entries.map(\.status) == [.exists, .new, .reenable, .conflict("203.0.113.3"), .new, .exists])
        #expect(plan.records.map(\.names) == [["fresh.example.com"], ["moved.example.com", "fresh.example.com"]])
        #expect(plan.reenable.map(\.name) == ["off.example.com"])
        #expect(plan.conflicting.map(\.ip) == ["203.0.113.3"])
        #expect(plan.count == 4)
        #expect(file.conflicts(name: "on.example.com", ip: "203.0.113.7").map(\.line) == [1])
        #expect(file.conflicts(name: "on.example.com", ip: "203.0.113.1").isEmpty)
    }

    @Test func exportsEnabledItemsAligned() {
        let file = HostsFile("## Dev\n203.0.113.1 a.example.com\n#203.0.113.2 off.example.com\n198.51.100.10 b.example.com\n")
        #expect(HostsFile.exportText(title: "Dev", items: file.items) == "## Dev\n203.0.113.1   a.example.com\n198.51.100.10 b.example.com\n")
    }
}

@Suite struct HostProbeTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func probe(ip: String = "192.168.0.5", resolved: [String]? = nil, https: HostProbe.Port = .open, http: HostProbe.Port = .open,
                       status: Int? = 200, expiry: Date? = nil, trusted: Bool? = true) -> HostProbe {
        HostProbe(name: "a.test", ip: ip, resolved: resolved ?? [ip], https: https, http: http, status: status,
                  certificateExpiry: expiry, certificateTrusted: trusted)
    }

    @Test func serverThatAnswersIsOK() {
        #expect(probe().verdict(now: now).level == .ok)
        // 닿기는 한 것이라 401·404도 접속 문제가 아니다
        #expect(probe(status: 404).verdict(now: now) == .init(level: .ok, label: "응답 404", detail: "서버가 응답합니다"))
    }

    @Test func resolvingElsewhereComesFirst() {
        let verdict = probe(resolved: ["10.0.0.1"], https: .silent, http: .silent, status: nil).verdict(now: now)
        #expect(verdict.level == .problem)
        #expect(verdict.label == "다른 주소로 풀림")
    }

    @Test func silenceAndClosedPortsDiffer() {
        let silent = probe(https: .silent, http: .silent, status: nil).verdict(now: now)
        #expect(silent.level == .problem)
        #expect(silent.detail.contains("VPN"))
        // 공인 주소처럼 보이는 오타 주소는 VPN 탓으로 돌리지 않는다
        #expect(!probe(ip: "191.168.10.40", https: .silent, http: .silent, status: nil).verdict(now: now).detail.contains("VPN"))
        #expect(probe(https: .refused, http: .refused, status: nil).verdict(now: now).level == .warning)
        #expect(probe(ip: "127.0.0.1", https: .refused, http: .refused, status: nil).verdict(now: now).level == .ok)
        #expect(probe(status: nil).verdict(now: now).label == "웹 응답 없음")
    }

    @Test func serverErrorAndCertificates() {
        #expect(probe(status: 502).verdict(now: now).label == "서버 오류 502")
        #expect(probe(expiry: now.addingTimeInterval(-60)).verdict(now: now).label == "인증서 만료")
        #expect(probe(expiry: now.addingTimeInterval(5.5 * 86_400)).verdict(now: now).label == "인증서 5일 남음")
        #expect(probe(expiry: now.addingTimeInterval(90 * 86_400)).verdict(now: now).level == .ok)
        #expect(probe(trusted: false).verdict(now: now).label == "인증서 신뢰 안 됨")
    }

    @Test func allLocalSilentMeansTheConnection() {
        let silent = ["192.168.0.5", "10.1.1.1"].map { probe(ip: $0, https: .silent, http: .silent, status: nil) }
        #expect(HostProbe.overview(silent)?.contains("VPN") == true)
        #expect(HostProbe.overview(silent + [probe(ip: "10.1.1.2")]) == nil)
        #expect(HostProbe.overview(Array(silent.prefix(1))) == nil)
    }

    @Test func readsStatusLine() {
        #expect(HostProbe.status(fromHead: "HTTP/1.1 301 Moved\r\nServer: x") == 301)
        #expect(HostProbe.status(fromHead: "SSH-2.0-OpenSSH") == nil)
    }

    /// 프론트 개발에서 흔한 붙여 넣기: 이름만, 브라우저 주소. 이 맥(127.0.0.1)으로 읽는다.
    @Test func readsBareNamesAsLocal() {
        let pasted = HostsFile.records(fromPasted: "shop.local.test admin.local.test\nhttp://Api.Local.Test:5173/login?x=1 # 로컬 API\nlocalhost\n10.0.1.20\n")
        #expect(pasted.records.map(\.ip) == ["127.0.0.1", "127.0.0.1"])
        #expect(pasted.records[0].names == ["shop.local.test", "admin.local.test"])
        #expect(pasted.records[1].names == ["api.local.test"])
        #expect(pasted.records[1].note == "로컬 API")
        #expect(pasted.skipped == ["localhost", "10.0.1.20"])
    }
}

@Suite struct HostsOrganizeLooseCommentTests {
    @Test func disabledLineReadAsHeaderIsKept() {
        let before = HostsFile("127.0.0.1 localhost\n## Dev\n10.0.0.1 api.dev.example.com\n#192.168.0.5 nas printer\n## Stg\n10.0.0.2 a.stg.example.com\n")
        let after = HostsFormatter.organized(before)
        #expect(after.text.contains("#192.168.0.5 nas printer"))
        #expect(HostsFormatter.organized(after).text == after.text)
    }
}

@Suite struct HostsOrganizeLooseRunTests {
    @Test func twoDisabledLinesInARowStayAsTheyAre() {
        let before = HostsFile("127.0.0.1 localhost\n## Dev\n10.0.0.1 api.dev.example.com\n#192.168.0.5 nas printer\n#192.168.0.6 cam door\n## Stg\n10.0.0.2 a.stg.example.com\n")
        let after = HostsFormatter.organized(before)
        #expect(after.text.contains("#192.168.0.5 nas printer\n#192.168.0.6 cam door"))
        #expect(!after.text.contains("## 192.168.0.5"))
        #expect(HostsFormatter.organized(after).text == after.text)
    }
}

@Suite struct HostsDotlessNameTests {
    @Test func dotlessNamesCanBeTurnedOffAndOnAgain() {
        var file = HostsFile("10.0.0.1 nas printer # 사무실\n")
        file.setEnabled(file.items, false)
        var reread = HostsFile(file.text)
        #expect(reread.items.map(\.name) == ["nas", "printer"])
        #expect(reread.items.allSatisfy { !$0.enabled && $0.note == "사무실" })
        reread.setEnabled(reread.items, true)
        #expect(HostsFile(reread.text).items.filter(\.enabled).map(\.name) == ["nas", "printer"])
    }

    @Test func turningOffOneOfThreeKeepsTheRest() {
        var file = HostsFile("10.0.0.1 nas printer cam\n")
        file.setEnabled(file.items.filter { $0.name == "printer" }, false)
        let items = HostsFile(file.text).items
        #expect(items.filter(\.enabled).map(\.name) == ["nas", "cam"])
        #expect(items.filter { !$0.enabled }.map(\.name) == ["printer"])
    }

    @Test func newLimitReplacesOneWrittenInsideTheMemo() {
        #expect(HostsFile.note("임시 ~2026-11-01", until: "2026-12-31") == "임시 · ~2026-12-31")
        #expect(HostsFile.note("임시 ~2026-11-01", until: nil) == "임시")
    }

    @Test func ipv6SpellingsAreTheSameAddress() {
        #expect(HostsFile.sameIP("2001:DB8:0:0::1", "2001:db8::1"))
        #expect(HostsFile.sameIP("fe80::1%lo0", "FE80:0::1%lo0"))
        #expect(!HostsFile.sameIP("fe80::1%lo0", "fe80::1%en0"))
        #expect(!HostsFile.sameIP("2001:db8::1", "2001:db8::2"))
        #expect(!HostsFile.sameIP("203.0.113.1", "203.0.113.2"))
        let file = HostsFile("2001:db8::1 six.example.com\n")
        let plan = file.additionPlan([
            .init(ip: "2001:DB8:0::1", names: ["six.example.com", "new.example.com"]),
            .init(ip: "2001:db8::1", names: ["new.example.com"]),
        ])
        #expect(plan.entries.map(\.status) == [.exists, .new, .exists])
        #expect(file.conflicts(name: "six.example.com", ip: "2001:DB8:0::1").isEmpty)
        let twice = HostsFile("2001:db8::1 six.example.com\n2001:DB8:0::1 six.example.com\n")
        #expect(HostsDoctor.issues(in: twice).map(\.kind) == [.duplicate])
        #expect(HostsDoctor.issues(in: HostsFormatter.organized(twice)).isEmpty)
        let probe = HostProbe(name: "a.test", ip: "2001:DB8:0::1", resolved: ["2001:db8::1"], https: .open, http: .open, status: 200)
        #expect(probe.verdict().level == .ok)
    }
}
