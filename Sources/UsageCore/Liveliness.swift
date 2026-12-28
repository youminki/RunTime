import Foundation

/// 캐릭터가 얼마나 활발하게 움직이는지. 단계가 바뀌는 잦기와 혼자 하는 동작을 함께 정한다.
public enum Liveliness: String, CaseIterable, Sendable {
    case calm, normal, lively

    public var displayName: String {
        switch self {
        case .calm: return "차분하게"
        case .normal: return "보통"
        case .lively: return "활발하게"
        }
    }

    /// 가장 빠른 단계. 차분하면 걷기만 한다.
    var topState: CatState { self == .calm ? .walking : .rainbow }
    /// 쉬다가 움직이기 시작할 때의 가장 빠른 단계. 여기서부터 한 단계씩 올린다.
    var firstState: CatState { self == .lively ? .rainbow : .running }
    /// 더 빠른 단계의 속도가 이만큼 이어져야 올린다.
    var climbHold: TimeInterval { self == .lively ? 0 : 3 }
    /// 더 느린 단계의 속도가 이만큼 이어져야 내린다.
    var descendHold: TimeInterval { self == .lively ? 0 : 5 }
    /// 멈춘 채 이만큼 지나야 선다. 짧게 쉬었다 이어 치는 동안 섰다 걷기를 되풀이하지 않게 한다.
    var stopHold: TimeInterval { self == .calm ? 3 : 0 }
    /// 마우스를 이만큼 이어 써야 둘러본다. nil이면 둘러보지 않고 서 있는다.
    var lookHold: TimeInterval? {
        switch self {
        case .calm: return nil
        case .normal: return 4
        case .lively: return 0
        }
    }
    /// 서 있거나 자는 동안의 숨 빠르기.
    var restTempo: Double { self == .calm ? 0.7 : 1 }

    /// 혼자 하는 장난 사이의 간격(초).
    public var trickInterval: ClosedRange<TimeInterval> {
        switch self {
        case .calm: return 300...600
        case .normal: return 90...240
        case .lively: return 25...70
        }
    }
    /// 전력 질주에 들어설 때 공중제비를 도는지.
    public var celebratesTopSpeed: Bool { self == .lively }
    /// 짧은 Claude 작업이 끝날 때도 손을 흔드는지.
    public var greetsShortTurns: Bool { self != .calm }
    /// 꺼낸 펫이 돌아서거나 쉴지 정하는 간격(초).
    public var whimInterval: ClosedRange<TimeInterval> { self == .calm ? 20...45 : 6...16 }
    /// 사용량 반응 사이 쉬는 시간.
    public var reactionCooldown: TimeInterval {
        switch self {
        case .calm: return 300
        case .normal: return 90
        case .lively: return 15
        }
    }
}

/// 속도로 정한 단계를 `Liveliness`에 맞게 다듬는다. 속도가 잠깐 튀어도 보이는 단계가 따라 흔들리지 않게 한다.
public struct PaceSteadier: Sendable {
    private var shown: CatState?
    /// 보이는 단계와 다른 쪽으로 가려는 움직임과, 그대로 이어지면 바꿀 때.
    private var pending: (move: Move, until: Date)?

    private enum Move { case climb, descend, stop, look }

    public init() {}

    /// 붙잡은 단계를 놓을지 다시 볼 때. 기록을 드물게 확인해도 이때 한 번 더 부르면 제때 바뀐다.
    public var nextCheck: Date? { pending?.until }

    /// `cruise`는 붙잡은 단계에 쓸 빠르기. 속도에서 나온 빠르기는 다른 단계의 것이라 맞지 않는다.
    public mutating func steady(_ target: CatState, tempo: Double, cruise: Double = 1, style: Liveliness,
                                now: Date) -> (state: CatState, tempo: Double) {
        let goal = Self.limited(target, style: style)
        let next = step(to: goal, style: style, now: now)
        // 아직 더 올려야 하면 바로 재기 시작한다. 다음 확인까지 미루면 확인이 뜸할수록 늦게 올라간다
        if pending == nil, next.isMoving, goal.isMoving, Self.rank(goal) > Self.rank(next) {
            pending = (.climb, now.addingTimeInterval(style.climbHold))
        }
        shown = next
        if next.isMoving { return (next, next == target ? tempo : cruise) }
        return (next, next == .waiting ? 1 : style.restTempo)
    }

    private static func limited(_ state: CatState, style: Liveliness) -> CatState {
        if state == .looking, style.lookHold == nil { return .standing }
        return state.isMoving && rank(state) > rank(style.topState) ? style.topState : state
    }

    private mutating func step(to goal: CatState, style: Liveliness, now: Date) -> CatState {
        guard let shown, shown != goal else {
            pending = nil
            return goal
        }
        switch (shown.isMoving, goal.isMoving) {
        case (true, true) where Self.rank(goal) > Self.rank(shown):
            guard held(.climb, for: style.climbHold, now: now) else { return shown }
            // 활발하면 바로 그 단계로, 아니면 한 단계씩 올린다
            return style.climbHold == 0 ? goal : CatState.allCases[Self.rank(shown) + 1]
        case (true, true):
            return held(.descend, for: style.descendHold, now: now) ? goal : shown
        case (true, false) where goal == .standing || goal == .looking:
            guard held(.stop, for: style.stopHold, now: now) else { return shown }
            // 멈춘 뒤에 둘러볼 때도 먼저 선다
            return goal == .looking && style.lookHold != 0 ? .standing : goal
        case (false, true):
            pending = nil
            return Self.rank(goal) > Self.rank(style.firstState) ? style.firstState : goal
        case (false, false) where shown == .standing && goal == .looking:
            return held(.look, for: style.lookHold ?? 0, now: now) ? goal : shown
        default:
            // 잠과 승인 기다림은 늦추지 않는다
            pending = nil
            return goal
        }
    }

    private mutating func held(_ move: Move, for hold: TimeInterval, now: Date) -> Bool {
        // 시스템 시계가 뒤로 가면 남은 시간이 기다릴 시간보다 길어진다. 그때는 다시 잰다
        if pending?.move != move || pending.map({ $0.until.timeIntervalSince(now) > hold }) == true {
            pending = (move, now.addingTimeInterval(hold))
        }
        guard let pending, now >= pending.until else { return false }
        self.pending = nil
        return true
    }

    private static func rank(_ state: CatState) -> Int { CatState.allCases.firstIndex(of: state) ?? 0 }
}
