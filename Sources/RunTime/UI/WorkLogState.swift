import SwiftUI
import WorkLogCore

/// 업무 일지 창 상태. `@State` 대신 쓴다 (HoverFlag 참고).
final class WorkLogPage: ObservableObject {
    /// 레드마인 일감은 앱의 레드마인 화면에서 본다. 프로젝트는 왼쪽 프로젝트를 눌렀을 때만 그 기록을 연다.
    enum Mode: String, CaseIterable { case day = "하루", week = "주간", month = "월간", project = "프로젝트" }
    enum Preview { case report, redmine }

    @Published var mode = Mode.day
    /// 하루 보고서: 퇴근 때 올리는 진행 사항, 출근 때 올리는 진행 예정 사항. 오전에 열면 예정부터 보인다.
    enum DayReport: String, CaseIterable { case plan = "진행 예정", progress = "진행 사항" }
    @Published var dayReport: DayReport = WorkLogPage.defaultReport(for: WorkDay.today())
    /// 날짜별로 고쳐 쓴 진행 예정 사항과, 고칠 때 일지에서 만든 글. 일지가 바뀌면 알아채려고 함께 둔다.
    @Published var planEdits: [String: (text: String, base: String)] = WorkLogPage.savedEdits("workLog.planEdits").mapValues { ($0[0], $0[1]) } {
        didSet { Self.saveEdits(planEdits.mapValues { [$0.text, $0.base] }, "workLog.planEdits") }
    }
    /// 마지막으로 고쳐 쓴 진행 예정 사항과 그날. 사내 계획은 날마다 거의 같아, 그 뒤 날은 따로 고친 글이 없으면 이 글을 쓴다.
    /// 2주가 지나도 남게 날짜별 글과 따로 둔다. 처음에는 날짜별 글 가운데 가장 늦은 것을 쓴다.
    @Published var planTemplate: (day: String, text: String)? = WorkLogPage.savedPlanTemplate() {
        didSet { UserDefaults.standard.set(planTemplate.map { [$0.day, $0.text] } ?? [], forKey: "workLog.planTemplate") }
    }

    private static func savedPlanTemplate() -> (day: String, text: String)? {
        restoredPlanTemplate(saved: UserDefaults.standard.stringArray(forKey: "workLog.planTemplate"), edits: savedEdits("workLog.planEdits"))
    }

    /// 빈 배열은 사람이 지운 것이라 날짜별 글에서 되살리지 않는다. 저장한 적이 없을 때(nil)만 날짜별 글을 본다.
    static func restoredPlanTemplate(saved: [String]?, edits: [String: [String]]) -> (day: String, text: String)? {
        if let saved { return saved.count == 2 ? (saved[0], saved[1]) : nil }
        return edits.max { $0.key < $1.key }.map { ($0.key, $0.value[0]) }
    }

    /// 날짜별로 Claude로 다듬은 진행 사항: 지금 글, 다듬을 때 일지에서 만든 글, Claude가 돌려준 글.
    /// 고쳐 쓰지 않은 채 일지가 바뀌면 낡은 초안이라 버린다 (`polished`와 같은지로 가린다).
    @Published var progressEdits: [String: (text: String, base: String, polished: String)] = WorkLogPage.savedEdits("workLog.progressEdits", fields: 3).mapValues { ($0[0], $0[1], $0[2]) } {
        didSet { Self.saveEdits(progressEdits.mapValues { [$0.text, $0.base, $0.polished] }, "workLog.progressEdits") }
    }

    /// 앱의 업무 일지 창과 펫 말풍선이 함께 쓴다. 한쪽에서 고친 보고서가 다른 쪽에도 바로 보인다.
    static let shared = WorkLogPage()

    /// 그날 올릴 진행 예정 사항. 고쳐 쓴 글, 앞선 날 저장한 계획 순으로 쓴다.
    func savedPlan(for day: String) -> String? {
        planEdits[day]?.text ?? planTemplate.flatMap { $0.day <= day ? $0.text : nil }
    }

    /// 그날 올릴 고쳐 쓴(다듬은) 진행 사항. 손대지 않은 초안이 일지보다 낡았으면 버린다.
    func savedProgress(for day: String, generated: String) -> String? {
        guard let edit = progressEdits[day] else { return nil }
        return edit.base != generated && edit.text == edit.polished ? nil : edit.text
    }

    /// 진행 예정 사항을 고쳐 쓴다. 일지에서 만든 글과 같아지면 고친 글을 지운다.
    func editPlan(_ text: String, day: String, generated: String) {
        let base = planEdits[day]?.base ?? generated
        planEdits[day] = text == generated ? nil : (text, base)
        // 지난날을 고쳐도 그 뒤에 저장한 계획은 그대로 둔다
        if planTemplate.map({ $0.day <= day }) ?? true {
            planTemplate = text == generated ? nil : (day, text)
        }
    }

    /// 진행 사항을 고쳐 쓴다. 다듬지 않고 처음 고치면 일지에서 만든 글을 다듬은 글 자리에 두어,
    /// 고친 것을 다 되돌린 채 일지가 바뀌면 일지를 다시 따라가게 한다.
    func editProgress(_ text: String, day: String, generated: String) {
        let edit = progressEdits[day]
        let base = edit?.base ?? generated, polished = edit?.polished ?? generated
        progressEdits[day] = text == generated && polished == generated ? nil : (text, base, polished)
    }

    /// 고쳐 쓴 글은 앱을 끄거나 자동 업데이트로 다시 켜도 남아야 한다.
    private static func savedEdits(_ key: String, fields: Int = 2) -> [String: [String]] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]).filter { $0.value.count == fields }
    }

    /// 쌓이지 않게 2주 안의 날만 남긴다.
    private static func saveEdits(_ edits: [String: [String]], _ key: String) {
        let oldest = WorkDay.adding(-14, to: WorkDay.today())
        UserDefaults.standard.set(edits.filter { $0.key >= oldest }, forKey: key)
    }
    /// 직접 켜고 끈 댓글. 자동 판정이 풀려도 사용자가 고른 대로 둔다.
    var noteChosen: Set<Int> = []
    /// Claude로 다듬는 중인 날.
    @Published var polishingDay: String?
    /// 고른 날. 바꾸면 왼쪽 달력도 그 달로 간다.
    @Published var day = WorkDay.today() {
        didSet {
            calendarMonth = WorkDay.month(of: day).lowerBound
            if day != oldValue { dayReport = Self.defaultReport(for: day) }
        }
    }

    /// 오늘 오전이면 진행 예정, 그 밖에는 진행 사항 (지난날에 올릴 계획은 없다).
    static func defaultReport(for day: String) -> DayReport {
        day == WorkDay.today() && Calendar.current.component(.hour, from: Date()) < 12 ? .plan : .progress
    }

    /// 자정을 넘겨 창을 켜 둔 채면 어제 보던 화면에 머물러 새로 적는 줄이 어제로 들어간다. 오늘로 옮긴다
    private lazy var dayChange: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        // 며칠 잠들었다 깨면 알림은 한 번만 온다. 어제가 아니라 마지막으로 본 오늘과 견준다
        if self.day == self.lastToday { self.resetToToday() }
        self.lastToday = WorkDay.today()
    }
    private var lastToday = WorkDay.today()
    /// 왼쪽 달력에 보이는 달의 1일. 달력 화살표로는 고른 날을 두고 달력만 넘긴다.
    @Published var calendarMonth = WorkDay.month(of: WorkDay.today()).lowerBound
    @Published var search = ""
    /// 월간 달력에서 이 프로젝트만 보인다. nil이면 모두.
    @Published var calendarProject: String?
    /// 월간을 목록 대신 달력으로 본다.
    @Published var monthCalendar = UserDefaults.standard.bool(forKey: "workLog.monthCalendar") {
        didSet { UserDefaults.standard.set(monthCalendar, forKey: "workLog.monthCalendar") }
    }
    /// 사이드바에서 끌고 있는 프로젝트.
    @Published var draggingProject: String?
    /// 끌어서 정한 칸 너비. nil이면 창 너비에 맞춘 자동 너비를 쓴다.
    @Published var sidebarWidth: CGFloat? = WorkLogPage.stored("workLog.sidebarWidth") {
        didSet { WorkLogPage.store(sidebarWidth, "workLog.sidebarWidth") }
    }
    @Published var previewWidth: CGFloat? = WorkLogPage.stored("workLog.previewWidth") {
        didSet { WorkLogPage.store(previewWidth, "workLog.previewWidth") }
    }

    private static func stored(_ key: String) -> CGFloat? {
        (UserDefaults.standard.object(forKey: key) as? Double).map { CGFloat($0) }
    }

    private static func store(_ value: CGFloat?, _ key: String) {
        if let value { UserDefaults.standard.set(Double(value), forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
    @Published var project: String?
    @Published var preview = Preview.report
    /// 레드마인 칸에서 이번에 보내지 않으려고 체크를 푼 일감. 새로 생긴 일감은 골라진 채로 나온다.
    @Published var redmineSkipped: Set<Int> = []
    /// MR 수정 전·후 화면을 붙이지 않고 보낼 일감.
    @Published var redmineNoScreens: Set<Int> = []
    /// 수정 전·후 화면을 모두 펼쳐 본 일감 (화면이 많으면 앞 몇 개만 보인다).
    @Published var expandedScreens: Set<Int> = []
    /// 미리보기에서 고른 화면과 다른 일감으로 옮긴 화면. 보낼 때 그대로 따른다.
    @Published var screenPicks = MRScreens.Picks()
    /// 댓글은 빼고 진척률·칸만 보낼 일감. 같은 댓글이 이미 있으면 저절로 들어간다.
    @Published var redmineNoNote: Set<Int> = []
    /// 진척률 고르기 창을 띄운 일감.
    @Published var ratioEditing: Int?
    /// 이미 올라간 것 같아 체크를 한 번 풀어 준 일감 (다시 고른 것을 또 풀지 않게).
    @Published var hintApplied: Set<Int> = []
    /// 레드마인 칸에서 댓글을 다 펼쳐 본 일감과, 댓글을 고치려고 연 일감.
    @Published var expandedNotes: Set<Int> = []
    @Published var noteEditing: Int?
    /// 보내기 전에 확인 창에 띄운 일감 (확인하면 이것을 다 보낸다). 진척률이 내려가는 일감도 이 창에서 알린다.
    @Published var confirmingSend: [Int]?
    /// 레드마인 칸에서 보낸 기록을 보는 중인지와, 되돌릴지 묻는 중인 기록.
    @Published var redmineHistory = false
    /// 카드에서 직접 고른 상태·날짜·담당자 (일감 번호 → 고른 칸). 보내면 비운다.
    @Published var issueEdits: [Int: WorkReport.IssueEdit] = [:]
    @Published var fieldEditing: Int?
    @Published var confirmingUndo: RedmineSent?
    @Published var editing: UUID?
    @Published var statusPicking: UUID?
    /// 쓰던 새 줄 (`날짜|프로젝트` → 글).
    @Published var drafts: [String: String] = [:]
    static func draftKey(day: String, project: String) -> String { "\(day)|\(project)" }
    /// 기록은 없지만 적으려고 열어 둔 프로젝트 묶음.
    @Published var openProjects: Set<String> = []
    @Published var addingProject = false
    /// 왼쪽 목록 아래 숨긴 프로젝트 묶음을 펼쳤는지.
    @Published var showsHidden = false
    @Published var newProject = ""
    @Published var renaming: String?
    /// 기간을 정하는 창을 띄운 프로젝트.
    @Published var periodEditing: String?
    @Published var renameText = ""
    @Published var importing = false
    @Published var importText = ""
    /// 하루 보기에서 글을 고치는 줄과 그 줄이 있던 경로 묶음 ("" = 묶음 없음).
    @Published var pinnedPaths: [UUID: String] = [:]
    /// 연동 설정을 열어 달라는 신호. 앱 창이 받아 설정 화면의 업무 일지 칸으로 옮기고 다시 끈다.
    @Published var showsSettings = false
    /// 저장하기 전 API 키·웹훅. 저장하면 비운다.
    @Published var keyDraft = ""
    @Published var confirmingTeams = false
    @Published var teamsTestResult: String?
    @Published var teamsTestFailed = false
    /// 접어 둔 묶음 (프로젝트 이름, 날짜).
    @Published var collapsed: Set<String> = []

    /// 설정 창에서 고른 칸.
    @Published var settingsSection = SettingsSection.gitlab
    /// 저장소 폴더와 그 아래 git 저장소 수. 설정 화면이 폴더가 바뀔 때만 다시 센다.
    @Published var repoScan: (folder: String, count: Int)?

    enum SettingsSection: String, CaseIterable {
        case gitlab = "GitLab", redmine = "레드마인", teams = "팀즈"

        var icon: String {
            switch self {
            case .gitlab: return "arrow.triangle.merge"
            case .redmine: return "list.bullet.rectangle.portrait.fill"
            case .teams: return "bubble.left.and.bubble.right.fill"
            }
        }

        /// 설정 왼쪽 목록 아이콘 바탕색. 서로 가리기 쉽게 칸마다 다르게 둔다.
        var tint: Color {
            switch self {
            case .gitlab: return Palette.orange
            case .redmine: return Palette.pink
            case .teams: return Palette.indigo
            }
        }
    }

    /// 프로젝트 이름을 바꾸면 창에 열어 둔 묶음·쓰던 글·접힘도 새 이름으로 옮긴다 (기록 없는 묶음이 사라지지 않게).
    func renamed(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != old else { return }
        if openProjects.remove(old) != nil { openProjects.insert(name) }
        // 키는 `날짜|프로젝트`라 첫 | 앞이 날짜다 (프로젝트 이름에 |가 들어 있어도 맞게)
        for key in drafts.keys {
            guard let bar = key.firstIndex(of: "|"), key[key.index(after: bar)...] == old else { continue }
            if let draft = drafts.removeValue(forKey: key) { drafts[Self.draftKey(day: String(key[..<bar]), project: name)] = draft }
        }
        if collapsed.remove("day:" + old) != nil { collapsed.insert("day:" + name) }
        if project == old { project = name }
        if calendarProject == old { calendarProject = name }
        if collapsed.remove("period:" + old) != nil { collapsed.insert("period:" + name) }
    }

    /// 프로젝트 보기에서 고른 프로젝트. 없거나 사라졌으면 숨기지 않은 첫 프로젝트.
    func selectedProject(in log: WorkLog) -> String? {
        if let project, log.allProjects.contains(project) { return project }
        return log.visibleProjects.first ?? log.allProjects.first
    }

    func toggle(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
    }

    /// "모두 접기"를 누른 뒤면 true. 묶음마다 `collapsed`는 이 기준에서 거꾸로 둔 것이다.
    @Published var foldAll = false

    func isCollapsed(_ key: String) -> Bool { foldAll != collapsed.contains(key) }

    /// 기준과 상관없이 이 묶음을 편다 (새로 연 카드 등).
    func expand(_ key: String) {
        if foldAll { collapsed.insert(key) } else { collapsed.remove(key) }
    }

    func setAllCollapsed(_ folded: Bool) {
        foldAll = folded
        collapsed = []
    }
    @Published var toast: String?
    /// 업무 일지를 열며 GitLab·레드마인을 마지막으로 받은 때.
    var lastAutoSync: Date?
    private var toastWork: DispatchWorkItem?

    /// 지금 보기 단위로 앞뒤로 간다 (하루·주·달).
    func step(_ direction: Int) {
        switch mode {
        case .week: day = WorkDay.adding(7 * direction, to: day)
        case .month: day = WorkDay.addingMonths(direction, to: WorkDay.month(of: day).lowerBound)
        default: day = WorkDay.adding(direction, to: day)
        }
    }

    func flash(_ message: String, seconds: Double = 1.8) {
        withAnimation(.easeOut(duration: 0.15)) { toast = message }
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeIn(duration: 0.2)) { self?.toast = nil }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// 창을 다시 열면 오늘로 돌아온다. 자정을 넘겨 켜 둔 창이 어제에 머물지 않게.
    func resetToToday() {
        _ = dayChange
        day = WorkDay.today()
        lastToday = day
        dayReport = Self.defaultReport(for: day)
        editing = nil
        statusPicking = nil
    }
}

// MARK: - 글·날짜

enum WorkLogFormat {
    static let quickStatuses: [WorkStatus] = [.done, .percent(100), .percent(80), .percent(50), .percent(30), .inProgress, .ongoing]

    static func color(_ project: String) -> Color { WL.projectColor(project) }

    static func same(_ a: String, _ b: String) -> Bool {
        a.lowercased().filter { !$0.isWhitespace } == b.lowercased().filter { !$0.isWhitespace }
    }

    /// 새 줄 끝의 `(60%)`, `(상시)`를 상태로 읽는다.
    static func splitStatus(_ text: String) -> (title: String, status: WorkStatus) {
        guard text.hasSuffix(")"), let open = text.lastIndex(of: "("),
              let status = WorkStatus(label: String(text[text.index(after: open)..<text.index(before: text.endIndex)]))
        else { return (text, .done) }
        return (String(text[..<open]).trimmingCharacters(in: .whitespaces), status)
    }

    /// 묶음 머리 이름: 앞 단계는 옅게, 마지막 단계는 진하게, 사이는 `›`로.
    static func pathText(_ path: String) -> Text {
        let parts = path.components(separatedBy: " > ")
        let head = parts.dropLast().map { Text($0 + "  ›  ").foregroundColor(WL.muted) }
        let last = Text(parts.last ?? path).fontWeight(.semibold).foregroundColor(WL.text)
        return (head.reduce(Text(""), +) + last).font(.system(size: 13))
    }

    /// 줄 제목: 끝 이름을 먼저 쓰고 남은 경로는 뒤에 옅게 둬, 좁아도 이름이 잘리지 않게 한다.
    static func titleText(_ title: String) -> Text {
        let crumb = breadcrumb(title)
        guard let path = crumb.path else { return Text(title).foregroundColor(WL.text) }
        return Text(crumb.leaf).foregroundColor(WL.text)
            + Text("   " + path.replacingOccurrences(of: " > ", with: " › ")).font(.system(size: 12)).foregroundColor(WL.quiet)
    }

    /// `화면 > 기능 > 할 일`을 앞 경로와 마지막 이름으로 나눈다. 읽기 전용 줄에서 이름만 크게 보이고 경로는 아래 작은 글로 둔다.
    static func breadcrumb(_ title: String) -> (path: String?, leaf: String) {
        guard let range = title.range(of: " > ", options: .backwards) else { return (nil, title) }
        let leaf = title[range.upperBound...].trimmingCharacters(in: .whitespaces)
        let path = title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        return leaf.isEmpty || path.isEmpty ? (nil, title) : (path, leaf)
    }

    /// 제목이 그 묶음 경로 아래인지. 경로 앞뒤 빈칸이 달라도 같은 경로면 아래로 본다.
    static func isUnder(_ title: String, _ path: String) -> Bool {
        title.hasPrefix(path + " > ") || breadcrumb(title).path == path
    }

    /// 줄 제목에서 위 묶음 경로를 뗀 나머지 (`쿼리 목록 > 삭제`). 묶음 밖이거나 그 묶음 아래가 아니면 그대로.
    static func relative(_ title: String, to path: String?) -> String {
        guard let path, isUnder(title, path) else { return title }
        if title.hasPrefix(path + " > ") { return String(title.dropFirst(path.count + 3)) }
        return breadcrumb(title).leaf
    }

    /// 화면 줄을 경로 트리로 늘어놓는다 (`WorkPathTree`). 보고서는 지금처럼 같은 경로끼리만 묶어 쓴다.
    /// `pinned`는 글을 고치는 줄의 묶음 경로("" = 묶음 없음). 치는 도중 다른 묶음으로 옮겨 가거나 묶음이 풀려
    /// 초점이 풀리지 않게 그 자리에 고정한다.
    static func pathTree(_ entries: [WorkEntry], pinned: [UUID: String] = [:],
                         isFolded: (String) -> Bool = { _ in false }) -> [WorkPathTree.Item] {
        WorkPathTree.items(entries, placement: { entry in
            if let fixed = pinned[entry.id] { return fixed.isEmpty ? nil : fixed }
            return breadcrumb(entry.title).path
        }, keeps: { pinned[$0.id]?.isEmpty == false }, isFolded: isFolded)
    }

    /// 레드마인에서 함께 바뀔 칸을 짧은 말로: `할일 → 완료`, `시작 10.21`, `담당 홍길동`.
    static func fieldChanges(_ fields: WorkReport.IssueFields, current: IssueInfo?) -> [String] {
        var parts: [String] = []
        if let status = fields.status { parts.append("\(current?.status ?? "") → \(status.name)") }
        if let start = fields.startDate { parts.append(start.isEmpty ? "시작일 비움" : "시작 \(WorkReport.shortDate(start))") }
        if let due = fields.dueDate { parts.append(due.isEmpty ? "기한 비움" : "기한 \(WorkReport.shortDate(due))") }
        if let assignee = fields.assignee { parts.append("담당 \(assignee.name)") }
        return parts
    }

    static func template(for entry: WorkEntry) -> String {
        "[작업 내용]\n- \(entry.title)\n\n[연동 API]\n- \n\n[비고]\n- "
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = format
        return f
    }

    private static let dayFormatter = formatter("M월 d일 (E)")
    private static let longDayFormatter = formatter("M월 d일 EEEE")
    private static let weekdayFormatter = formatter("E")
    private static let numberFormatter = formatter("d")
    private static let timeFormatter = formatter("M/d HH:mm")
    private static let clockFormatter = formatter("HH:mm")

    static func dayTitle(_ key: String) -> String {
        WorkDay.date(key).map { dayFormatter.string(from: $0) } ?? key
    }

    /// 머리 제목: `10월 20일 화요일`
    static func longDay(_ key: String) -> String {
        WorkDay.date(key).map { longDayFormatter.string(from: $0) } ?? key
    }

    static func weekday(_ key: String) -> String {
        WorkDay.date(key).map { weekdayFormatter.string(from: $0) } ?? ""
    }

    static func dayNumber(_ key: String) -> String {
        WorkDay.date(key).map { numberFormatter.string(from: $0) } ?? ""
    }

    static func time(_ date: Date) -> String { timeFormatter.string(from: date) }

    /// 오늘이면 `14:20`, 아니면 `10/19 14:20`.
    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? clockFormatter.string(from: date) : timeFormatter.string(from: date)
    }

    /// `2026년 10월`
    static func monthTitle(_ key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]) else { return key }
        return "\(parts[0])년 \(month)월"
    }

    /// `10.20 (화)`
    static func shortDay(_ key: String) -> String {
        "\(WorkReport.shortDate(key)) (\(weekday(key)))"
    }

    /// `10월 19일 ~ 25일`, 달이 바뀌면 `9월 29일 ~ 10월 5일`.
    static func weekTitle(_ key: String) -> String {
        let week = WorkDay.week(of: key)
        let start = dayTitle(week.lowerBound).components(separatedBy: " (").first ?? ""
        let endParts = (dayTitle(week.upperBound).components(separatedBy: " (").first ?? "").components(separatedBy: " ")
        let sameMonth = week.lowerBound.prefix(7) == week.upperBound.prefix(7)
        return "\(start) ~ \(sameMonth ? endParts.last ?? "" : endParts.joined(separator: " "))"
    }

    /// 요일 이름 (그레고리력 1 일요일 … 7 토요일), 월요일부터.
    static let weekdays: [(number: Int, name: String)] = [(2, "월"), (3, "화"), (4, "수"), (5, "목"), (6, "금"), (7, "토"), (1, "일")]

    /// 달력 날짜 색: 공휴일·일요일은 빨강, 토요일은 파랑 (macOS 달력처럼). 평일은 nil.
    static func dayTint(_ key: String) -> Color? {
        if KoreanHolidays.name(on: key) != nil { return Palette.red }
        guard let date = WorkDay.date(key) else { return nil }
        switch Calendar(identifier: .gregorian).component(.weekday, from: date) {
        case 1: return Palette.red
        case 7: return Palette.blue
        default: return nil
        }
    }

    /// 요일 머리 색 (`weekdays`의 number: 1 일요일, 7 토요일).
    static func weekdayTint(_ number: Int) -> Color? {
        number == 1 ? Palette.red : number == 7 ? Palette.blue : nil
    }
}
