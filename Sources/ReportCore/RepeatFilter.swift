import Foundation

/// 몇 분마다 되풀이되는 같은 기록을 줄인다. VPN이 끊긴 하루 동안 같은 실패가 쌓여 다른 문제의 기록을 밀어내지 않게 한다.
public struct RepeatFilter {
    private struct Seen { var last: Date, written: Date, skipped: Int }
    private var seen: [String: Seen] = [:]
    /// 이만큼 잠잠했으면 그사이 나았다고 보고 새로 적는다.
    static let quiet: TimeInterval = 3600
    /// 계속 되풀이돼도 이만큼마다 한 번은 적는다.
    static let every: TimeInterval = 6 * 3600

    public init() {}

    /// 적을 글. 건너뛸 것이면 nil이고, 앞서 건너뛴 것이 있으면 횟수를 덧붙인다.
    public mutating func pass(_ message: String, in area: String = "", at now: Date) -> String? {
        let key = area + "\u{1F}" + message
        if var old = seen[key], now.timeIntervalSince(old.last) < Self.quiet, now.timeIntervalSince(old.written) < Self.every {
            old.last = now
            old.skipped += 1
            seen[key] = old
            return nil
        }
        let skipped = seen[key]?.skipped ?? 0
        seen = seen.filter { now.timeIntervalSince($0.value.last) < 24 * 3600 }
        seen[key] = Seen(last: now, written: now, skipped: 0)
        return skipped > 0 ? "\(message) (앞서 \(skipped)번 되풀이)" : message
    }
}
