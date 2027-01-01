import WorkLogCore
import SwiftUI

/// 한 창 안에서 오가는 화면. 메뉴바·팝오버·알림의 단추도 새 창을 띄우지 않고 이 창의 화면을 바꾼다.
enum MainPage: String, CaseIterable {
    case usage, runners, workLog, redmine, design, hosts, ports, guide, settings

    /// 예전 버전이 따로 띄우던 창 이름. 지금은 합친 화면으로 연다 (일별 사용량은 사용량, 게임은 러너, 캘린더는 업무 일지).
    init?(windowName: String) {
        let legacy: [String: MainPage] = ["daily": .usage, "dailyDetail": .usage, "leaderboard": .runners, "game": .runners,
                                          "calendar": .workLog]
        guard let page = MainPage(rawValue: windowName) ?? legacy[windowName] else { return nil }
        self = page
    }

    var title: String {
        switch self {
        case .usage: return "사용량"
        case .runners: return "펫"
        case .workLog: return "업무 일지"
        case .design: return "피그마"
        case .hosts: return "호스트"
        case .ports: return "포트"
        case .redmine: return "레드마인"
        case .guide: return "사용법"
        case .settings: return "설정"
        }
    }

    var icon: String {
        switch self {
        case .usage: return "gauge.medium"
        case .runners: return "pawprint"
        case .workLog: return "checklist"
        case .design: return "paintpalette"
        case .hosts: return "network"
        case .ports: return "server.rack"
        case .redmine: return "list.bullet.rectangle.portrait"
        case .guide: return "questionmark.circle"
        case .settings: return "gearshape"
        }
    }

    var detail: String {
        switch self {
        case .usage: return "세션·주간 사용률, 최근 30분, 날짜별 토큰과 비용"
        case .runners: return "펫 고르기와 만들기, 꾸미기, 게임"
        case .workLog: return "업무 일지와 일일·주간 보고, 레드마인 보내기"
        case .design: return "피그마 화면설계서의 메뉴·화면별 변경 기록"
        case .hosts: return "/etc/hosts 묶음별 켜기·끄기, 정리, 직전 판 되돌리기"
        case .ports: return "열려 있는 로컬 포트 보기, 종료, 다른 포트로 재시작"
        case .redmine: return "레드마인 일감 보기·고치기·댓글, 저장한 질의"
        case .guide: return "메뉴마다 짧은 영상으로 쓰는 순서 보기"
        case .settings: return "일반, 알림, 창 배치, 클립보드, GitLab·레드마인·팀즈·피그마 연동"
        }
    }

    /// 들른 뒤로 숨겨 두고 다시 쓰는 화면 (MainWindowView.content 참고).
    static let kept: [MainPage] = [.workLog, .design, .redmine]

    /// 게임 화면처럼 늘 어둡게 그리는 화면. 이 화면에서는 창 전체를 어둡게 한다. 나머지는 시스템 모습을 따른다.
    var isDark: Bool { self == .runners }
    /// 러너 무대가 있는 화면. 팝오버 무대와 동시에 띄우지 않는다.
    var hasStage: Bool { self == .runners }

    /// 아이콘 막대의 묶음: Claude 사용량, 업무 기록, 개발 도구. 묶음 사이에 줄을 긋는다.
    static let groups: [[MainPage]] = [[.usage, .runners], [.workLog, .redmine], [.design, .hosts, .ports]]
}

/// 창 안의 이동 기록. Finder·시스템 설정처럼 뒤로·앞으로를 쓴다.
final class MainNavigator: ObservableObject {
    /// 창을 막 띄우는 중. 목록이 긴 화면은 창이 뜬 다음에 그려, 누른 뒤 한참 아무 반응이 없어 보이지 않게 한다.
    @Published var opening = false
    @Published private(set) var page: MainPage = .usage {
        didSet { HangWatch.note(screen: page.title) }
    }
    @Published private(set) var back: [MainPage] = []
    @Published private(set) var forward: [MainPage] = []
    /// 창을 연 뒤 한 번이라도 들른 화면. 업무 일지는 들른 뒤로 떠나도 버리지 않고 숨겨 두어 다시 올 때 바로 보인다.
    @Published private(set) var visited: Set<MainPage> = [.usage]

    func go(_ next: MainPage) {
        guard next != page else { return }
        back.append(page)
        forward.removeAll()
        page = next
        visited.insert(next)
    }

    func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(page)
        page = previous
        visited.insert(previous)
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(page)
        page = next
        visited.insert(next)
    }

    /// 닫혀 있던 창을 열 때. 사용량을 처음 화면으로 깔아 두어 뒤로 가면 사용량이 나온다.
    func start(at first: MainPage) {
        back = first == .usage ? [] : [.usage]
        forward = []
        page = first
        visited = [first]
    }
}

/// 앱 창: 왼쪽 아이콘 막대와 고른 화면. 뒤로·앞으로와 화면 이름은 창 도구 막대(MainToolbar)에 있다.
struct MainWindowView: View {
    // 사용량은 몇 초마다 바뀌어, 창 전체가 아니라 그것을 보이는 화면만 다시 그리게 지켜보지 않고 넘기기만 한다
    let engine: UsageEngine
    let settings: AppSettings
    @ObservedObject var navigator: MainNavigator
    let workLogPage: WorkLogPage
    let settingsTab: SettingsTabState
    /// 디자인 화면 상태. 앱은 하나를 계속 쓰고, 화면 점검은 화면마다 따로 넘긴다.
    var designPage: DesignHistoryPage = .shared
    var importRunner: () -> Void = {}
    var performTrick: (Trick) -> Void = { _ in }

    static let railWidth: CGFloat = 72

    @StateObject private var guide = GuideState()

    var body: some View {
        HStack(spacing: 0) {
            rail
            Rectangle().fill(WL.border).frame(width: 1)
            VStack(spacing: 0) {
                hint
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // 업무 일지의 "연동 설정"·"레드마인 연결" 단추는 이 창의 설정 화면 업무 일지 칸으로 간다
        .onReceive(workLogPage.$showsSettings.filter { $0 }) { _ in
            workLogPage.showsSettings = false
            settingsTab.selection = .workLog
            navigator.go(.settings)
        }
        // 피그마 화면의 연동 상태·"피그마 연결하기"는 설정 화면의 피그마 칸으로 간다
        .onReceive(designPage.$showsSettings.filter { $0 }) { _ in
            designPage.showsSettings = false
            settingsTab.selection = .figma
            navigator.go(.settings)
        }
        .frame(minWidth: AppWindow.minSize.width, idealWidth: AppWindow.size.width,
               minHeight: AppWindow.minSize.height, idealHeight: AppWindow.size.height)
    }

    // MARK: 아이콘 막대

    private var rail: some View {
        VStack(spacing: 4) {
            ForEach(Array(MainPage.groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Rectangle().fill(WL.border).frame(width: 28, height: 1).padding(.vertical, 4)
                }
                ForEach(group, id: \.self) { page in railItem(page) }
            }
            Spacer()
            railItem(.guide)
            railItem(.settings)
        }
        .padding(.top, 10)
        .padding(.bottom, 14)
        .frame(width: Self.railWidth)
        .frame(maxHeight: .infinity)
        .background(SidebarMaterial())
    }

    /// 처음 연 화면 위에 사용법을 권하는 한 줄.
    @ViewBuilder private var hint: some View {
        if ProcessInfo.processInfo.environment["RUNTIME_NO_GUIDE_HINT"] == nil,
           let topic = GuideTopic.topic(for: navigator.page), topic.id != "usage",
           !guide.dismissed.contains(topic.id), !GuideSeen.has(topic.id), navigator.page != .guide {
            GuideHint(show: {
                GuideSeen.mark(topic.id)
                guide.dismissed.insert(topic.id)
                guide.selected = topic
                navigator.go(.guide)
            }, dismiss: {
                GuideSeen.mark(topic.id)
                guide.dismissed.insert(topic.id)
            })
            .id(topic.id)
            .onDisappear {
                // 한 번 보고 다른 화면으로 갔으면 다시 권하지 않는다. 사용법은 왼쪽 아래에 늘 있다
                guard CommandLine.arguments.count == 1, ProcessInfo.processInfo.environment["RUNTIME_MENU_CHECK"] == nil else { return }
                GuideSeen.mark(topic.id)
            }
        }
    }

    private func openGuideTarget(_ target: GuideTopic.Target) {
        switch target {
        case .page(let page): navigator.go(page)
        case .settings(let tab):
            settingsTab.selection = tab
            navigator.go(.settings)
        }
    }

    private func railItem(_ page: MainPage) -> some View {
        let on = navigator.page == page
        // 설정은 macOS 관례대로 ⌘,로, 나머지는 위에서부터 ⌘1, ⌘2…
        let number = MainPage.allCases.firstIndex(of: page).map { $0 + 1 } ?? 0
        let key: KeyEquivalent = page == .settings ? "," : page == .guide ? "/" : KeyEquivalent(Character(String(number)))
        return Button {
            // 사용법은 지금 보던 화면의 주제로 열린다
            if page == .guide, let topic = GuideTopic.topic(for: navigator.page) { guide.selected = topic }
            navigator.go(page)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: page.icon)
                    .font(.system(size: 17, weight: .regular))   // 굵기를 바꾸면 글리프 폭이 달라져 누를 때마다 위치가 흔들린다
                    .frame(width: 42, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(on ? WL.selected : .clear))
                Text(page.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(on ? WL.accent : Color.secondary)
            .frame(width: Self.railWidth - 6, height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: .command)
        .tip("\(page.title) (⌘\(page == .settings ? "," : page == .guide ? "/" : String(number))) · \(page.detail)")
        .accessibilityLabel(page.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: 화면

    /// 업무 일지는 만드는 데 오래 걸려(달력·보고서·레드마인 목록) 한 번 들른 뒤로는 숨겨 두고 다시 쓴다.
    /// 숨긴 동안은 단축키와 클릭을 받지 않게 끈다. 무대가 있는 화면은 숨겨도 애니메이션이 돌고,
    /// 설정은 떠날 때 연동을 다시 받아야 해서 매번 새로 만든다.
    private var content: some View {
        let page = navigator.page
        return ZStack {
            ForEach(MainPage.kept.filter { navigator.visited.contains($0) }, id: \.self) { kept in
                let shown = page == kept
                Group {
                    if kept == .workLog {
                        WorkLogView(store: .shared, page: workLogPage, isActive: shown, openOverdue: openOverdue)
                    } else if kept == .design, navigator.opening {
                        Color.clear
                    } else if kept == .design {
                        DesignHistoryView(sync: .shared, settings: .shared, page: designPage, isActive: shown)
                    } else {
                        screen(kept)
                    }
                }
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)
                .disabled(!shown)
                .accessibilityHidden(!shown)
            }
            if !MainPage.kept.contains(page) { screen(page) }
        }
        // 화면을 떠나며 숨긴 화면의 글 칸에 초점이 남으면 치는 글이 보이지 않는 곳으로 간다
        .onChange(of: page) { _ in NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    /// 업무 일지 달력의 "마감이 지난 내 일감"에서 레드마인 화면을 기한 지남으로 걸러 연다.
    private var openOverdue: () -> Void {
        { [navigator] in
            RedmineStore.shared.showOverdue()
            navigator.go(.redmine)
        }
    }

    @ViewBuilder
    private func screen(_ page: MainPage) -> some View {
        switch page {
        case .usage, .runners:
            let popover = PopoverView(engine: engine, settings: settings,
                        openSettings: { [navigator] in navigator.go(.settings) },
                        importRunner: importRunner,
                        openWorkLog: { [navigator] in navigator.go(.workLog) },
                        openDesign: { [navigator] in navigator.go(.design) },
                        performTrick: performTrick,
                        layout: page == .usage ? .usagePage : .runnersPage)
            // 러너 화면만 늘 어둡게, 사용량은 시스템 모습을 그대로 따른다
            if page.isDark {
                popover.id(page).environment(\.colorScheme, .dark)
            } else {
                popover.id(page)
            }
        case .workLog:
            WorkLogView(store: .shared, page: workLogPage, openOverdue: openOverdue)
        case .design:
            DesignHistoryView(sync: .shared, settings: .shared, page: designPage)
        case .hosts:
            HostsView(store: .shared, page: .shared)
        case .ports:
            PortsView(store: .shared, page: .shared)
        case .redmine:
            RedmineView(store: .shared, settings: .shared, workLogPage: workLogPage,
                        openWorkLogSend: { [navigator, workLogPage] in
                            workLogPage.search = ""
                            workLogPage.day = WorkDay.today()
                            workLogPage.mode = .day
                            workLogPage.preview = .redmine
                            navigator.go(.workLog)
                        })
        case .guide:
            GuideView(state: guide, open: openGuideTarget)
        case .settings:
            SettingsView(settings: settings, engine: engine, tab: settingsTab, workLog: workLogPage,
                         openRunners: { [navigator] in navigator.go(.runners) })
        }
    }
}
