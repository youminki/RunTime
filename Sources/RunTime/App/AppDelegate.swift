import AppKit
import WindowKit
import ClipKit
import SwiftUI
import Combine
import UsageCore
import WorkLogCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {

    private var statusItem: NSStatusItem!
    private let animator = SpriteAnimator()
    /// 러너 레이어를 담는 뷰. AppKit이 버튼 레이어를 다시 만들어도 러너가 사라지지 않게 따로 둔다.
    private let spriteView = PassthroughLayerView()
    /// 러너 바로 옆 사용률 글자. 버튼 제목은 양옆 여백이 커서 직접 둔다.
    private let percentLabel: PassthroughLabel = {
        let label = PassthroughLabel(labelWithString: "")
        label.setAccessibilityElement(false)
        return label
    }()
    private var currentLabel: StatusLabel?
    private let engine = UsageEngine()
    private var popover: NSPopover?
    /// 앱이 일부러 닫는 중인지. 아니면 팝오버 안을 누른 순간에는 닫지 않는다 (popoverShouldClose).
    private var closingPopover = false
    /// 사용량·게임·업무 일지·설정을 한 창에서 오간다. 화면마다 창을 따로 띄우지 않는다.
    private var mainWindow: NSWindow?
    private let navigator = MainNavigator()
    private var mainToolbar: MainToolbar?
    private let workLogPage = WorkLogPage.shared
    private var welcomeWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []
    private let settingsTab = SettingsTabState(.general)
    /// 메뉴바 항목이 « 안에 숨었을 때 팝오버를 붙이는 보이지 않는 창.
    private var anchorWindow: NSWindow?
    /// 팝오버 창이 커지거나 움직일 때 윗변을 붙이는 관찰자.
    private var popoverFrameObservers: [NSObjectProtocol] = []
    private var outsideClickMonitors: [Any] = []
    private var closedByOutsideClick: TimeInterval = 0
    private var terminateSource: DispatchSourceSignal?
    private var reopening = false

    /// 디자인 기록은 뒤에서 저장해서, 확인 표시 직후 끄면 마지막 저장이 빠지지 않게 기다린다.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            DesignSync.shared.flush()
            ClipRuntime.terminate()
        }
        HangWatch.appWillTerminate()
    }

    /// runtime-window://execute-action?name=left-half 같은 창 배치 주소 (Rectangle의 rectangle:// 주소와 같은 꼴).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { _ = WindowLayout.shared.open(url) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 없앤 호감도 기능이 남긴 값
        for key in ["bondSnacks", "bondAffection", "bondFrames"] { UserDefaults.standard.removeObject(forKey: key) }
        PetWatcher.shared.start(settings: engine.settings)
        // 점검용: 앱 창의 한 화면을 바로 연다 (UI 자동화로 눌러 볼 때)
        if let name = ProcessInfo.processInfo.environment["RUNTIME_OPEN_PAGE"], let page = MainPage(rawValue: name) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.showMain(page)
                if ProcessInfo.processInfo.environment["RUNTIME_SHEET_CHECK"] != nil { MainActor.assumeIsolated { RedmineFlowCheck.sheets() } }
                if let folder = ProcessInfo.processInfo.environment["RUNTIME_MENU_CHECK"], let self {
                    MainActor.assumeIsolated {
                        MenuCheck.run(window: { [weak self] in self?.mainWindow }, reopen: { [weak self] in self?.showMain(.design) }, navigator: self.navigator, page: self.workLogPage, folder: folder)
                    }
                }
            }
        }
        EditMenu.install()
        animator.canvas = MenuBarCanvas(barHeight: NSStatusBar.system.thickness, zoom: engine.settings.runnerSize.zoom,
                                        backing: NSScreen.main?.backingScaleFactor ?? 2)
        statusItem = NSStatusBar.system.statusItem(withLength: animator.canvas.size.width + 4)
        // 이름이 있어야 사용자가 ⌘로 끌어 옮긴 자리를 macOS가 기억한다. 없으면 켤 때마다 맨 왼쪽에 놓여
        // 메뉴가 긴 앱이 앞에 오면 가장 먼저 «로 접힌다.
        statusItem.autosaveName = "RunTime"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            // 오른쪽 클릭(또는 control 클릭)은 빠른 메뉴, 왼쪽 클릭은 사용량 창
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        if let button = statusItem.button {
            // 버튼 크기·글자 배치는 투명한 자리 표시 이미지로 잡고, 러너는 그 위 레이어에서 재생한다.
            button.image = placeholder(for: animator.canvas)
            spriteView.layer = animator.layer
            spriteView.wantsLayer = true
            button.addSubview(spriteView)
            layoutSprite()
        }
        animator.appearanceProvider = { [weak self] in
            self?.statusItem.button?.effectiveAppearance
        }
        animator.characterProvider = { [weak self] in
            self?.engine.settings.character ?? Runner.cat.character
        }
        animator.themeProvider = { [weak self] in
            self?.engine.settings.spriteTheme ?? .auto
        }
        animator.smoothnessProvider = { [weak self] in
            self?.engine.settings.smoothness ?? .smooth
        }
        animator.tricksEnabledProvider = { [weak self] in
            self?.engine.settings.tricksEnabled ?? true
        }
        animator.livelinessProvider = { [weak self] in
            self?.engine.settings.liveliness ?? .normal
        }
        animator.compactProvider = { [weak self] in self?.currentLabel != nil }
        animator.set(display: .normal(.sleeping))
        // 설정·업무 일지 창이나 파일 고르는 창을 쓰는 중에는 업데이트가 앱을 끄지 않게 본다.
        // 업무 일지 창은 하루 종일 열어 두기도 해서, 다른 앱을 쓰는 동안은 쓰는 중으로 보지 않는다
        AppUpdater.shared.isInUse = { [weak self] in
            self?.popover?.isShown == true || NSApp.modalWindow != nil
                || NSApp.windows.contains { $0.attachedSheet != nil }
                || (NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) })
        }
        AppUpdater.shared.openWindows = { [weak self] in
            guard let self else { return [] }
            return mainWindow?.isVisible == true ? ["main:" + navigator.page.rawValue] : []
        }
        AppUpdater.shared.start()
        watchUpdateNews()
        CrashReports.sendNew()
        // 충돌 보고와 겹쳐 서버의 1분 한도에 걸리지 않게 늦게 보낸다
        ProblemReporter.schedulePending(after: 60)
        HangWatch.start()
        // 자동 업데이트는 다른 앱을 쓰는 동안 일어나므로, 다시 연 창이 그 앱의 초점을 빼앗지 않게 뒤에 둔다
        reopening = true
        for name in AppUpdater.shared.takeWindowsToReopen() {
            // 예전 버전이 남긴 창 이름(workLog 등)도 같은 화면으로 연다
            let key = name.hasPrefix("main:") ? String(name.dropFirst(5)) : name
            if let page = MainPage(windowName: key) { showMain(page) }
        }
        reopening = false
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .filter { ($0.object as? NSWindow)?.styleMask.contains(.titled) == true }
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification))
            .sink { _ in AppUpdater.shared.appClosedWindow() }
            .store(in: &cancellables)
        // install.sh가 pkill(SIGTERM)로 끄면 종료 알림 없이 꺼져, 일지에 마지막으로 친 글자가 저장되지 않는다
        signal(SIGTERM, SIG_IGN)
        let terminateSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminateSource.setEventHandler {
            // 시트나 알림 창이 떠 있으면 terminate가 무시돼, 앱은 옛 것이 도는데 번들만 바뀐다
            for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
            NSApp.terminate(nil)
        }
        terminateSource.resume()
        self.terminateSource = terminateSource
        // 메뉴바가 있는 화면이 바뀌면(레티나↔일반, 메뉴바 높이) 레이어 배율과 칸 크기를 맞춘다
        NotificationCenter.default.publisher(for: NSWindow.didChangeBackingPropertiesNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification),
                   NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification,
                                                        object: statusItem.button?.window))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.layoutSprite() }
            .store(in: &cancellables)
        statusItem.button?.setAccessibilityLabel("RunTime 사용량")

        Publishers.CombineLatest(engine.$sessionGauge, engine.$weeklyGauge)
            .map { Self.tooltip(session: $0, weekly: $1) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in self?.statusItem.button?.toolTip = text }
            .store(in: &cancellables)

        // 남은 시간 표시는 값이 그대로여도 분마다 줄어야 해서 30초마다 다시 만든다
        let clock = Timer.publish(every: 30, on: .main, in: .common).autoconnect().map { _ in () }.prepend(())
        Publishers.CombineLatest4(engine.$sessionGauge, engine.$weeklyGauge, engine.settings.$menuBarLabel,
                                  engine.$sessionResetsAt.combineLatest(clock).map(\.0))
            .map { Self.statusLabel($2, session: $0, weekly: $1, resetsAt: $3) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] label in self?.applyStatusLabel(label) }
            .store(in: &cancellables)

        // 잠자기 동안 공식 값이 유예 시간을 넘겼을 수 있다. 네트워크가 붙을 틈을 두고 다시 읽는다.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .delay(for: .seconds(5), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.engine.refreshNow(forceOfficial: true)
                ProblemReporter.schedulePending(after: 30)
            }
            .store(in: &cancellables)

        // 러너·색상·부드러움 변경 → 프레임 다시 그리기 (@Published는 값이 바뀌기 전에 알리므로 한 박자 뒤에)
        engine.settings.$spriteTheme.dropFirst().map { _ in }
            .merge(with: engine.settings.$runner.dropFirst().map { _ in },
                   engine.settings.$smoothness.dropFirst().map { _ in },
                   engine.settings.$customRunnerID.dropFirst().map { _ in },
                   engine.settings.$runnerSize.dropFirst().map { _ in },
                   CustomRunnerStore.shared.$runners.dropFirst().map { _ in },
                   PetdexStore.shared.$pets.dropFirst().map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.animator.reloadFrames()
                // 러너가 바뀌면 몸 폭도 바뀌어 숫자 자리를 다시 잡는다
                self?.resizeStatusItem()
            }
            .store(in: &cancellables)
        engine.settings.$liveliness.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.animator.scheduleIdleTrick() }
            .store(in: &cancellables)
        engine.settings.$runnerSize.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.layoutSprite() }
            .store(in: &cancellables)

        // 한도 표시(§F2): 쉬는 중이면 지침·경고 자세, 토큰을 쓰는 중이면 속도대로 달리며 경고만 얹는다
        Publishers.CombineLatest(engine.$catState, engine.$alertLevel)
            .map { SpriteDisplay(state: $0, level: $1) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] display in
                guard let self else { return }
                let resting = self.animator.display?.isResting
                self.animator.set(display: display)
                // 잠들거나 깨면 몸 길이가 달라 숫자 자리를 다시 잡는다
                if self.currentLabel != nil, resting != display.isResting { self.resizeStatusItem() }
            }
            .store(in: &cancellables)

        // Claude가 일을 마치면 메뉴바 러너가 손을 흔들며 알린다 (다른 창을 보고 있어도 눈에 띄게). 오래 걸린 작업이면 축하한다.
        // 오래 걸린 작업이고 사용량 창이 닫혀 있으면 알림도 보낸다. 짧은 대답마다 보내면 대화하는 동안 계속 울린다.
        engine.turnEnded
            .sink { [weak self] turn in
                guard let self else { return }
                if let trick = SpriteAnimator.trick(turnIsLong: turn.isLong, style: self.engine.settings.liveliness) {
                    self.animator.perform(trick)
                }
                guard self.engine.settings.claudeDoneAlertEnabled, turn.duration >= Self.claudeDoneMinimum,
                      self.popover?.isShown != true,
                      // 무대가 보이면 러너가 말풍선으로 알리니 알림은 보내지 않는다
                      !(self.mainWindow?.isVisible == true && self.navigator.page.hasStage) else { return }
                let minutes = Int((turn.duration / 60).rounded())
                let body = [turn.project, "\(minutes)분 걸림"].compactMap { $0 }.joined(separator: " · ")
                // 일하던 앱을 찾았을 때만 '열기'를 둔다. 세션을 닫았으면 열어 볼 곳이 없다
                DispatchQueue.global(qos: .utility).async {
                    let host = turn.project.flatMap(ClaudeHost.find(project:))
                    Notifier.shared.send(title: "Claude 작업이 끝났습니다", body: body,
                                         opens: host == nil ? nil : .claude, context: turn.project,
                                         actionTitle: host.map { "\($0.app.localizedName ?? "작업하던 앱")에서 보기" },
                                         closesAfter: 20)
                }
            }
            .store(in: &cancellables)

        // 같은 단계 안에서도 많이 쓸수록 빨리 달리고, 사용량 흐름의 순간마다 동작으로 반응한다
        engine.$tempo
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.animator.setTempo($0) }
            .store(in: &cancellables)
        // 꺼낸 펫은 메뉴바와 같은 상태·동작을 쓴다
        let pet = DesktopPet.shared
        pet.displayProvider = { [weak self] in self?.animator.display ?? .normal(.walking) }
        pet.characterProvider = { [weak self] in self?.engine.settings.character ?? Runner.cat.character }
        pet.themeProvider = { [weak self] in self?.engine.settings.spriteTheme ?? .auto }
        pet.companionProvider = { GameDecor.shared.companion }
        pet.tempoProvider = { [weak self] in self?.engine.tempo ?? 1 }
        pet.sizeProvider = { [weak self] in CGFloat(self?.engine.settings.desktopPetSize ?? 1) }
        pet.modeProvider = { [weak self] in self?.engine.settings.desktopPetMode ?? .pinned }
        pet.pinnedProvider = { [weak self] in self?.engine.settings.desktopPetSpot }
        pet.onSize = { [weak self] in self?.engine.settings.desktopPetSize = Double($0) }
        pet.onMode = { [weak self] in self?.engine.settings.desktopPetMode = $0 }
        pet.onPin = { [weak self] in self?.engine.settings.desktopPetSpot = $0 }
        pet.openPage = { [weak self] in self?.showMain($0) }
        pet.perform = { [weak self] trick in _ = self?.animator.perform(trick) }
        pet.onChange = { [weak self] shown in
            if self?.engine.settings.desktopPet != shown { self?.engine.settings.desktopPet = shown }
        }
        if engine.settings.desktopPet { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pet.show() } }

        engine.reacted
            .sink { [weak self] reaction in
                guard let self, self.engine.settings.tricksEnabled else { return }
                self.animator.perform(SpriteAnimator.trick(for: reaction))
            }
            .store(in: &cancellables)

        WindowLayout.shared.openSettings = { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.openSettings(tab: .windows)
        }
        WindowLayout.shared.launch()
        Clipboard.shared.openSettings = { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.openSettings(tab: .clipboard)
        }
        Clipboard.shared.launch()

        // 알림을 누르면 그 내용을 볼 수 있는 화면을 연다
        Notifier.shared.onOpen = { [weak self] destination, context in
            guard let self else { return }
            switch destination {
            case .usage:
                // 앱 창을 띄워 두었으면 그 창의 사용량으로, 아니면 팝오버로
                if self.mainWindow?.isVisible == true {
                    self.showMain(.usage)
                } else {
                    NSApp.activate(ignoringOtherApps: true)
                    if self.popover?.isShown != true { self.togglePopover() }
                }
            case .daily:
                self.openDailyDetail()
            case .workLog:
                // 지금 보던 범위가 아니라 오늘을 연다. 보낼 일감이 없으면 일일보고를 복사하라는 알림이다
                let today = WorkDay.today()
                let waiting = WorkLogStore.shared.log.entries(on: today).contains(where: \.needsRedmine)
                self.workLogPage.search = ""
                self.workLogPage.day = today
                self.workLogPage.mode = .day
                self.workLogPage.dayReport = .progress
                self.workLogPage.preview = waiting ? .redmine : .report
                self.openWorkLog()
            case .design:
                self.showMain(.design)
            case .hosts:
                self.showMain(.hosts)
            case .ports:
                self.showMain(.ports)
            case .claude:
                // Claude가 일하던 터미널·편집기를 앞으로 가져온다 (Orca면 그 터미널 탭까지). 그새 닫았으면 아무것도 열지 않는다
                DispatchQueue.global(qos: .userInitiated).async {
                    if let host = context.flatMap(ClaudeHost.find(project:)) { ClaudeHost.open(host) }
                }
            }
        }
        // 설정 창을 열어 둔 채 시스템 설정에서 자동 시작을 바꾸고 돌아와도 맞게 보이게
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.engine.settings.reloadLaunchAtLogin() }
            .store(in: &cancellables)
        Notifier.shared.requestAuthorization()
        engine.start()
        startAccountSwitcher()
        WorkLogSync.shared.start()
        MainActor.assumeIsolated { DesignSync.shared.start() }
        // 기한 지난 호스트는 켤 때와 한 시간마다 본다 (알림은 하루 한 번)
        MainActor.assumeIsolated { HostsStore.shared.remindExpired() }
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { HostsStore.shared.remindExpired() }
        }
        // 처음 설치한 사람에게만 한 번. 러너가 메뉴바에 자리 잡은 뒤에 띄운다
        if LegacyMigration.isFreshInstall && LaunchAtLogin.available {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.openWelcome() }
        }
    }

    /// 업데이트 소식을 사용량 창을 열지 않아도 메뉴바 러너 아래 말풍선으로 알린다. 같은 소식은 한 번만.
    /// 새 버전이 있으면 바뀔 점과 '업데이트' 단추를, 업데이트 뒤 처음 켜지면 바뀐 점을 핵심 몇 줄로 보인다.
    private func watchUpdateNews() {
        // 레드마인 새 일감, 디자인 변경 같은 소식도 같은 말풍선으로 띄운다. 사용량 창이 열려 있으면 가리지 않게 넘긴다
        MenuBarNews.open = { [weak self] page in self?.showMain(page) }
        MenuBarNews.post = { [weak self] content in self?.postBubble(content) }
        // 펫을 꺼내 두었으면 다른 화면의 알림도 시스템 알림 대신 펫 위 말풍선으로 띄운다
        Notifier.shared.bubble = { [weak self] title, body, destination, context, actionTitle, lifetime in
            guard let self, DesktopPet.shared.isShown else { return false }
            let items = body.split(separator: "\n").map(String.init)
            // 저절로 닫히는 소식은 다시 켰을 때 되살리지 않는다
            if let destination {
                self.postBubble(.init(title: title, items: items,
                                      actionTitle: actionTitle ?? "열기", action: { Notifier.shared.onOpen(destination, context) },
                                      link: "notify:\(destination.rawValue)" + (context.map { ":\($0)" } ?? ""),
                                      keeps: lifetime == nil, closesAfter: lifetime))
            } else {
                self.postBubble(.init(title: title, items: items, keeps: lifetime == nil, closesAfter: lifetime))
            }
            return true
        }
        let updater = AppUpdater.shared
        let shownKey = "menuBarNewsShown"
        // 다시 켠 뒤 되살린 말풍선의 단추를 잇는다
        MenuBarBubble.resolve = { link in
            let parts = link.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            switch parts[0] {
            case "page": return MainPage(rawValue: parts[1]).map { page in { MenuBarNews.open(page) } }
            case "notify":
                // "notify:<화면>" 또는 "notify:<화면>:<값>"
                let rest = parts[1].split(separator: ":", maxSplits: 1).map(String.init)
                let context = rest.count == 2 ? rest[1] : nil
                // 예전에 남긴 사용량 단추는 열어 볼 게 없어 단추 없이 되살린다
                guard let destination = Notifier.Destination(rawValue: rest[0]), destination != .usage else { return nil }
                return { Notifier.shared.onOpen(destination, context) }
            default: return nil
            }
        }
        // 러너와 꺼낸 펫이 자리 잡은 뒤에 지난번에 닫지 않은 소식을 다시 띄운다
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            MenuBarBubble.shared.restore(at: self.bubbleAnchor)
        }
        func showOnce(_ key: String, title: String, lines: [String], action: (String, () -> Void)?, keeps: Bool = true,
                      closesAfter: TimeInterval? = nil) {
            let items = UpdateDigest.make(lines)
            guard UserDefaults.standard.string(forKey: shownKey) != key, !items.isEmpty,
                  self.postBubble(.init(title: title, items: items, actionTitle: action?.0, action: action?.1,
                                        keeps: keeps && closesAfter == nil, closesAfter: closesAfter))
            else { return }
            UserDefaults.standard.set(key, forKey: shownKey)
        }
        // 업데이트하고 처음 켜졌을 때: 러너가 자리 잡은 뒤에 바뀐 점을 보인다
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            let notes = updater.patchSource
            guard notes.at > 0 else { return }
            showOnce("notes-\(Int(notes.at))", title: "업데이트했습니다", lines: notes.lines, action: nil, closesAfter: 30)
        }
        // 자동으로 받지 못한 새 버전: 무엇이 바뀌는지와 함께 바로 받을 단추를 둔다
        updater.$target
            .combineLatest(updater.$state)
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { target, _ in
                guard let target, updater.hasPendingUpdate else { return }
                showOnce("pending-\(target)", title: "새 버전이 있습니다", lines: updater.incomingLines,
                         action: ("지금 업데이트", { updater.update() }), keeps: false, closesAfter: UsageEngine.newsLifetime)
            }
            .store(in: &cancellables)
    }

    /// 말풍선은 꺼낸 펫 위에, 펫이 없으면 메뉴바 러너 아래에 띄운다. 펫을 넣으면 메뉴바 아래로 옮겨 간다.
    /// 메뉴바 아래에 띄울 때 사용량 창이 열려 있으면 가리지 않게 넘긴다. 띄웠으면 true.
    @discardableResult
    private func postBubble(_ content: MenuBarBubble.Content) -> Bool {
        guard DesktopPet.shared.bubbleTarget != nil || (popover?.isShown != true && statusItem.button?.window != nil) else { return false }
        MenuBarBubble.shared.show(content, at: bubbleAnchor)
        // 말풍선만 뜨면 다른 창을 보다 놓치기 쉬워 펫이 손을 흔든다
        if DesktopPet.shared.isShown { _ = animator.perform(.greet) }
        return true
    }

    /// 말풍선 자리: 꺼낸 펫 위, 없으면 메뉴바 러너 아래.
    private var bubbleAnchor: () -> (rect: NSRect, above: Bool)? {
        { [weak self] in
            if let target = DesktopPet.shared.bubbleTarget { return (target, true) }
            guard let frame = self?.statusItem.button?.window?.frame else { return nil }
            return (frame, false)
        }
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showQuickMenu()
        } else if ProcessInfo.processInfo.systemUptime - closedByOutsideClick > 0.3 {
            // 모니터마다 있는 펫을 누른 것도 바깥 클릭으로 올 수 있다. 그 클릭으로 방금 닫았으면 다시 열지 않는다
            togglePopover()
        }
    }

    /// 메뉴바 앱에서 흔히 기대하는 오른쪽 클릭 메뉴. 사용량 창을 열지 않고 자주 쓰는 곳으로 바로 간다.
    private func showQuickMenu() {
        closePopover()
        let menu = NSMenu()
        func add(_ title: String, shortcut: String = "", action: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuAction(action)
            Self.show(shortcut: shortcut, on: item)
            menu.addItem(item)
        }
        let line = Self.tooltip(session: engine.sessionGauge, weekly: engine.weeklyGauge)
        menu.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        // 이름과 순서를 앱 창의 아이콘 막대와 같게 둔다
        add("사용량") { [weak self] in self?.togglePopover() }
        addAccountMenu(to: menu)
        menu.addItem(.separator())
        add("펫") { [weak self] in self?.showMain(.runners) }
        add(DesktopPet.shared.isShown ? "펫 넣기" : "펫 꺼내기") { DesktopPet.shared.toggle() }
        menu.addItem(.separator())
        add("업무 일지") { [weak self] in self?.openWorkLog() }
        add("업무 한 줄 적기") {
            QuickAddPanel.shared.show()
        }
        add("레드마인") { [weak self] in self?.showMain(.redmine) }
        menu.addItem(.separator())
        let unseenDesign = MainActor.assumeIsolated { DesignSync.shared.unseenCount }
        add(unseenDesign > 0 ? "피그마 (새 변경 \(unseenDesign)건)" : "피그마") { [weak self] in self?.showMain(.design) }
        addHostsMenu(to: menu)
        addPortsMenu(to: menu)
        menu.addItem(.separator())
        if Clipboard.shared.enabled {
            add("클립보드", shortcut: Clipboard.shared.hotKeyLabel) { Clipboard.shared.toggleBar() }
        } else {
            add("클립보드 켜기…") { [weak self] in self?.openSettings(tab: .clipboard) }
        }
        if WindowLayout.shared.enabled {
            // 따로 둔 메뉴바 아이콘의 메뉴와 같은 것을 하나 더 만든다 (한 메뉴는 한 자리에만 붙는다)
            let windows = WindowMenu()
            windows.openSettings = WindowLayout.shared.openSettings
            windows.openPalette = { WindowPalette.shared.show() }
            let parent = NSMenuItem(title: "창 배치", action: nil, keyEquivalent: "")
            parent.submenu = windows.menu
            parent.representedObject = windows
            menu.addItem(parent)
        }
        menu.addItem(.separator())
        add("설정…") { [weak self] in self?.openSettings() }
        add("사용법") { [weak self] in self?.showMain(.guide) }
        add("문제 보내기…") { [weak self] in
            ProblemReportWindow.shared.show(usage: self.map { "\($0.engine.officialStatus)" } ?? "")
        }
        menu.addItem(.separator())
        add("RunTime 종료") { NSApp.terminate(nil) }
        // 메뉴를 잠깐 붙여 눌린 자리에 띄우고 바로 떼어, 왼쪽 클릭은 계속 사용량 창을 연다
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    /// `⇧⌘V` 같은 조합을 메뉴 오른쪽 단축키 자리에 보인다. 글자 하나로 끝나지 않는 키(스페이스, F1)는 제목 뒤에 붙인다.
    static func show(shortcut: String, on item: NSMenuItem) {
        let symbols: [Character: NSEvent.ModifierFlags] = ["⌃": .control, "⌥": .option, "⇧": .shift, "⌘": .command]
        let key = shortcut.drop { symbols[$0] != nil }
        guard key.count == 1 else {
            if !shortcut.isEmpty { item.title += " (\(shortcut))" }
            return
        }
        item.keyEquivalent = key.lowercased()
        item.keyEquivalentModifierMask = NSEvent.ModifierFlags(shortcut.compactMap { symbols[$0] })
    }

    /// Claude 계정이 둘 이상이면 고를 수 있는 하위 메뉴. 하나뿐이면 늘리는 법을 설정에서 보여 준다.
    private func addAccountMenu(to menu: NSMenu) {
        let switcher = AccountSwitcher.shared
        // 저장하지 못한 계정(키체인을 안 쓰는 실행 등)이어도 지금 로그인한 계정은 보이게 엔진 값을 먼저 쓴다
        let email = engine.account?.email ?? switcher.active?.email
        let parent = NSMenuItem(title: email.map { "Claude 계정: \($0)" } ?? "Claude 계정",
                                action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for account in switcher.accounts {
            let note = account.needsLogin == true ? "  (다시 로그인 필요)" : Self.usageNote(account.lastUsage)
            let item = NSMenuItem(title: account.label + note,
                                  action: #selector(runMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.state = account.id == (engine.account?.uuid ?? switcher.activeID) ? .on : .off
            item.isEnabled = !switcher.switching
            item.representedObject = MenuAction { switcher.switchTo(account.id) }
            sub.addItem(item)
        }
        if !switcher.accounts.isEmpty { sub.addItem(.separator()) }
        let manage = NSMenuItem(title: "계정 관리…", action: #selector(runMenuAction(_:)), keyEquivalent: "")
        manage.target = self
        manage.representedObject = MenuAction { [weak self] in self?.openSettings(tab: .accounts) }
        sub.addItem(manage)
        parent.submenu = sub
        menu.addItem(parent)
    }

    /// 포트 하위 메뉴를 펼칠 때 채우는 대리자. NSMenu는 대리자를 약하게 잡아 여기서 붙들어 둔다.
    private var portsMenuFiller: PortsMenuFiller?

    /// 호스트 묶음을 바로 켜고 끄는 하위 메뉴. 고르면 그 자리에서 관리자 암호를 묻고 저장한다.
    private func addHostsMenu(to menu: NSMenu) {
        MainActor.assumeIsolated {
            let store = HostsStore.shared
            store.reloadIfChanged()
            let parent = NSMenuItem(title: "호스트", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            // 저장 중·고치는 중에 막은 것이 그대로 보이게 (켜 두면 NSMenu가 isEnabled를 덮어쓴다)
            sub.autoenablesItems = false
            let sections = store.saved.sections
            for section in sections {
                let on = section.items.filter(\.enabled).count
                let title = section.title ?? "묶음 없음"
                let item = NSMenuItem(title: "\(title)  \(on)/\(section.items.count)",
                                      action: #selector(runMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.state = on == section.items.count ? .on : on == 0 ? .off : .mixed
                item.isEnabled = store.canEdit && !store.saving && !store.dirty
                let turnOn = on < section.items.count
                item.representedObject = MenuAction {
                    MainActor.assumeIsolated {
                        store.quickToggle(section, turnOn) { failure in
                            // 직접 켜고 끈 결과는 메뉴 체크로 보이니 실패만 알린다
                            guard let failure else { return }
                            Notifier.shared.send(title: "호스트", body: failure, opens: .hosts)
                        }
                    }
                }
                sub.addItem(item)
            }
            if store.dirty {
                sub.addItem(withTitle: "호스트 화면에 저장하지 않은 변경이 있습니다", action: nil, keyEquivalent: "").isEnabled = false
            }
            if !sections.isEmpty { sub.addItem(.separator()) }
            let manage = NSMenuItem(title: "호스트 관리…", action: #selector(runMenuAction(_:)), keyEquivalent: "")
            manage.target = self
            manage.representedObject = MenuAction { [weak self] in self?.showMain(.hosts) }
            sub.addItem(manage)
            parent.submenu = sub
            menu.addItem(parent)
        }
    }

    /// 실행 중인 개발 서버를 바로 열거나 끄는 하위 메뉴. 메뉴바 메뉴가 늦게 뜨지 않게, 하위 메뉴를 펼칠 때 읽는다.
    private func addPortsMenu(to menu: NSMenu) {
        let parent = NSMenuItem(title: "포트", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        let filler = PortsMenuFiller { [weak self] in self?.fillPortsMenu($0) }
        sub.delegate = filler
        portsMenuFiller = filler
        // 비어 있으면 macOS가 하위 메뉴 화살표를 그리지 않아 자리만 잡아 둔다
        sub.addItem(withTitle: "읽는 중", action: nil, keyEquivalent: "").isEnabled = false
        parent.submenu = sub
        menu.addItem(parent)
    }

    private func fillPortsMenu(_ sub: NSMenu) {
        MainActor.assumeIsolated {
            let store = PortsStore.shared
            store.refreshNow()
            sub.removeAllItems()
            func item(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) -> NSMenuItem {
                let item = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.isEnabled = enabled
                item.representedObject = MenuAction(action)
                return item
            }
            let servers = store.devServers
            if servers.isEmpty {
                sub.addItem(withTitle: "실행 중인 개발 서버가 없습니다", action: nil, keyEquivalent: "").isEnabled = false
            }
            let report: (Bool, String) -> Void = { stopped, message in
                // 메뉴에서 끈 결과는 목록에서 사라지는 것으로 보이니 실패만 알린다
                if !stopped { Notifier.shared.send(title: "포트", body: message, opens: .ports) }
            }
            for server in servers.prefix(12) {
                let port = String(server.primaryPort)
                let row = NSMenuItem(title: "\(port)  \(server.title)", action: nil, keyEquivalent: "")
                let actions = NSMenu()
                actions.autoenablesItems = false
                if server.isWeb {
                    actions.addItem(item("브라우저로 열기") { NSWorkspace.shared.open(URL(string: "http://localhost:\(port)")!) })
                    actions.addItem(item("주소 복사") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("http://localhost:\(port)", forType: .string)
                    })
                    actions.addItem(.separator())
                }
                if server.brewService != nil {
                    // 종료해도 Homebrew가 다시 켜므로 서비스를 멈추는 것만 둔다
                    actions.addItem(item("Homebrew 서비스 멈추기", enabled: server.mine) {
                        MainActor.assumeIsolated {
                            store.stopBrewService(server) { ok, message in
                                if !ok { Notifier.shared.send(title: "포트", body: message, opens: .ports) }
                            }
                        }
                    })
                } else {
                    actions.addItem(item("종료", enabled: server.canTerminate) {
                        MainActor.assumeIsolated { store.terminate(server, force: false, done: report) }
                    })
                    actions.addItem(item("강제 종료…", enabled: server.canTerminate) {
                        MainActor.assumeIsolated {
                            let alert = NSAlert()
                            alert.messageText = "\(port)번 포트를 쓰는 프로세스를 강제 종료할까요?"
                            alert.informativeText = "정리할 틈 없이 바로 끊어서, 저장하지 않은 내용이 있으면 사라집니다."
                            alert.addButton(withTitle: "강제 종료")
                            alert.addButton(withTitle: "취소")
                            alert.buttons.first?.hasDestructiveAction = true
                            NSApp.activate(ignoringOtherApps: true)
                            guard alert.runModal() == .alertFirstButtonReturn else { return }
                            store.terminate(server, force: true, done: report)
                        }
                    })
                }
                row.submenu = actions
                sub.addItem(row)
            }
            sub.addItem(.separator())
            sub.addItem(item("포트 관리…") { [weak self] in self?.showMain(.ports) })
        }
    }

    /// 계정 옆에 붙일 마지막 사용률 (리셋이 지났으면 0%).
    private static func usageNote(_ usage: ClaudeLogin.LastUsage?) -> String {
        PopoverView.usageSuffix(usage)
    }

    private func startAccountSwitcher() {
        let switcher = AccountSwitcher.shared
        switcher.captureCurrent()
        // 토큰을 남기려면 Claude Code 키체인을 읽어야 한다. 3분 폴링마다 읽지 않고 계정이 바뀌었거나 10분이 지났을 때만 읽는다
        var lastCapture = Date()
        engine.$official.compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { usage in
                // /login으로 다른 계정에 들어왔으면 누구 값인지 모르니 적지 않고 계정부터 맞춘다
                let sameAccount = ClaudeLogin.currentAccount()?.uuid == switcher.activeID
                if sameAccount { switcher.record(usage) }
                if !sameAccount || Date().timeIntervalSince(lastCapture) >= 600 {
                    lastCapture = Date()
                    switcher.captureCurrent()
                }
                switcher.refreshOthers()
            }
            .store(in: &cancellables)
        // 공식 값을 못 받는 동안에도 쓰지 않는 계정 토큰이 만료되지 않게 따로 돈다
        Timer.scheduledTimer(withTimeInterval: AccountSwitcher.othersRefreshInterval, repeats: true) { _ in
            switcher.refreshOthers()
        }
        engine.limitReached
            .sink { hit in switcher.limitReached(hit) }
            .store(in: &cancellables)
        switcher.willActivate = { [engine] in engine.accountChanged() }
        switcher.flushLogin = { [engine] in engine.flushUnsavedLogin() }
        engine.setDroppedLoginHandler { part, owner in switcher.keepDroppedLogin(part, for: owner) }
        // /login으로 바뀐 계정을 엔진이 먼저 알아채면 계정 목록도 바로 맞춘다
        engine.accountSwitched
            .sink { switcher.captureCurrent() }
            .store(in: &cancellables)
        switcher.onSwitched = { account, automatic in
            Notifier.shared.send(title: automatic ? "Claude 계정을 자동으로 바꿨습니다" : "Claude 계정을 바꿨습니다",
                                 body: "\(account.email)로 바꿨습니다. 새로 여는 Claude Code 세션부터 이 계정을 씁니다.")
        }
    }

    @objc private func runMenuAction(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuAction)?.run()
    }

    private final class MenuAction {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    @objc private func togglePopover() {
        if let popover, popover.isShown {
            closePopover()
            return
        }
        // 앱 창이 무대가 있는 화면(게임·러너)을 띄우고 있으면 팝오버를 또 열지 않고 그 창을 앞으로 가져온다.
        // 무대가 둘이면 메뉴바 러너 동작과 게임 입력이 두 무대에 갈린다
        if let mainWindow, mainWindow.isVisible, navigator.page.hasStage {
            mainWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        HangWatch.window("사용량 창", open: true)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = true
        popover.appearance = NSAppearance(named: .darkAqua)   // RunCat 스타일 다크 팝오버
        let content = NSHostingController(
            rootView: PopoverView(engine: engine, settings: engine.settings,
                                  openSettings: { [weak self] in self?.openSettings() },
                                  importRunner: { [weak self] in self?.importRunner() },
                                  openWorkLog: { [weak self] in self?.openWorkLog() },
                                  openDesign: { [weak self] in self?.showMain(.design) },
                                  openAsWindow: { [weak self] in self?.openUsageWindow() },
                                  openRunners: { [weak self] in self?.showMain(.runners) },
                                  performTrick: { [weak self] trick in self?.animator.perform(trick) }))
        // 내용 크기가 바뀌면 창 제약 대신 팝오버에 알려서, 팝오버가 메뉴바 쪽 자리를 지킨 채 크기를 바꾸게 한다
        content.sizingOptions = [.preferredContentSize]
        popover.contentViewController = content
        // 크기를 모르는 채로 띄우면 자리를 먼저 잡고 위로 커져서, 위쪽에 모니터가 붙어 있으면 윗부분이 그쪽으로 넘어가 잘린다
        popover.contentSize = content.view.fittingSize
        engine.refreshNow()   // 여는 순간 JSONL 재스캔 + 공식 재조회(30초 스로틀)
        let anchor: NSView
        if let button = statusItem.button, let window = button.window, window.isVisible,
           NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            anchor = button
        } else if let hidden = hiddenItemAnchor() {
            // 단축키로 열었는데 러너가 « 안에 숨어 있으면 화면 오른쪽 위, 메뉴바 바로 아래에 띄운다
            anchor = hidden
        } else {
            return
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        Self.makeOpaque(popover)
        pinTop(of: popover, below: anchor)
        self.popover = popover
        watchOutsideClicks()
    }

    /// 앱이 앞에 나오지 않은 채 뜨는 창이라 macOS가 바깥 클릭을 놓칠 때가 있다. 다른 앱과 이 앱의 다른 창을 누른 것을 직접 받아 닫는다.
    private func watchOutsideClicks() {
        stopWatchingOutsideClicks()
        // 왼쪽 단추는 뗄 때 닫는다. 누를 때 닫으면 Finder에서 그림을 끌어다 놓을 수 없다.
        // 창을 연 클릭의 떼는 신호도 여기로 오므로, 연 뒤에 바깥에서 새로 누른 것만 센다
        var pressedOutside = false
        let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if event.type == .leftMouseDown { pressedOutside = true; return }
            if event.type == .leftMouseUp, !pressedOutside { return }
            pressedOutside = false
            guard let self, self.popover?.contentViewController?.view.window?.frame.contains(NSEvent.mouseLocation) != true else { return }
            self.closeByOutsideClick()
        }
        let inside = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, self.isOutsidePopover(event.window) { self.closeByOutsideClick() }
            return event
        }
        outsideClickMonitors = [outside, inside].compactMap { $0 }
    }

    private func closeByOutsideClick() {
        // 펫 그림을 고르는 파일 창은 팝오버에서 이어지는 일이다
        guard NSApp.modalWindow == nil else { return }
        closedByOutsideClick = ProcessInfo.processInfo.systemUptime
        closePopover()
    }

    private func stopWatchingOutsideClicks() {
        outsideClickMonitors.forEach(NSEvent.removeMonitor)
        outsideClickMonitors = []
    }

    /// 팝오버와 거기서 뜬 창(메뉴, 풍선 도움말), 메뉴바 펫이 아닌 창인지.
    private func isOutsidePopover(_ window: NSWindow?) -> Bool {
        guard let window, let own = popover?.contentViewController?.view.window, window !== statusItem.button?.window else { return false }
        return !sequence(first: window, next: \.parent).contains { $0 === own } && window.level < .popUpMenu
    }

    /// 어떤 macOS에서는 띄운 뒤 내용이 커지면 팝오버가 아래 끝을 두고 위로 자라 메뉴바 위로 잘린다.
    /// 커지거나 움직일 때마다 윗변이 메뉴바 항목 아래를 넘지 않게 되돌린다.
    private func pinTop(of popover: NSPopover, below anchor: NSView) {
        guard let window = popover.contentViewController?.view.window, let anchorWindow = anchor.window else { return }
        let anchorRect = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let top = anchorRect.minY
        // 메뉴바 바로 위에 다른 모니터가 붙어 있으면 anchorWindow.screen이 그 모니터를 돌려줄 때가 있어,
        // 단추가 실제로 놓인 좌표로 화면을 찾는다
        let anchorPoint = NSPoint(x: anchorRect.midX, y: anchorRect.midY)
        let anchorScreen = { NSScreen.screens.first { $0.frame.contains(anchorPoint) } ?? anchorWindow.screen }
        var reported = false
        var reportedStray = false
        let fix = { [weak window] in
            guard let window else { return }
            // 화면을 위아래로 쌓아 두면 팝오버가 단추 화면을 떠나 아래 화면에 뜰 때가 있다. 그때도 단추 아래로 데려온다
            if let screen = anchorScreen(), !screen.frame.intersects(window.frame) {
                // 띄우는 동안 팝오버가 같은 자리로 여러 번 돌아가, 한 번 열 때 한 줄만 남긴다
                if !reportedStray {
                    reportedStray = true
                    Diagnostics.record("사용량 창", "단추가 없는 화면에 떠 되돌림 · 창 \(Int(window.frame.minX)),\(Int(window.frame.minY))")
                }
                let x = min(max(window.frame.minX, screen.visibleFrame.minX), screen.visibleFrame.maxX - window.frame.width)
                window.setFrameOrigin(NSPoint(x: x, y: top - window.frame.height))
                return
            }
            guard window.frame.maxY > top + 0.5 else { return }
            // 다른 Mac에서 다시 잘린다고 하면 어느 화면 구성에서 얼마나 넘쳤는지 볼 수 있게 한 번만 남긴다
            if !reported {
                reported = true
                let screen = anchorScreen()
                Diagnostics.record("사용량 창", "메뉴바 위로 \(Int(window.frame.maxY - top))pt 넘쳐 되돌림 · 창 높이 \(Int(window.frame.height))pt"
                                   + " · 화면 \(screen?.localizedName ?? "?") 쓸 수 있는 높이 \(Int(screen?.visibleFrame.height ?? 0))pt"
                                   + " · 화면 \(NSScreen.screens.count)개")
            }
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: top - window.frame.height))
        }
        // 팝오버는 알림을 보낸 뒤에도 자리를 다시 잡을 때가 있어, 한 바퀴 뒤에 한 번 더 본다
        // 메뉴바 아래로 붙여도 화면 아래로 모자라면 아래쪽이 잘린다. 그때도 한 번 남긴다
        var reportedShort = false
        let checkFit = { [weak window] in
            guard let window, !reportedShort, let screen = anchorScreen(),
                  window.frame.minY < screen.visibleFrame.minY - 0.5 else { return }
            reportedShort = true
            // 아래가 잘린 채 보이는 것이라 만든 사람에게 알린다. 화면 구성을 모두 적어야 같은 배치로 다시 만들 수 있다
            let rect = { (r: NSRect) in "(\(Int(r.minX)),\(Int(r.minY))) \(Int(r.width))x\(Int(r.height))" }
            let screens = NSScreen.screens.map { "\($0.localizedName): 전체 \(rect($0.frame)) · 쓸 수 있는 곳 \(rect($0.visibleFrame))"
                + ($0 == screen ? " · 메뉴바 단추가 있는 화면" : "") }
            // 잘린 양은 매번 달라 제목에 넣으면 같은 문제가 하루에도 여러 통이 된다. 세부에 둔다
            ProblemReporter.screen("사용량 창", "화면 아래가 잘림",
                                   detail: (["잘린 높이: \(Int(screen.visibleFrame.minY - window.frame.minY))pt", "창: \(rect(window.frame))", "메뉴바 단추 아래 끝 y: \(Int(top))",
                                             "창이 놓인 화면: \(window.screen?.localizedName ?? "-")"] + screens).joined(separator: "\n"))
        }
        let pin = { fix(); checkFit(); DispatchQueue.main.async(execute: fix) }
        pin()
        popoverFrameObservers.forEach(NotificationCenter.default.removeObserver)
        popoverFrameObservers = [NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                                 NSWindow.didChangeScreenNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { _ in pin() }
        }
    }

    /// 팝오버는 뒤 창이 비치는 반투명이라 흰 창 위에서 열면 바탕이 밝아져 흰 글자·차트가 묻힌다.
    /// 내용은 SwiftUI에서 불투명하게 칠하고, 화살표를 그리는 효과 뷰도 뒤를 비추지 않게 바꾼다.
    private static func makeOpaque(_ popover: NSPopover) {
        guard let frameView = popover.contentViewController?.view.window?.contentView?.superview else { return }
        func visit(_ view: NSView) {
            if let effect = view as? NSVisualEffectView {
                effect.blendingMode = .withinWindow
                effect.material = .windowBackground
                effect.state = .active
            }
            view.subviews.forEach(visit)
        }
        visit(frameView)
    }

    private func hiddenItemAnchor() -> NSView? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return nil }
        let window = anchorWindow ?? {
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .statusBar
            window.ignoresMouseEvents = true
            return window
        }()
        window.setFrame(NSRect(x: screen.visibleFrame.maxX - 220, y: screen.visibleFrame.maxY - 1, width: 1, height: 1),
                        display: false)
        window.orderFrontRegardless()
        anchorWindow = window
        return window.contentView
    }

    /// 닫힌 팝오버의 화면을 놓아 준다. 무대 애니메이션이 보이지 않는 채로 돌지 않게.
    private func closePopover() {
        closingPopover = true
        popover?.performClose(nil)
        closingPopover = false
    }

    /// 팝오버 안의 단추(동료 고르기 등)를 누르는 순간 바깥을 누른 것으로 잘못 보고 닫히지 않게 한다.
    /// 그 클릭으로 다른 창(Petdex 찾기)이 앞으로 나왔으면 평소처럼 닫는다. 파일 창은 고른 그림을 이 팝오버가 받으므로 열어 둔다.
    /// 다른 앱을 누른 것은 currentEvent에 오지 않아 지난 클릭이 남아 있으니, 방금 일어난 클릭만 본다.
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        guard !closingPopover else { return true }
        guard NSApp.modalWindow == nil else { return false }
        // 끌어다 놓는 중일 수 있어 단추를 뗄 때 closeByOutsideClick이 닫는다
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return false }
        guard let window = popover.contentViewController?.view.window,
              let event = NSApp.currentEvent, event.window === window,
              ProcessInfo.processInfo.systemUptime - event.timestamp < 0.3,
              [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].contains(event.type) else { return true }
        return NSApp.keyWindow != nil && NSApp.keyWindow !== window
    }

    func popoverDidClose(_ notification: Notification) {
        // 닫히는 애니메이션 중에 다시 열었으면 새 팝오버는 건드리지 않는다
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        closed.contentViewController = nil
        popover = nil
        stopWatchingOutsideClicks()
        HangWatch.window("사용량 창", open: false)
        popoverFrameObservers.forEach(NotificationCenter.default.removeObserver)
        popoverFrameObservers = []
        anchorWindow?.orderOut(nil)
        // 꾸미기에서 써 보던 트랙이 닫힌 뒤에도 남지 않게
        GameDecor.shared.tryingOn = nil
        AppUpdater.shared.appClosedWindow()
    }

    private func openSettings(tab: SettingsView.Tab? = nil) {
        if let tab { settingsTab.selection = tab }
        engine.settings.reloadLaunchAtLogin()
        showMain(.settings)
    }

    /// 팝오버에서 누른 그림 불러오기. 팝오버를 닫은 뒤 파일 창을 띄우고, 결과는 알림 창으로 알린다.
    private func importRunner() {
        closePopover()
        DispatchQueue.main.async { [engine] in
            NSApp.activate(ignoringOtherApps: true)
            RunnerImport.choose(settings: engine.settings) { message, isError in
                guard isError else { return }
                let alert = NSAlert()
                alert.messageText = "펫을 만들지 못했습니다"
                alert.informativeText = message
                alert.runModal()
            }
        }
    }

    private func openUsageWindow() { showMain(.usage) }
    private func openDailyDetail() { showMain(.usage) }
    private func openWorkLog() { showMain(.workLog) }

    /// 앱 창을 열고 그 화면으로 간다. 이미 떠 있으면 지금 화면을 뒤로 가기 기록에 남기고 옮긴다.
    private func showMain(_ page: MainPage) {
        closePopover()
        HangWatch.window("앱 창", open: true)
        MainActor.assumeIsolated { DesignSync.shared.windowOpened() }
        // 일감 창이 떠 있으면 다른 화면으로 옮겨도 가려 보이지 않는다
        if page != .redmine { RedmineStore.shared.selected = nil }
        let created = mainWindow == nil
        // 최소화한 창은 보이지 않아도 쓰던 중이라 기록을 지우지 않는다
        if let window = mainWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            navigator.go(page)
        } else {
            navigator.start(at: page)
            // 자정을 넘겨 다시 열어도 업무 일지가 어제에 머물지 않게
            workLogPage.resetToToday()
        }
        // 화면을 정한 뒤에 창을 만든다. 먼저 만들면 지난번에 보던 화면까지 그린다
        navigator.opening = created && page == .design
        let window = mainWindow ?? makeMainWindow()
        if navigator.opening { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [navigator] in navigator.opening = false } }
        if reopening {
            window.orderFront(nil)
            return
        }
        window.makeKeyAndOrderFront(nil)
        // 처음 열 때 글 칸(순위표 닉네임)에 커서가 가서 글자가 통째로 선택되지 않게 한다. SwiftUI가 초점을 잡은 뒤에 푼다
        if created { DispatchQueue.main.async { window.makeFirstResponder(nil) } }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 처음엔 기본 크기로 열고, 사용자가 바꾼 크기와 자리는 macOS가 기억한다.
    /// 닫으면 창을 놓아 준다. 화면들이 사라져야 무대 애니메이션과 순위 갱신이 멈춘다 (이동 기록은 남는다).
    private func makeMainWindow() -> NSWindow {
        let controller = NSHostingController(rootView: MainWindowView(
            engine: engine, settings: engine.settings, navigator: navigator, workLogPage: workLogPage,
            settingsTab: settingsTab,
            importRunner: { [weak self] in self?.importRunner() },
            performTrick: { [weak self] trick in self?.animator.perform(trick) }))
        // 내용 크기로 창을 묶지 않고 최소 크기만 지키게 해야 창을 늘이고 줄일 수 있다
        controller.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        // minSize는 제목·도구 막대까지 친 바깥 크기라, 내용 기준으로 막아야 최소창에서 화면 위아래가 잘리지 않는다
        window.contentMinSize = AppWindow.minSize
        window.setContentSize(AppWindow.size)
        window.center()
        window.setFrameAutosaveName("RunTime.main")
        mainToolbar = MainToolbar(navigator: navigator, window: window)
        // 도구 막대가 붙은 뒤 내용이 줄어든 만큼과, 예전 버전이 기억해 둔 더 작은 크기를 최소 크기까지 늘린다
        let content = window.contentLayoutRect.size
        if content.width < AppWindow.minSize.width || content.height < AppWindow.minSize.height {
            window.setContentSize(NSSize(width: max(content.width, AppWindow.minSize.width),
                                         height: max(content.height, AppWindow.minSize.height)))
        }
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .first()
            .sink { [weak self] _ in
                self?.mainWindow = nil
                HangWatch.window("앱 창", open: false)
                self?.mainToolbar = nil
                MainActor.assumeIsolated { DesignSync.shared.windowClosed() }
            }
            .store(in: &cancellables)
        mainWindow = window
        return window
    }

    private func openWelcome() {
        welcomeWindow = showWindow(welcomeWindow, title: "RunTime", style: [.titled, .closable]) {
            WelcomeView(settings: engine.settings,
                        openSettings: { [weak self] in self?.openSettings() },
                        close: { [weak self] in self?.welcomeWindow?.performClose(nil) })
        }
        // 한 번만 보는 창이라 닫으면 놓아 준다 (러너 애니메이션이 남아 돌지 않게)
        if let welcomeWindow {
            NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: welcomeWindow)
                .first()
                .sink { [weak self] _ in self?.welcomeWindow = nil }
                .store(in: &cancellables)
        }
    }

    /// 창은 한 번만 만들고 다시 열 때는 앞으로 가져온다.
    private func showWindow<Content: View>(_ existing: NSWindow?, title: String, style: NSWindow.StyleMask,
                                           content: () -> Content) -> NSWindow {
        closePopover()
        let window = existing ?? {
            let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
            window.title = title
            window.styleMask = style
            window.isReleasedWhenClosed = false
            window.center()
            return window
        }()
        if reopening {
            window.orderFront(nil)
            return window
        }
        window.makeKeyAndOrderFront(nil)
        // 처음 열 때 글 칸(순위표 닉네임)에 커서가 가서 글자가 통째로 선택되지 않게 한다. SwiftUI가 초점을 잡은 뒤에 푼다
        if existing == nil { DispatchQueue.main.async { window.makeFirstResponder(nil) } }
        NSApp.activate(ignoringOtherApps: true)
        return window
    }

    private struct StatusLabel: Equatable {
        let text: String
        let level: UsageAlertLevel
    }

    /// 고양이 옆 사용률. 공식 값이 없으면 "--%". 색은 표시 중인 %의 단계로 정한다.
    private static func statusLabel(_ label: MenuBarLabel, session: GaugeReading?, weekly: GaugeReading?,
                                    resetsAt: Date? = nil, now: Date = Date()) -> StatusLabel? {
        let gauge: GaugeReading?
        switch label {
        case .off: return nil
        case .reset:
            let text = GaugeMath.countdown(until: resetsAt, now: now)
            return StatusLabel(text: text, level: text == "--:--" ? .normal : session.map { UsageAlertLevel.level(percent: $0.percent) } ?? .normal)
        case .session: gauge = session
        case .weekly: gauge = weekly
        case .higher: gauge = [session, weekly].compactMap { $0 }.max { $0.percent < $1.percent }
        }
        guard let gauge else { return StatusLabel(text: "--%", level: .normal) }
        return StatusLabel(text: "\(gauge.displayPercent)%", level: UsageAlertLevel.level(percent: gauge.percent))
    }

    /// 이보다 오래 걸린 작업만 알림을 보낸다.
    private static let claudeDoneMinimum: TimeInterval = 60

    private static let statusLabelFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    /// 러너와 숫자 사이 간격. 러너 칸 오른쪽 끝이 이미 코끝이라 1pt만 둔다.
    private static let labelGap: CGFloat = 1

    private func applyStatusLabel(_ label: StatusLabel?) {
        let compactChanged = (currentLabel == nil) != (label == nil)
        currentLabel = label
        // 숫자를 켜고 끄면 몸 오른쪽 효과를 넣고 빼야 해서 프레임을 다시 굽는다
        if compactChanged { animator.reloadFrames() }
        if let label {
            percentLabel.stringValue = label.text
            percentLabel.font = Self.statusLabelFont
            // 평소엔 메뉴바 글자색(라이트·다크 자동), 80% 주황, 95% 빨강
            percentLabel.textColor = switch label.level {
            case .normal: .labelColor
            case .tired: .systemOrange
            case .critical: .systemRed
            }
        }
        percentLabel.isHidden = label == nil
        // 화면 읽기 프로그램은 글자 뷰 대신 메뉴바 항목의 값으로 사용률을 읽는다
        statusItem.button?.setAccessibilityValue(label?.text)
        resizeStatusItem()
    }

    private var textWidth: CGFloat {
        guard let currentLabel else { return 0 }
        return ceil((currentLabel.text as NSString).size(withAttributes: [.font: Self.statusLabelFont]).width)
    }

    private var labelWidth: CGFloat { currentLabel == nil ? 0 : Self.labelGap + textWidth }

    /// NSTextField 글자 칸은 좌우에 2pt씩 안쪽 여백이 있어, 프레임을 그만큼 넓히고 왼쪽으로 당긴다.
    private static let cellInset: CGFloat = 2

    /// 러너가 차지하는 폭. 숫자를 붙이면 칸 끝이 아니라 몸 오른쪽 끝까지만 센다 (그림 러너는 둘레가 투명하다).
    private var runnerWidth: CGFloat {
        currentLabel == nil ? animator.canvas.size.width : ceil(animator.bodyRight(resting: animator.display?.isResting ?? true))
    }

    /// 항목 폭 = 러너 폭 + (켜져 있으면) 1pt + 숫자 폭. 버튼 제목을 쓰지 않아 여백이 생기지 않는다.
    /// 폭이 그대로면 길이와 이미지를 다시 넣지 않는다. 메뉴바 항목이 바뀌면 macOS가 메뉴바를 다시 배치하기 때문이다.
    private func resizeStatusItem() {
        guard let button = statusItem.button else { return }
        button.title = ""
        button.imagePosition = .imageOnly
        let size = NSSize(width: runnerWidth + labelWidth, height: Stage.size.height)
        if button.image?.size != size { button.image = NSImage(size: size) }
        let length = size.width + 4
        if abs(statusItem.length - length) > 0.25 { statusItem.length = length }
        DispatchQueue.main.async { self.layoutSprite() }   // 길이가 바뀐 뒤 버튼 배치가 끝나면
    }

    /// 버튼 크기·글자 배치를 잡는 투명한 이미지. 높이는 버튼(22pt)에 맞추고 러너 레이어만 위아래로 넘친다.
    private func placeholder(for canvas: MenuBarCanvas) -> NSImage {
        NSImage(size: NSSize(width: runnerWidth + labelWidth, height: Stage.size.height))
    }

    /// 자리 표시 이미지가 놓인 자리에 러너 레이어를 맞춘다. 레이어는 버튼 위아래로 넘쳐 메뉴바 창 높이를 채운다.
    private func layoutSprite() {
        guard let button = statusItem.button, let cell = button.cell else { return }
        // 전체 화면 전환처럼 메뉴바가 잠깐 숨거나 낮아질 때의 높이로는 칸을 다시 잡지 않는다.
        // 그 높이로 칸을 바꾸면 항목 폭이 바뀌어 메뉴바를 다시 배치하게 되고, 높이가 돌아오면 또 바뀐다.
        let barHeight = max(button.window?.frame.height ?? 0, NSStatusBar.system.thickness)
        let canvas = MenuBarCanvas(barHeight: barHeight,
                                   zoom: engine.settings.runnerSize.zoom,
                                   backing: button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        if canvas != animator.canvas {
            animator.canvas = canvas
            resizeStatusItem()
            return
        }
        button.layoutSubtreeIfNeeded()
        let imageRect = cell.imageRect(forBounds: button.bounds)
        let rect = NSRect(x: imageRect.minX, y: (button.bounds.height - canvas.size.height) / 2,
                          width: canvas.size.width, height: canvas.size.height)
        // 버튼(22pt)과 macOS가 그 위에 둔 22pt 뷰가 자식을 잘라, 메뉴바 창 높이를 다 쓰는 콘텐츠 뷰에 얹는다.
        // 레이어 뷰는 클릭을 그대로 아래 버튼에 넘긴다.
        let host = button.window?.contentView ?? button
        if spriteView.superview !== host {
            spriteView.removeFromSuperview()
            host.addSubview(spriteView)
            percentLabel.removeFromSuperview()
            host.addSubview(percentLabel)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 픽셀 경계에 맞춰야 프레임이 반 픽셀씩 번지지 않는다
        spriteView.frame = host.backingAlignedRect(button.convert(rect, to: host),
                                                   options: [.alignMinXNearest, .alignMinYNearest,
                                                             .alignWidthNearest, .alignHeightNearest])
        animator.layer.frame = spriteView.bounds
        animator.layer.contentsScale = canvas.backing
        CATransaction.commit()
        let height = percentLabel.fittingSize.height
        percentLabel.frame = host.backingAlignedRect(
            NSRect(x: spriteView.frame.minX + runnerWidth + Self.labelGap - Self.cellInset, y: spriteView.frame.midY - height / 2,
                   width: textWidth + Self.cellInset * 2, height: height),
            options: .alignAllEdgesNearest)
    }

    /// 메뉴바 아이콘에 마우스를 올리면 현재 사용률을 보여준다.
    private static func tooltip(session: GaugeReading?, weekly: GaugeReading?) -> String {
        func line(_ name: String, _ gauge: GaugeReading?) -> String {
            "\(name) \(gauge.map { "\($0.displayPercent)" } ?? "--")%"
        }
        return "RunTime · \(line("세션", session)) · \(line("주간", weekly))"
    }
}

/// 클릭은 아래 상태바 버튼으로 넘기는 글자.
final class PassthroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 클릭은 아래 상태바 버튼으로 넘기는 레이어 전용 뷰.
final class PassthroughLayerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 하위 메뉴를 펼치기 직전에 내용을 채운다.
final class PortsMenuFiller: NSObject, NSMenuDelegate {
    private let fill: (NSMenu) -> Void

    init(fill: @escaping (NSMenu) -> Void) { self.fill = fill }

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }
}
