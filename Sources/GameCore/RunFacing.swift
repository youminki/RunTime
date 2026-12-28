import Foundation

/// 달리기 그림이 왼쪽을 보는지 가늠한다. 규격은 오른쪽이지만 오른쪽 줄과 왼쪽 줄을 모두 왼쪽으로 그린 시트가 있어 뒤로 달린다.
/// 두 줄이 거울상인 Petdex 시트로 배운 가중치를 쓴다. 다시 배우는 법은 docs/development.md에 있다.
public enum RunFacing {
    /// 미리 곱한 RGBA 그림 한 장. 첫 줄이 맨 위다.
    public struct Picture {
        let pixels: [UInt8]
        let width: Int
        let height: Int

        public init(pixels: [UInt8], width: Int, height: Int) {
            self.pixels = pixels
            self.width = width
            self.height = height
        }
    }

    /// 이보다 낮으면 왼쪽을 본다. 멀쩡한 펫을 뒤집는 것이 놓치는 것보다 나빠 확실할 때만 따른다.
    static let threshold: Float = -2

    /// 오른쪽 달리기 줄과 왼쪽 달리기 줄이 모두 왼쪽을 보는지. 한 줄이라도 오른쪽을 보면 방향을 알고 그린 것이다.
    public static func looksLeft(run: [Picture], left: [Picture]) -> Bool {
        guard let run = score(run), let left = score(left) else { return false }
        return looksLeft(run: run, left: left)
    }

    static func looksLeft(run: Float, left: Float) -> Bool { run < 0 && left < 0 && (run + left) / 2 < threshold }

    /// 양수면 오른쪽, 음수면 왼쪽. 거울상은 부호만 반대다.
    static func score(_ pictures: [Picture]) -> Float? {
        let scores = pictures.compactMap(contrast).map { zip($0, weights).reduce(0) { $0 + $1.0 * $1.1 } }
        return scores.isEmpty ? nil : scores.reduce(0, +) / Float(scores.count)
    }

    private static let side = 32

    /// 그림의 특징에서 거울상의 특징을 뺀 것.
    static func contrast(_ picture: Picture) -> [Float]? {
        guard let small = shrink(picture) else { return nil }
        var mirrored = small
        for y in 0..<side { for x in 0..<side { for c in 0..<4 {
            mirrored[(y * side + x) * 4 + c] = small[(y * side + side - 1 - x) * 4 + c]
        } } }
        return zip(features(small), features(mirrored)).map { $0 - $1 }
    }

    /// 그림이 있는 자리만 잘라 32×32로 줄인 RGBA.
    private static func shrink(_ picture: Picture) -> [Float]? {
        let w = picture.width, h = picture.height, pixels = picture.pixels
        guard w > 0, h > 0, pixels.count >= w * h * 4 else { return nil }
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 40 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX - minX > 8, maxY - minY > 8 else { return nil }
        // 칸마다 아홉 곳을 짚어 평균 낸다. 칸 가운데를 짚어야 거울상도 같은 값이 나온다
        let fine = side * 3
        var small = [Float](repeating: 0, count: side * side * 4)
        for y in 0..<fine {
            let sourceY = minY + (2 * y + 1) * (maxY - minY + 1) / (2 * fine)
            for x in 0..<fine {
                let source = (sourceY * w + minX + (2 * x + 1) * (maxX - minX + 1) / (2 * fine)) * 4
                let target = (y / 3 * side + x / 3) * 4
                for c in 0..<4 { small[target + c] += Float(pixels[source + c]) / (255 * 9) }
            }
        }
        return small
    }

    /// 밝기와 윤곽의 방향별 기울기(8×8칸, 8방향)와 16×16으로 줄인 색.
    private static func features(_ small: [Float]) -> [Float] {
        // 투명한 곳을 회색으로 채워 밝은 몸과 어두운 몸의 윤곽이 모두 남게 한다
        let light = (0..<side * side).map { i -> Float in
            let color = 0.299 * small[i * 4] + 0.587 * small[i * 4 + 1] + 0.114 * small[i * 4 + 2]
            return color + (1 - small[i * 4 + 3]) * 0.5
        }
        let alpha = (0..<side * side).map { small[$0 * 4 + 3] }
        var result = gradients(light) + gradients(alpha)
        for y in 0..<side / 2 {
            for x in 0..<side / 2 {
                for c in 0..<4 {
                    let top = (y * 2 * side + x * 2) * 4 + c, bottom = top + side * 4
                    let sum = small[top] + small[top + 4] + small[bottom] + small[bottom + 4]
                    result.append(sum / 8)
                }
            }
        }
        return result
    }

    private static func gradients(_ values: [Float]) -> [Float] {
        let cells = 8, bins = 8
        var sums = [Float](repeating: 0, count: cells * cells * bins)
        for y in 1..<side - 1 {
            for x in 1..<side - 1 {
                let i = y * side + x
                let dx = values[i + 1] - values[i - 1], dy = values[i + side] - values[i - side]
                let size = (dx * dx + dy * dy).squareRoot()
                guard size > 0.02 else { continue }
                let turn = (atan2(dy, dx) / (2 * .pi) + 1) * Float(bins)
                let cell = (y * cells / side) * cells + x * cells / side
                sums[cell * bins + Int(turn.rounded()) % bins] += size
            }
        }
        let length = sums.reduce(0) { $0 + $1 * $1 }.squareRoot() + 0.01
        return sums.map { ($0 / length).squareRoot() }
    }
}
