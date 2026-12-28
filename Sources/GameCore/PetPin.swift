import CoreGraphics
import Foundation

/// 한 자리에 머무는 펫의 자리. 모니터를 빼면 잠시 비켜났다가 다시 꽂으면 두었던 자리로 돌아간다.
public enum PetPin {
    public struct Screen: Equatable {
        public let frame: CGRect
        /// 메뉴바와 Dock을 뺀 자리.
        public let area: CGRect

        public init(frame: CGRect, area: CGRect) {
            self.frame = frame
            self.area = area
        }
    }

    public struct Place: Equatable {
        public let screen: Int
        public let spot: CGPoint
        /// 비켜났으면 돌아갈 자리.
        public let away: CGPoint?
    }

    /// 점이 든 화면, 없으면 가장 가까운 화면. 맞닿은 경계의 점은 두 화면 모두 거리가 0이라 든 화면을 먼저 찾는다.
    public static func screen(for point: CGPoint, in frames: [CGRect]) -> Int? {
        if let inside = frames.firstIndex(where: { $0.contains(point) }) { return inside }
        func distance(_ rect: CGRect) -> CGFloat {
            hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
        }
        return frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }

    /// 몸이 화면 밖으로 잘리지 않게 발 자리를 `area` 안으로 넣는다.
    public static func clamp(_ spot: CGPoint, to area: CGRect, margin: CGFloat, height: CGFloat) -> CGPoint {
        let top = max(area.minY, area.maxY - max(20, height))
        return CGPoint(x: min(max(spot.x, area.minX + margin), max(area.minX + margin, area.maxX - margin)),
                       y: min(max(spot.y, area.minY), top))
    }

    /// 화면 구성이 바뀐 뒤의 자리. `away`가 든 화면이 돌아왔으면 그리로, 아니면 지금 자리에서 `home` 화면 안으로 들어간다.
    public static func place(spot: CGPoint, away: CGPoint?, screens: [Screen], home: Int, margin: CGFloat, height: CGFloat) -> Place {
        let wanted = away ?? spot
        if let index = screens.firstIndex(where: { $0.frame.contains(wanted) }) {
            let inside = clamp(wanted, to: screens[index].area, margin: margin, height: height)
            return Place(screen: index, spot: inside, away: inside == wanted ? nil : wanted)
        }
        return Place(screen: home, spot: clamp(spot, to: screens[home].area, margin: margin, height: height), away: wanted)
    }
}
