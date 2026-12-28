import CoreGraphics
import Foundation
import ImageIO

// RunFacing의 가중치를 다시 배운다. 쓰는 법은 docs/development.md에 있다.
// 두 달리기 줄이 거울상인 시트는 방향을 알고 그린 것이라, 오른쪽 줄을 정답으로 삼는다.
@main enum TrainFacing {
    struct Sample {
        let right: [[Float]]
        let left: [[Float]]
    }

    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard let output = arguments.first, arguments.count > 1 else {
            print("usage: train-facing <RunFacingWeights.swift> <자른 폴더들이 든 폴더>...")
            exit(1)
        }
        let folders = arguments.dropFirst().flatMap { root in
            ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted().map { root + "/" + $0 }
        }
        // 같은 그림을 다른 이름으로 올린 시트가 배우는 쪽과 재는 쪽에 함께 들어가면 정확도가 부풀려진다
        var seen = Set<[Float]>()
        let all = load(folders).filter { $0.right.count >= 4 && $0.left.count >= 4 && seen.insert($0.right[0]).inserted }
        let mirrored = all.filter { likeness($0) < -0.3 }
        print("시트 \(all.count)장, 거울상 \(mirrored.count)장")

        guard mirrored.count >= 50 else {
            print("배우기에 시트가 모자랍니다. 달리기 두 줄이 거울상인 시트가 50장은 있어야 합니다.")
            exit(1)
        }

        let folds = 5
        var margins = [Float](repeating: 0, count: mirrored.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: folds) { fold in
            let weights = train(mirrored.enumerated().filter { $0.offset % folds != fold }.map(\.element))
            for i in mirrored.indices where i % folds == fold {
                let margin = (mean(mirrored[i].right, weights) - mean(mirrored[i].left, weights)) / 2
                lock.withLock { margins[i] = margin }
            }
        }
        let sure = margins.filter { abs($0) > 2 }
        print("배우지 않은 시트에서 맞힌 수 \(margins.filter { $0 > 0 }.count)/\(margins.count),",
              "확신한 것 \(sure.count)장 가운데 틀린 것 \(sure.filter { $0 < 0 }.count)장")

        let weights = train(mirrored)
        let scale = (weights.map(abs).max() ?? 1) / 127
        let bytes = Data(weights.map { UInt8(bitPattern: Int8(($0 / scale).rounded())) })
        let lines = bytes.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        try """
        import Foundation

        // scripts/train-facing.swift가 만든 파일이라 손으로 고치지 않는다.
        extension RunFacing {
            static let weights: [Float] = {
                let packed = Data(base64Encoded: packedWeights, options: .ignoreUnknownCharacters) ?? Data()
                return packed.map { Float(Int8(bitPattern: $0)) * \(scale) }
            }()

            private static let packedWeights = \"\"\"
        \(lines.split(separator: "\n").map { "        " + $0 }.joined(separator: "\n"))
                \"\"\"
        }

        """.write(toFile: output, atomically: true, encoding: .utf8)
    }

    static func load(_ folders: [String]) -> [Sample] {
        var samples = [Sample?](repeating: nil, count: folders.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: folders.count) { i in
            func row(_ name: String) -> [[Float]] {
                (0..<8).compactMap { picture("\(folders[i])/\(name)_\($0).png") }.compactMap(RunFacing.contrast)
            }
            let sample = Sample(right: row("run"), left: row("runLeft"))
            lock.withLock { samples[i] = sample }
        }
        return samples.compactMap { $0 }
    }

    static func picture(_ path: String) -> RunFacing.Picture? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return .init(pixels: pixels, width: w, height: h)
    }

    /// 두 줄이 같은 쪽을 보면 1, 거울상이면 -1에 가깝다.
    static func likeness(_ sample: Sample) -> Float {
        let a = average(sample.right), b = average(sample.left)
        return dot(a, b) / max((dot(a, a) * dot(b, b)).squareRoot(), 1e-6)
    }

    static func average(_ rows: [[Float]]) -> [Float] {
        rows.dropFirst().reduce(rows[0]) { zip($0, $1).map { $0 + $1 } }.map { $0 / Float(rows.count) }
    }

    static func mean(_ rows: [[Float]], _ weights: [Float]) -> Float {
        rows.reduce(0) { $0 + dot(weights, $1) } / Float(rows.count)
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var sum: Float = 0
        for i in 0..<min(a.count, b.count) { sum += a[i] * b[i] }
        return sum
    }

    /// 로지스틱 회귀(Adam). 특징이 거울상과 부호만 달라 왼쪽 줄은 뒤집어 같은 정답으로 넣는다.
    static func train(_ samples: [Sample]) -> [Float] {
        let rows = samples.flatMap { sample in
            sample.right.map { ($0, 1 / Float(sample.right.count)) } + sample.left.map { ($0.map { -$0 }, 1 / Float(sample.left.count)) }
        }
        let count = rows[0].0.count
        var weights = [Float](repeating: 0, count: count), momentum = weights, spread = weights
        var random = SplitMix(state: 7), order = Array(rows.indices), step: Float = 0
        for epoch in 0..<12 {
            order.shuffle(using: &random)
            for start in stride(from: 0, to: order.count, by: 64) {
                let batch = order[start..<min(start + 64, order.count)]
                var slope = [Float](repeating: 0, count: count)
                for i in batch {
                    let (row, share) = rows[i]
                    let push = share * 6 / (1 + exp(dot(weights, row)))
                    for j in 0..<count { slope[j] -= push * row[j] }
                }
                step += 1
                let rate: Float = epoch < 8 ? 0.01 : 0.003
                for j in 0..<count {
                    let g = slope[j] / Float(batch.count) + 0.01 * weights[j]
                    momentum[j] = 0.9 * momentum[j] + 0.1 * g
                    spread[j] = 0.999 * spread[j] + 0.001 * g * g
                    weights[j] -= rate * (momentum[j] / (1 - pow(0.9, step))) / ((spread[j] / (1 - pow(0.999, step))).squareRoot() + 1e-6)
                }
            }
        }
        return weights
    }

    /// 다시 돌려도 같은 가중치가 나오게 씨앗을 고정한다.
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
