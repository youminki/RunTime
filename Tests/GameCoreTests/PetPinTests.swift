import CoreGraphics
import Testing
@testable import GameCore

@Suite struct PetPinTests {
    private func screen(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> PetPin.Screen {
        let frame = CGRect(x: x, y: y, width: width, height: height)
        return .init(frame: frame, area: frame)
    }

    private func place(_ spot: CGPoint, away: CGPoint? = nil, _ screens: [PetPin.Screen], home: Int = 0) -> PetPin.Place {
        PetPin.place(spot: spot, away: away, screens: screens, home: home, margin: 30, height: 80)
    }

    @Test func returnsWhenTheMonitorComesBack() {
        let main = screen(0, 0, 1920, 1080), side = screen(1920, 0, 1920, 1080)
        let pin = CGPoint(x: 2500, y: 400)
        let left = place(pin, [main])
        #expect(left == .init(screen: 0, spot: CGPoint(x: 1890, y: 400), away: pin))
        #expect(place(left.spot, away: left.away, [main, side]) == .init(screen: 1, spot: pin, away: nil))
    }

    @Test func staysPutWhileTheMonitorIsStillGone() {
        // 새로 켜져 바닥에 내려앉은 펫은 빠진 모니터 쪽으로 끌려가지 않는다
        let spot = CGPoint(x: 1700, y: 0), saved = CGPoint(x: 2500, y: 400)
        #expect(place(spot, away: saved, [screen(0, 0, 1920, 1080)]) == .init(screen: 0, spot: spot, away: saved))
    }

    @Test func sharedEdgeBelongsToTheScreenAbove() {
        let laptop = screen(0, 0, 1512, 982), above = screen(-200, 982, 1920, 1080)
        let floor = CGPoint(x: 700, y: 982)
        #expect(PetPin.screen(for: floor, in: [laptop.frame, above.frame]) == 1)
        let left = place(floor, [laptop])
        #expect(left.spot == CGPoint(x: 700, y: 902))
        #expect(place(left.spot, away: left.away, [laptop, above]) == .init(screen: 1, spot: floor, away: nil))
    }

    @Test func comesBackAfterTheResolutionIsRestored() {
        let pin = CGPoint(x: 1800, y: 900)
        let small = place(pin, [screen(0, 0, 1280, 720)])
        #expect(small.spot == CGPoint(x: 1250, y: 640) && small.away == pin)
        #expect(place(small.spot, away: small.away, [screen(0, 0, 1920, 1080)]).spot == pin)
    }
}
