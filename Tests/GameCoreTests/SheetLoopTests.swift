import Testing
@testable import GameCore

@Suite struct SheetLoopTests {
    private let stand = SheetLoop.Shape(width: 0.5, height: 0.9, area: 0.3)
    private let sit = SheetLoop.Shape(width: 0.8, height: 0.7, area: 0.32)
    private let fire = SheetLoop.Shape(width: 0.9, height: 0.9, area: 0.6)

    @Test func smoothRowPlaysAsDrawn() {
        #expect(SheetLoop.calm(Array(repeating: stand, count: 6)) == [0, 1, 2, 3, 4, 5])
    }

    @Test func idleRowThatSitsDownKeepsStanding() {
        #expect(SheetLoop.calm(Array(repeating: stand, count: 4) + Array(repeating: sit, count: 4)) == [0, 1, 2, 3, 2, 1])
    }

    @Test func attackRowsAreSkipped() {
        #expect(SheetLoop.calm([stand, stand, stand, fire], idle: [stand]) == nil)
        #expect(SheetLoop.calm([stand, sit, stand, sit, stand, sit]) == nil)
    }

    @Test func wideRestingBodyIsNotFire() {
        let lying = SheetLoop.Shape(width: 0.9, height: 0.5, area: 0.48)
        #expect(!SheetLoop.isFlashy([lying, lying, lying], than: [stand]))
        #expect(SheetLoop.calm([lying, lying, lying], idle: [stand]) == [0, 1, 2])
    }

    @Test func warningRowStaysDown() {
        #expect(SheetLoop.settled([stand, stand, sit, sit, sit, stand]) == [2, 3, 4, 3])
        #expect(SheetLoop.settled(Array(repeating: sit, count: 4)) == [0, 1, 2, 3])
        #expect(SheetLoop.settled([stand, sit, stand, sit]) == [1])
    }

    @Test func slashIsNotARunButGallopIs() {
        let crouch = SheetLoop.Shape(width: 0.9, height: 0.6, area: 0.32)
        #expect(SheetLoop.isRun(Array(repeating: stand, count: 8), idle: [stand]))
        #expect(SheetLoop.isRun([stand, crouch, stand], idle: [stand]))
        #expect(!SheetLoop.isRun([stand, crouch, fire], idle: [stand]))
        #expect(!SheetLoop.isRun([], idle: [stand]))
        #expect(SheetLoop.isPair([stand, crouch], of: [stand, crouch]))
        #expect(!SheetLoop.isPair([stand, crouch], of: [stand, stand]))
    }

    /// 앉은 고양이가 몸을 뻗었다 웅크리며 질주하는 시트. 넓이가 1.8배까지 출렁인다.
    @Test func stretchingGallopIsARun() {
        let sitting = SheetLoop.Shape(width: 0.75, height: 0.95, area: 0.4)
        let stretched = SheetLoop.Shape(width: 0.9, height: 0.55, area: 0.22), gathered = SheetLoop.Shape(width: 0.8, height: 0.92, area: 0.4)
        #expect(SheetLoop.isRun([gathered, stretched, gathered, stretched], idle: [sitting]))
    }

    @Test func shortRowsStillPlay() {
        #expect(SheetLoop.calm([stand]) == [0])
        #expect(SheetLoop.settled([sit]) == [0])
        #expect(SheetLoop.calm([]) == nil)
    }
}
