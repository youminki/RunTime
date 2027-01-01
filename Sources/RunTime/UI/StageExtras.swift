import AppKit
import GameCore

/// 팝오버 무대에서 고른 꾸미기를 그린다. 발을 디딜 때마다 발먼지가 일고, 등 뒤로 꼬리가 끌리고,
/// 부딪힘을 달았으면 가끔 놓인 장애물에 부딪힌다. 고르지 않았으면 아무것도 그리지 않는다.
/// 자리는 모두 땅 좌표(scroll 기준)로 두어 배경과 같은 속도로 흘러간다.
final class StageExtras {
    private struct Prop {
        let sprite: GameSprite
        /// 땅 좌표 x (화면 x = worldX - scroll).
        let worldX: CGFloat
    }

    /// 러너가 장애물에 부딪혔다. 무대가 비틀거리는 동작을 붙인다.
    var onBump: () -> Void = {}

    private struct Puff {
        let spray: GameFX.Spray
        let worldX: CGFloat
        let y: CGFloat
        let at: Double
        let zoom: CGFloat
    }

    private var props: [Prop] = []
    private var puffs: [Puff] = []
    private var trail: [(worldX: CGFloat, y: CGFloat)] = []
    private var nextHurdle: Double?
    private var lastStep = 0
    private var wasAirborne = false
    /// 직전 장면의 러너 몸 (화면 좌표).
    private(set) var body: CGRect = .zero

    func reset() {
        props.removeAll()
        puffs.removeAll()
        trail.removeAll()
        nextHurdle = nil
    }

    // MARK: 갱신

    func update(time: Double, scroll: CGFloat, speed: CGFloat, size: CGSize, active: Bool) {
        let right = scroll + size.width + 24
        if nextHurdle == nil { nextHurdle = time + 0.3 }

        if active, speed > 70, GameDecor.shared.equipped(.crash) != nil, let due = nextHurdle, time >= due {
            let sprite: GameSprite = [.mushroom, .cactus, .spikes].randomElement() ?? .mushroom
            let x = right + 10
            props.append(Prop(sprite: sprite, worldX: x))
            nextHurdle = time + .random(in: 9...20)
        } else if speed <= 70, let due = nextHurdle, due < time {
            nextHurdle = time + .random(in: 1...3)
        }

        props.removeAll { prop in
            prop.worldX - scroll < -40
        }
        // 부딪힐 장애물에 몸 앞이 닿으면 고른 부딪힘이 터지고 장애물은 사라진다
        if body.width > 0, let index = props.firstIndex(where: { $0.worldX - scroll <= body.maxX - body.width * 0.15 }) {
            let prop = props.remove(at: index)
            for part in GameFX.crash(GameDecor.shared.equipped(.crash)) {
                puffs.append(Puff(spray: part.spray, worldX: prop.worldX + part.offset.x, y: body.maxY - prop.sprite.size.height / 2 - part.offset.y,
                                  at: time, zoom: 1))
            }
            onBump()
        }
        puffs.removeAll { time - $0.at > Double($0.spray.life) + 0.1 }
    }

    /// 발이 땅에 닿을 때마다(한 주기에 두 번) 먼지를 일으키고, 뛰었다 내려오면 크게 일으킨다.
    func step(gait: CGFloat, time: Double, scroll: CGFloat, feet: CGPoint, airborne: Bool, speed: CGFloat) {
        let step = Int(floor(gait * 2))
        defer {
            lastStep = step
            wasAirborne = airborne
        }
        // 발먼지를 고르지 않았으면 먼지를 일으키지 않는다
        guard let dust = GameDecor.shared.equipped(.dust) else { return }
        if wasAirborne && !airborne {
            puffs.append(Puff(spray: GameFX.dust(dust, landing: true), worldX: scroll + feet.x, y: feet.y, at: time,
                              zoom: 1.6))
            return
        }
        guard !airborne, speed > 12, step != lastStep else { return }
        puffs.append(Puff(spray: GameFX.dust(dust, landing: false), worldX: scroll + feet.x, y: feet.y, at: time,
                          zoom: 1.3))
    }

    /// 이번 장면의 러너 몸 (화면 좌표). 꼬리를 달았으면 등 자리를 땅 좌표로 남긴다.
    func record(back: CGPoint, scroll: CGFloat, speed: CGFloat, body: CGRect) {
        self.body = body
        guard GameDecor.shared.equipped(.trail) != nil, speed > 12 else {
            if !trail.isEmpty { trail.removeFirst() }
            return
        }
        trail.append((scroll + back.x, back.y))
        // 땅 좌표 기준으로 몸 길이 두 배쯤만 남긴다
        trail.removeAll { scroll + back.x - $0.worldX > 150 }
        if trail.count > 40 { trail.removeFirst(trail.count - 40) }
    }

    // MARK: 그리기

    /// 땅: 장애물, 꼬리, 발먼지. 러너보다 먼저.
    func drawGround(_ cg: CGContext, groundY: CGFloat, scroll: CGFloat, time: Double) {
        for prop in props {
            let x = prop.worldX - scroll
            let sprite = prop.sprite
            guard let image = sprite.frame(at: time) else { continue }
            let scale = sprite.scale
            let content = sprite.content
            let rect = CGRect(x: x - CGFloat(image.width) * scale / 2, y: groundY - content.maxY * scale + 1,
                              width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            cg.setFillColor(NSColor.black.withAlphaComponent(0.22).cgColor)
            cg.fillEllipse(in: CGRect(x: x - sprite.size.width * 0.45, y: groundY - 2, width: sprite.size.width * 0.9, height: 4))
            GameAssets.draw(image, in: rect, cg)
        }
        if let item = GameDecor.shared.equipped(.trail), trail.count > 1 {
            GameFX.drawTrail(item, points: trail.map { CGPoint($0.worldX - scroll, $0.y) }, time: time, cg)
        }
        for puff in puffs {
            let origin = CGPoint(puff.worldX - scroll, puff.y)
            cg.saveGState()
            cg.translateBy(x: origin.x, y: origin.y)
            cg.scaleBy(x: puff.zoom, y: puff.zoom)
            cg.translateBy(x: -origin.x, y: -origin.y)
            GameFX.drawSpray(puff.spray, from: origin, age: CGFloat(time - puff.at), time: time, cg)
            cg.restoreGState()
        }
    }
}

extension Sky {
    static func isNight(_ hour: Int) -> Bool { hour >= 20 || hour < 5 }
}
