import Testing
@testable import GameCore

@Suite struct RunFacingTests {
    /// 얼굴과 앞발은 한쪽에, 꼬리는 반대쪽에 있는 네발 동물.
    private func animal(facingLeft: Bool) -> RunFacing.Picture {
        let w = 96, h = 72
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        func fill(_ xs: Range<Int>, _ ys: Range<Int>, _ value: UInt8) {
            for y in ys {
                for x in xs {
                    let i = (y * w + (facingLeft ? w - 1 - x : x)) * 4
                    for c in 0..<3 { pixels[i + c] = value }
                    pixels[i + 3] = 255
                }
            }
        }
        fill(20..<75, 35..<55, 150)
        fill(62..<94, 12..<44, 170)
        fill(84..<89, 22..<30, 10)
        fill(4..<22, 20..<38, 120)
        for x in [24, 34, 60, 70] { fill(x..<x + 6, 55..<70, 130) }
        return .init(pixels: pixels, width: w, height: h)
    }

    @Test func mirrorOnlyFlipsTheSign() throws {
        let right = try #require(RunFacing.score([animal(facingLeft: false)]))
        let left = try #require(RunFacing.score([animal(facingLeft: true)]))
        #expect(abs(right + left) < 0.01)
        #expect(RunFacing.weights.count == RunFacing.contrast(animal(facingLeft: true))?.count)
    }

    @Test func leansTheRightWayButFlipsOnlyWhenSure() throws {
        let right = [animal(facingLeft: false)], left = [animal(facingLeft: true)]
        #expect(try #require(RunFacing.score(right)) > 1 && #require(RunFacing.score(left)) < -1)
        // 도형 몇 개로 그린 그림은 왼쪽 같아 보여도 확실하지 않아 그대로 둔다
        #expect(!RunFacing.looksLeft(run: left, left: left))
        #expect(!RunFacing.looksLeft(run: left, left: right))
    }

    @Test func bothRowsMustLookLeft() {
        #expect(RunFacing.looksLeft(run: -3, left: -2))
        #expect(!RunFacing.looksLeft(run: 0.9, left: -5))
        #expect(!RunFacing.looksLeft(run: -5.5, left: 0.1))
        #expect(!RunFacing.looksLeft(run: -1, left: -1))
    }

    @Test func emptyOrBrokenPicturesAreNotJudged() {
        #expect(!RunFacing.looksLeft(run: [], left: []))
        let blank = RunFacing.Picture(pixels: [], width: 10, height: 10)
        #expect(RunFacing.contrast(blank) == nil && RunFacing.score([blank]) == nil)
    }
}
