import Foundation

/// 창을 쓰는 동안 잠깐(1초 안팎) 멈춘 일 한 줄. 어디가 오래 잡고 있었는지 보게 그사이 여러 번 뜬 호출 순서를 자리별로 센다.
public enum StallReport {
    /// 0.25초마다 물어서 그만큼 덜 잰다. 1초 넘는 멈춤을 놓치지 않게 낮춰 잡는다.
    public static let threshold: Double = 0.75

    public static func line(screen: String, seconds: Double, samples: [[CrashReport.Frame]], system: String?) -> String {
        var order: [String] = [], counts: [String: Int] = [:]
        for place in samples.map(place) {
            if counts[place] == nil { order.append(place) }
            counts[place, default: 0] += 1
        }
        let places = order.enumerated()
            .sorted { (counts[$0.element]!, -$0.offset) > (counts[$1.element]!, -$1.offset) }
            .prefix(4).map { "\(counts[$0.element]!)번 \($0.element)" }
        return ["\(screen) \(String(format: "%.1f초", seconds))", "\(samples.count)번 뜸: " + places.joined(separator: " | "), system]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// 이 앱의 함수를 안쪽부터 셋까지. main은 늘 있어 뺀다. 괄호는 그때 맨 위에 있던 라이브러리다.
    static func place(_ frames: [CrashReport.Frame]) -> String {
        var names: [String] = []
        for frame in frames where frame.inApp && frame.symbol != "main" {
            let name = short(frame.symbol ?? "+0x\(String(frame.offset, radix: 16))")
            if names.last != name { names.append(name) }
            if names.count == 3 { break }
        }
        let top = frames.first.map { $0.inApp ? "" : " (\($0.image))" } ?? ""
        guard names.isEmpty else { return names.joined(separator: " ← ") + top }
        let system = frames.filter { !$0.inApp }.prefix(2).map { "\($0.image) \(short($0.symbol ?? "?"))" }
        return "앱 코드 없음: " + system.joined(separator: " ← ")
    }

    /// SwiftUI 뷰의 함수 이름은 타입이 펼쳐져 수천 자가 되기도 한다.
    /// private 함수에 붙는 `(이름 in _파일 해시)`는 이름만 남긴다.
    private static func short(_ name: String) -> String {
        let name = name.replacingOccurrences(of: #"\((\w+) in _[0-9A-F]{32}\)"#, with: "$1", options: .regularExpression)
        return name.count > 120 ? name.prefix(120) + "…" : name
    }
}
