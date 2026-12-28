import Foundation

/// 펫 시트의 한 줄에서 되풀이할 장면을 고른다. 시트마다 줄을 다르게 써서, 서 있기 줄에 앉는 장면이 이어지거나
/// 기다리기 줄에 공격 장면이 든 것이 있다. 그대로 되풀이하면 몇 초마다 앉았다 일어나거나 불꽃이 터진다.
public enum SheetLoop {
    /// 한 장면의 몸 크기 (칸 크기에 대한 비율).
    public struct Shape: Equatable, Sendable {
        public let width: Double
        public let height: Double
        /// 칠해진 넓이.
        public let area: Double
        /// 그림 가운데의 가로 자리.
        public let center: Double

        public init(width: Double, height: Double, area: Double, center: Double = 0) {
            self.center = center
            self.width = width
            self.height = height
            self.area = area
        }
    }

    /// 자세가 바뀌는 곳에서 나눈 묶음.
    static func segments(_ shapes: [Shape]) -> [Range<Int>] {
        guard !shapes.isEmpty else { return [] }
        var result: [Range<Int>] = [], start = 0
        // 조금씩 앉는 줄은 앞 장면과만 견주면 나뉘지 않아 묶음의 첫 장면과도 견준다
        for i in 1..<max(shapes.count, 1) where isBreak(shapes[i - 1], shapes[i]) || isBreak(shapes[start], shapes[i]) {
            result.append(start..<i)
            start = i
        }
        return result + [start..<shapes.count]
    }

    private static func isBreak(_ a: Shape, _ b: Shape) -> Bool {
        func ratio(_ x: Double, _ y: Double) -> Double { max(x, y) / max(min(x, y), 0.001) }
        return ratio(a.height, b.height) > 1.12 || ratio(a.width, b.width) > 1.3 || ratio(a.area, b.area) > 1.3
            || abs(a.center - b.center) > 0.12
    }

    /// 서 있기·기다리기·살펴보기 줄에서 되풀이할 장면 순서. 이어지는 장면이 줄의 절반이 안 되거나(공격 동작)
    /// 불꽃을 그린 줄이면 nil.
    public static func calm(_ shapes: [Shape], idle: [Shape]? = nil) -> [Int]? {
        let parts = segments(shapes)
        guard let longest = parts.map(\.count).max() else { return nil }
        guard longest * 2 >= shapes.count, let part = parts.first(where: { $0.count == longest }) else { return nil }
        if let idle, isFlashy(shapes, than: idle) { return nil }
        return order(part, in: shapes)
    }

    /// 한도 경고 줄에서 되풀이할 장면 순서. 쓰러졌다 일어나기를 되풀이하지 않게 가장 낮게 가라앉은 묶음만 쓴다.
    /// 웅크린 몸은 불꽃만큼 넓어 이 줄의 넓이로는 공격 장면을 가릴 수 없다.
    public static func settled(_ shapes: [Shape]) -> [Int]? {
        func height(_ part: Range<Int>) -> Double { average(shapes[part].map(\.height)) }
        let parts = segments(shapes), moving = parts.filter { $0.count > 1 }
        return (moving.isEmpty ? parts : moving).min { height($0) < height($1) }.map { order($0, in: shapes) }
    }

    /// 달리는 그림인지. 키와 넓이가 함께 크게 출렁이면서 서 있을 때보다 훨씬 넓으면 검기·돌진 장면이다.
    /// 네발 동물도 질주할 때 키와 넓이가 출렁이지만 몸을 뻗어도 옆으로 그만큼 넓어지지는 않는다.
    public static func isRun(_ shapes: [Shape], idle: [Shape]) -> Bool {
        guard let wide = shapes.map(\.width).max() else { return false }
        return sway(shapes) <= 0.22 || swing(shapes) <= 1.55 || wide <= (idle.map(\.width).max() ?? wide) * 1.3
    }

    /// 왼쪽 달리기 줄이 오른쪽 달리기의 짝인지. 그 자리에 웅크리기나 칼 뽑기를 그린 시트는 키가 훨씬 크게 출렁인다.
    public static func isPair(_ left: [Shape], of run: [Shape]) -> Bool {
        !left.isEmpty && sway(left) <= sway(run) + 0.1
    }

    /// 불꽃·검기를 그린 줄인지. 앉거나 엎드린 몸도 넓지만 불꽃은 한 줄 안에서도 넓이가 크게 출렁인다.
    public static func isFlashy(_ shapes: [Shape], than idle: [Shape]) -> Bool {
        (shapes.map(\.area).max() ?? 0) > average(idle.map(\.area)) * 1.3 && swing(shapes) > 1.5
    }

    /// 가장 큰 키에 견준 키의 차이.
    private static func sway(_ shapes: [Shape]) -> Double {
        let heights = shapes.map(\.height)
        guard let tall = heights.max(), let low = heights.min(), tall > 0 else { return 0 }
        return (tall - low) / tall
    }

    /// 가장 넓은 장면이 가장 좁은 장면의 몇 배인지.
    private static func swing(_ shapes: [Shape]) -> Double {
        let areas = shapes.map(\.area)
        return (areas.max() ?? 0) / max(areas.min() ?? 0, 0.001)
    }

    /// 줄 전체면 그린 대로 돌고, 일부만 쓰면 끝과 처음이 이어지지 않아 끝에서 되돌아온다.
    private static func order(_ part: Range<Int>, in shapes: [Shape]) -> [Int] {
        if part.count < 3 || part.count == shapes.count { return Array(part) }
        return Array(part) + part.dropFirst().dropLast().reversed()
    }

    private static func average(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
}
