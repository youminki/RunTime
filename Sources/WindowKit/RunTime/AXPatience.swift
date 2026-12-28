import Cocoa

/// 다른 앱에 손쉬운 사용으로 묻는 동안 메인 스레드가 기다릴 총시간.
/// 한 번 묻는 데 몇 초씩 기다리는 데다 창 하나를 찾으려고 여러 번 물어서, 물음마다 제한을 두는 것만으로는
/// 앞 앱이 바쁠 때 앱이 몇 초씩 멈춘다. 총시간을 넘기면 남은 물음은 답이 없는 것으로 친다.
/// 메인 스레드에서만 센다. 뒤 스레드의 물음은 막지 않는다.
enum AXPatience {
    private static var deadline: TimeInterval?

    static var isOut: Bool {
        guard Thread.isMainThread, let deadline else { return false }
        return ProcessInfo.processInfo.systemUptime >= deadline
    }

    /// `body` 안에서 묻는 시간을 모두 합쳐 `total`초쯤으로 묶는다. 겹쳐 부르면 바깥 제한을 따른다.
    /// 마감 직전에 물은 것까지 기다려 길어야 `total` + `each`초다.
    static func limited<T>(total: TimeInterval, each: Float, _ body: () -> T) -> T {
        guard Thread.isMainThread, deadline == nil else { return body() }
        deadline = ProcessInfo.processInfo.systemUptime + total
        AXUIElementSetMessagingTimeout(AXUIElement.systemWide, each)
        defer {
            deadline = nil
            AXUIElementSetMessagingTimeout(AXUIElement.systemWide, 0)
        }
        return body()
    }
}

/// 앞 창이 전체 화면인지 뒤 스레드에서 알아본다.
/// 앱을 바꾸거나 공간을 옮길 때마다 물어야 하는데, 앞 앱이 바쁘거나 스왑이 심하면 답이 몇 초씩 걸린다.
enum FrontWindowProbe {
    static let queue = DispatchQueue(label: "RunTime.window.front-probe", qos: .userInitiated)

    /// 전체 화면이면 그 창의 자리(위가 0인 좌표). 아니거나 답이 없으면 nil.
    /// 우리 앱에 물으면 AppKit이 이 스레드에서 답을 만들므로 `pid`에 우리 앱을 넘기지 않는다.
    static func fullScreenFrame(pid: pid_t) -> CGRect? {
        guard let window = focusedWindow(pid) ?? topWindow() else { return nil }
        window.setMessagingTimeout(1)
        guard window.isFullScreen == true else { return nil }
        return window.frame
    }

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        return app
    }

    private static func windows(_ pid: pid_t) -> [AXUIElement] {
        application(pid).getValue(.windows) as? [AXUIElement] ?? []
    }

    private static func focusedWindow(_ pid: pid_t) -> AccessibilityElement? {
        if let value = application(pid).getValue(.focusedWindow), CFGetTypeID(value) == AXUIElementGetTypeID() {
            return AccessibilityElement(value as! AXUIElement)
        }
        return windows(pid).first.map { AccessibilityElement($0) }
    }

    /// 앞 앱에 창이 없으면(메뉴바 앱 등) 화면에서 맨 위에 있는 다른 앱의 보통 창을 본다.
    private static func topWindow() -> AccessibilityElement? {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let info = WindowUtil.readWindowList().first(where: { $0.level == 0 && $0.alpha > 0 && $0.pid != own }) else { return nil }
        return windows(info.pid).first { $0.getWindowId() == info.id }.map { AccessibilityElement($0) }
    }
}
