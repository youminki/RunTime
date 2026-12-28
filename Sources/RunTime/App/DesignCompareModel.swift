import DesignSyncCore
import Foundation

/// 날짜 비교: 두 날짜의 피그마 버전을 받아 견주고, 그 사이 쌓인 기록도 함께 보인다.
@MainActor
final class DesignCompareModel: ObservableObject {
    static let shared = DesignCompareModel()

    @Published var fileKey: String?
    /// 비교할 화면 경로 (그 아래 포함). nil이면 프로젝트 전체.
    @Published var path: String?
    /// 화면 하나만 견줄 때 그 화면.
    @Published var screen: Target?
    @Published var from: Date = Calendar.current.date(byAdding: .day, value: -3, to: Date()) ?? Date()
    @Published var to = Date()
    /// 빠른 기간(일). 0이면 날짜를 직접 고른다.
    @Published var preset = 3 {
        didSet {
            guard preset > 0 else { return }
            to = Date()
            from = Calendar.current.date(byAdding: .day, value: -preset, to: to) ?? to
        }
    }
    static let presets: [(days: Int, title: String)] = [(1, "1일"), (3, "3일"), (7, "1주"), (14, "2주"), (0, "직접")]

    /// 결과를 기록에서 볼지, 피그마 버전 두 개를 받아 견줄지.
    enum Source: Hashable { case record, figma }
    @Published var source: Source = .record
    @Published private(set) var running = false
    @Published private(set) var progress = ""
    @Published private(set) var error: String?
    @Published private(set) var result: Result?

    struct Target: Equatable {
        var frameID: String
        var screenID: String
        var title: String
        var candidateID: String
        var menuPath: String
        var pageID: String

        init(_ screen: ScreenSnapshot) {
            frameID = screen.frameID
            screenID = screen.screenID
            title = screen.title.isEmpty ? screen.screenID : screen.title
            candidateID = screen.candidateID
            menuPath = screen.menuPath
            pageID = screen.pageID
        }
    }

    struct Result {
        var fileKey: String
        var path: String?
        var screen: Target?
        var fromDay: Date
        var toDay: Date
        var from: FigmaAPI.FileVersion
        var to: FigmaAPI.FileVersion
        /// 뒤 버전으로 마지막으로 가져온 상태를 썼다.
        var toIsRecord: Bool
        /// 그 상태를 피그마에서 마지막으로 확인한 때. `to.createdAt`은 파일을 고친 때라, 방금 가져와도 오래돼 보일 수 있다.
        var checkedAt: Date?
        var named: [FigmaAPI.FileVersion]
        var events: [DesignEvent]
    }

    /// 파일마다 받아 둔 버전 목록. 자주 바뀌어서 몇 분 지나면 첫 쪽부터 다시 받는다.
    private var versions: [String: (list: [FigmaAPI.FileVersion], next: URL?, at: Date)] = [:]

    private let sync = DesignSync.shared

    func open(fileKey: String, path: String?, screen: Target? = nil) {
        error = nil
        self.fileKey = fileKey
        self.path = path
        self.screen = screen
        // 앱을 며칠 켜 두어도 빠른 기간이 오늘부터 세어지게 다시 맞춘다
        if preset > 0 { let days = preset; preset = days }
    }

    /// 지금 고른 프로젝트·범위·날짜로 낸 결과인지. 조건을 바꾸면 옛 결과를 새 것처럼 보이지 않게 한다.
    var currentResult: Result? {
        guard let result, result.fileKey == fileKey, result.path == path, result.screen == screen else { return nil }
        let calendar = Calendar.current
        let (from, to) = (min(self.from, self.to), max(self.from, self.to))
        guard calendar.isDate(result.fromDay, inSameDayAs: from), calendar.isDate(result.toDay, inSameDayAs: to) else { return nil }
        return result
    }

    /// 지금 기준(기록·피그마 버전)으로 목록에 보이는 변경.
    var shownEvents: [DesignEvent] {
        source == .record ? recorded() : currentResult?.events ?? []
    }

    /// 결과가 있지만 조건이 바뀌었다.
    var resultIsStale: Bool { result != nil && currentResult == nil && !running }

    /// 이 변경이 고른 화면의 것인지. 같은 화면 ID를 쓰는 다른 프레임(상태별 화면)은 빼고, 지금 없는 옛 프레임은 넣는다.
    private func belongs(_ event: DesignEvent, to target: Target) -> Bool {
        if event.kind == .changelog {
            // 화면 ID를 적은 줄은 그 ID로만 가린다. 같은 메뉴의 다른 화면 줄이 섞이지 않게 한다
            let ids = event.screenID.isEmpty ? [] : event.screenID.components(separatedBy: ", ")
            if !ids.isEmpty { return ids.contains(target.screenID) }
            return (event.menus ?? []).contains { DesignStatus.covers($0, target.menuPath) }
        }
        if event.frameID == target.frameID || event.beforeFrameID == target.frameID { return true }
        return event.screenID == target.screenID && !siblings(of: target).contains(event.frameID ?? "")
    }

    /// 같은 화면 ID를 쓰는 지금 있는 다른 프레임.
    private func siblings(of target: Target) -> Set<String> {
        guard let fileKey, let screens = sync.history.files[fileKey]?.screens.values else { return [] }
        return Set(screens.filter { $0.screenID == target.screenID && $0.frameID != target.frameID }.map(\.frameID))
    }

    /// 기록에 남은 변경 가운데 두 날짜 사이에 파일이 고쳐진 것. 요청 없이 바로 보인다.
    func recorded() -> [DesignEvent] {
        guard let fileKey, !fileKey.isEmpty else { return [] }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: min(from, to))
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) ?? to
        return sync.history.events.filter { event in
            guard event.fileKey == fileKey, event.windowEnd >= start, event.windowEnd < end, !sync.isHidden(event) else { return false }
            if let screen { return belongs(event, to: screen) }
            return path.map(event.concerns) ?? true
        }
        .sorted { $0.windowEnd > $1.windowEnd }
    }

    private func report(_ error: Error, fileKey: String, from: Date, to: Date,
                        file: String = #filePath, line: Int = #line, function: String = #function) {
        guard ProblemReporter.shouldReport(error) else { return }
        let detail = sync.context(fileKey, step: "날짜 비교 \(DesignCompareModel.day(from)) → \(DesignCompareModel.day(to))")
            + "\n화면 경로: \(path ?? "-") · 화면: \(screen.map { "\($0)" } ?? "-")\n오류: \(error)"
        ProblemReporter.screen("디자인 비교", (error as? FigmaAPI.Failure)?.message ?? error.localizedDescription,
                               detail: detail, file: file, line: line, function: function)
    }

    func run() {
        guard !running, let fileKey, !fileKey.isEmpty else { return }
        guard let token = sync.settings.token else { error = "피그마 토큰을 넣으세요"; return }
        let path = self.path, screen = self.screen
        let (from, to) = (min(self.from, self.to), max(self.from, self.to))
        running = true
        error = nil
        result = nil
        Task {
            defer { running = false; progress = "" }
            do {
                let calendar = Calendar.current
                // 기록 보기처럼 시작일 안의 변경도 넣으려면 기준은 시작일 전날 끝이어야 한다
                let baseDay = calendar.date(byAdding: .day, value: -1, to: from) ?? from
                let list = try await loadVersions(fileKey, until: baseDay, token: token)
                guard let before = DesignCompare.version(atEndOf: baseDay, in: list) else {
                    let oldest = list.last.map { " 피그마에 남은 가장 오래된 버전은 \(DesignFormat.stamp($0.createdAt))입니다." } ?? ""
                    error = "\(DesignCompareModel.day(from)) 이전 버전이 없습니다.\(oldest)"
                    return
                }
                let include = includeRule(path: path, screen: screen)
                // 오늘과 견주면 마지막으로 가져온 상태를 쓴다. 자동 저장이 30분마다 새 버전을 만들어 매번 파일 전체를 다시 받게 된다.
                // 그 기록이 기준보다 오래됐거나, 메뉴를 골라 받아 고른 범위의 내용이 옛것일 수 있으면 피그마 최신 버전을 받는다
                var recorded: (snapshot: VersionSnapshot, version: FigmaAPI.FileVersion)?
                var checkedAt: Date?
                // 링크한 화면만 지켜보면 기록에 나머지 화면이 없어, 전체 버전과 견주면 모두 삭제로 나온다
                let wholeFile = (sync.source(fileKey)?.scope.isEmpty ?? true) && !sync.isWidening(fileKey)
                let todayRecord = calendar.isDateInToday(to) && wholeFile ? sync.history.files[fileKey] : nil
                let placeFolder = DesignPlaceFile.folder()
                let recordSnapshot = await Task.detached(priority: .userInitiated) {
                    todayRecord.flatMap { record -> VersionSnapshot? in
                        // 기록의 화면은 자리를 떼어 두어, 붙이지 않으면 더한 문구의 위치가 빠진다
                        var record = record
                        let places = DesignPlaceFile.readAll(fileKey, frames: Array(record.screens.keys), in: placeFolder)
                        for (frame, value) in places where record.screens[frame]?.places == nil { record.screens[frame]?.places = value }
                        return VersionSnapshot(record: record, fileKey: fileKey)
                    }
                }.value
                if let record = todayRecord, let snapshot = recordSnapshot {
                    let at = record.lastModified.flatMap { ISO8601DateFormatter().date(from: $0) } ?? record.syncedAt
                    let menus = Set(sync.source(fileKey)?.menus ?? [])
                    let scoped = record.screens.values.filter(include)
                    // 메뉴만 새로 받은 화면은 파일 버전보다 새것이라, 옛 버전 번호로 견주면 변경과 그림이 어긋난다
                    let sameVersion = scoped.allSatisfy { record.version(of: $0.frameID) == record.version }
                    let fresh = sameVersion && !scoped.isEmpty && (menus.isEmpty || (path != nil && scoped.allSatisfy { menus.contains($0.menuPath) }))
                    if at >= before.createdAt && fresh { recorded = (snapshot, FigmaAPI.FileVersion(id: snapshot.version, createdAt: at)) }
                    // 메뉴만 가져오면 파일 확인 시각은 그대로라, 고른 범위 화면을 가장 늦게 확인한 때를 쓴다
                    checkedAt = scoped.compactMap { record.checkedAt[$0.frameID] }.max() ?? record.syncedAt
                }
                guard let after = recorded?.version ?? (calendar.isDateInToday(to) ? list.first : DesignCompare.version(atEndOf: to, in: list)) else {
                    error = "\(DesignCompareModel.day(to)) 이전 버전이 없습니다."
                    return
                }
                let named = DesignCompare.named(between: before, and: after, in: list)
                @MainActor func finish(_ events: [DesignEvent]) {
                    result = Result(fileKey: fileKey, path: path, screen: screen, fromDay: from, toDay: to, from: before, to: after,
                                    toIsRecord: recorded != nil, checkedAt: recorded == nil ? nil : checkedAt, named: named, events: events)
                }
                guard before.id != after.id else { finish([]); return }
                let wanted = wantedCandidates(fileKey, path: path, screen: screen)
                let pageIDs = wantedPages(fileKey, path: path, screen: screen)
                progress = ""
                let skipped = Set(sync.source(fileKey)?.skippedPages ?? [])
                var snapshots: [VersionSnapshot] = []
                for (label, version) in [("기준", before), ("비교", after)] {
                    if label == "비교", let recorded {
                        snapshots.append(recorded.snapshot)
                        continue
                    }
                    // 저장해 둔 스냅샷은 수 MB JSON이라 메인 스레드 밖에서 읽는다 (비교를 누를 때 화면이 멈추지 않게)
                    let id = version.id
                    var snapshot = await Task.detached(priority: .userInitiated) {
                        DesignVersionCache.load(fileKey: fileKey, version: id)
                    }.value ?? VersionSnapshot(fileKey: fileKey, version: version.id)
                    let loaded = snapshot
                    // 중간에 끊겨도 받은 화면은 남겨, 다시 비교하면 남은 것만 받는다
                    defer { if snapshot != loaded { DesignVersionCache.save(snapshot) } }
                    try await DesignCompare.fill(&snapshot, skippedPages: skipped, pageIDs: pageIDs, token: token, wanted: wanted,
                                                 transport: { try await FigmaClient.shared.send($0) },
                                                 progress: { text in
                                                     Task { @MainActor in
                                                         let model = DesignCompareModel.shared
                                                         if model.running { model.progress = "\(label) 버전: \(text)" }
                                                     }
                                                 })
                    // 그 화면이 이 버전에 없으면 다른 페이지에 있던 옛 프레임일 수 있다. 이름에 화면 ID가 든 프레임만 찾아 받는다
                    // 찾다가 끊긴 적이 있으면 일부만 받아 두었을 수 있어, 남은 후보가 있으면 마저 받는다
                    if let screen, pageIDs != nil, !snapshot.allScreens.contains(where: { $0.screenID == screen.screenID })
                        || (snapshot.outlined == nil && !snapshot.missing { ($0.name + " " + $0.sectionName).contains(screen.screenID) }.isEmpty) {
                        try await DesignCompare.fill(&snapshot, skippedPages: skipped, token: token,
                                                     wanted: { $0.isChangelog ? pageIDs?.contains($0.pageID) == true
                                                         : ($0.name + " " + $0.sectionName).contains(screen.screenID) },
                                                     transport: { try await FigmaClient.shared.send($0) },
                                                     progress: { text in
                                                         Task { @MainActor in
                                                             let model = DesignCompareModel.shared
                                                             if model.running { model.progress = "\(label) 버전: 다른 페이지에서 이 화면 찾는 중 · \(text)" }
                                                         }
                                                     })
                    }
                    snapshots.append(snapshot)
                }
                let events = DesignCompare.events(fileKey: fileKey, fileName: sync.history.files[fileKey]?.name ?? sync.projectName(fileKey),
                                                  before: snapshots[0], after: snapshots[1], beforeDate: before.createdAt, afterDate: after.createdAt,
                                                  include: include, rules: sync.rules(for: fileKey),
                                                  knownPaths: Set(sync.history.files[fileKey]?.screens.values.map(\.menuPath) ?? []))
                finish(screen.map { target in events.filter { belongs($0, to: target) } } ?? events)
            } catch let failure as FigmaAPI.Failure {
                if case .missingScope = failure {
                    error = failure.message + ". 피그마 토큰에 file_versions:read 범위를 더해 다시 만드세요"
                } else {
                    error = failure.message
                }
                report(failure, fileKey: fileKey, from: from, to: to)
            } catch {
                self.error = error.localizedDescription
                report(error, fileKey: fileKey, from: from, to: to)
            }
        }
    }

    /// 고른 범위에 드는 화면. 화면 하나면 그 프레임과, 같은 화면 ID의 지금 없는 옛 프레임.
    private func includeRule(path: String?, screen: Target?) -> (ScreenSnapshot) -> Bool {
        if let screen {
            let siblings = siblings(of: screen)
            return { $0.frameID == screen.frameID || ($0.screenID == screen.screenID && !siblings.contains($0.frameID)) }
        }
        return { candidate in path.map { DesignStatus.covers($0, candidate.menuPath) } ?? true }
    }

    /// 경로를 골랐으면 그 경로의 화면을 낸 후보만 받는다. 기록이 없으면 전부.
    /// 기록에 없는 후보(그 사이 지웠거나 새로 생긴 프레임)는 어느 메뉴인지 몰라 함께 받고, 받은 뒤 경로로 거른다.
    /// 화면이 아니라고 본 후보(간지 등)는 받지 않는다.
    private func wantedCandidates(_ fileKey: String, path: String?, screen: Target?) -> (FigmaAPI.Candidate) -> Bool {
        guard let record = sync.history.files[fileKey], path != nil || screen != nil else { return { _ in true } }
        let known = Set(record.screens.values.map(\.candidateID)).union(record.ignored.keys)
        if let screen { return { $0.id == screen.candidateID || !known.contains($0.id) } }
        let ids = Set(record.screens.values.filter { DesignStatus.covers(path ?? "", $0.menuPath) }.map(\.candidateID))
        return { ids.contains($0.id) || !known.contains($0.id) }
    }

    /// 화면이나 메뉴를 골랐으면 그 화면이 있는 페이지와, 그 화면·메뉴를 적은 이력 표가 있는 페이지만 살펴본다.
    /// 기록이 없거나 고른 범위의 화면을 기록에서 못 찾으면 모든 페이지.
    private func wantedPages(_ fileKey: String, path: String?, screen: Target?) -> Set<String>? {
        guard let record = sync.history.files[fileKey], path != nil || screen != nil else { return nil }
        let scope = screen?.menuPath ?? path ?? ""
        var pages = screen.map { [$0.pageID] } ?? Set(record.screens.values.filter { DesignStatus.covers(scope, $0.menuPath) }.map(\.pageID))
        guard !pages.isEmpty else { return nil }
        let paths = Set(record.screens.values.map(\.menuPath))
        for entry in record.changelog where !pages.contains(entry.pageID) {
            let named = entry.menus(in: paths).contains { DesignStatus.covers(scope, $0) || DesignStatus.covers($0, scope) }
            if named || screen.map({ entry.screenIDs.contains($0.screenID) }) == true { pages.insert(entry.pageID) }
        }
        return pages
    }

    /// 오늘과 견줄 때 쓴 기록이 이보다 오래되면 최신으로 다시 받아 견주라고 알린다.
    static let staleRecord: TimeInterval = 3600

    /// 프로젝트를 지금 가져온 뒤 같은 조건으로 다시 견준다.
    func refreshAndRun() {
        guard let fileKey, !running else { return }
        progress = "최신 상태 가져오는 중"
        running = true
        sync.sync(only: fileKey) { [weak self] _ in
            self?.running = false
            self?.run()
        }
    }

    /// `until` 날짜 이전 버전이 나올 때까지 버전 목록을 받는다.
    private func loadVersions(_ fileKey: String, until day: Date, token: String) async throws -> [FigmaAPI.FileVersion] {
        let start = Calendar.current.startOfDay(for: day)
        var entry = versions[fileKey].flatMap { Date().timeIntervalSince($0.at) < 300 ? $0 : nil }
        // 저장해 둔 목록을 이었으면 새로 받은 첫 쪽. 저장한 커서가 듣지 않으면 이것부터 다시 받는다
        var fresh: (list: [FigmaAPI.FileVersion], next: URL?)?
        if entry == nil {
            progress = "버전 기록 받는 중"
            let page = try FigmaAPI.parseVersions(await FigmaClient.shared.send(FigmaAPI.versionsRequest(fileKey: fileKey, token: token)))
            entry = (page.versions, page.next, Date())
            // 지난 버전은 바뀌지 않아, 저장해 둔 목록과 이어지면 예전 쪽을 다시 받지 않는다
            if let saved = DesignVersionCache.versions(fileKey), let list = DesignCompare.merge(latest: page.versions, saved: saved.list) {
                entry = (list, saved.next, Date())
                fresh = (page.versions, page.next)
            }
        }
        var (list, next, at) = entry!
        // 자동 저장이 잦은 파일은 한 쪽(50개)이 이틀 남짓이라 기준 날짜 전 버전이 나올 때까지 더 받는다
        var pages = 0
        while let cursor = next, (list.last?.createdAt ?? .distantPast) >= start, pages < 40 {
            pages += 1
            progress = "버전 기록 받는 중 (\(DesignFormat.stamp(list.last?.createdAt ?? Date())) 이전)"
            let page: (versions: [FigmaAPI.FileVersion], next: URL?)
            do {
                page = try FigmaAPI.parseVersions(await FigmaClient.shared.send(FigmaAPI.versionsRequest(fileKey: fileKey, next: cursor, token: token)))
            } catch {
                guard let restart = fresh else { throw error }
                fresh = nil
                (list, next) = restart
                continue
            }
            fresh = nil
            list += page.versions.filter { version in !list.contains { $0.id == version.id } }
            next = page.next
        }
        versions[fileKey] = (list, next, at)
        DesignVersionCache.saveVersions(fileKey, list: list, next: next)
        return list
    }

    /// `3시간`, `2일`
    static func age(_ date: Date) -> String {
        let hours = Int(Date().timeIntervalSince(date) / 3600)
        return hours < 24 ? "\(max(hours, 1))시간" : "\(hours / 24)일"
    }

    static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "ko_KR")
        format.dateFormat = "M/d"
        return format.string(from: date)
    }
}

/// 받은 버전의 화면. 버전은 바뀌지 않아 같은 비교를 다시 하면 요청 없이 바로 나온다.
enum DesignVersionCache {
    static let keepCount = 40

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RunTime/design-versions", isDirectory: true)
    }

    private static func file(_ fileKey: String, _ version: String) -> URL {
        folder.appendingPathComponent("\(fileKey)-\(version).json")
    }

    private struct VersionList: Codable {
        var list: [FigmaAPI.FileVersion]
        var next: URL?
    }

    private static func listFile(_ fileKey: String) -> URL {
        folder.appendingPathComponent("versions-\(fileKey).json")
    }

    static func versions(_ fileKey: String) -> (list: [FigmaAPI.FileVersion], next: URL?)? {
        guard let data = try? Data(contentsOf: listFile(fileKey)), let saved = try? JSONDecoder().decode(VersionList.self, from: data) else { return nil }
        return (saved.list, saved.next)
    }

    static func saveVersions(_ fileKey: String, list: [FigmaAPI.FileVersion], next: URL?) {
        let url = listFile(fileKey), saved = VersionList(list: list, next: next)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func load(fileKey: String, version: String) -> VersionSnapshot? {
        guard let data = try? Data(contentsOf: file(fileKey, version)) else { return nil }
        return try? JSONDecoder().decode(VersionSnapshot.self, from: data)
    }

    static func save(_ snapshot: VersionSnapshot) {
        let url = file(snapshot.fileKey, snapshot.version)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            prune()
        }
    }

    /// 오래 안 쓴 버전부터 지워 개수를 지킨다.
    private static func prune() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter({ !$0.lastPathComponent.hasPrefix("versions-") }), files.count > keepCount else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - keepCount) { try? manager.removeItem(at: url) }
    }
}
