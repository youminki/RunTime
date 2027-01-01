import AppKit

// 캐릭터는 36×22 설계 좌표(y 아래로, 바닥 y = 21)에 벡터로 그린다.
// 메뉴바는 그대로, 팝오버 무대와 설정 타일은 배율만 키워 같은 그림을 쓴다.

let tau = CGFloat.pi * 2

enum Stage {
    static let size = CGSize(width: 36, height: 22)
    static let ground: CGFloat = 21
}

// MARK: - 자세

/// 한 장면의 자세. 같은 자세라도 `phase`(0~1 주기)에 따라 다리·꼬리·숨이 움직인다.
struct CharacterPose {
    enum Activity: Equatable {
        case stand   // 제자리 (숨쉬기)
        case walk
        case run     // speed로 보폭과 몸 기울기를 키운다
        case sit     // 지쳐 앉음
        case sleep
    }

    enum Eyes { case open, closed, happy }

    var activity: Activity
    var phase: CGFloat = 0
    /// 달리기 세기 (1 = 달리기, 1.3 = 전력 질주).
    var speed: CGFloat = 1
    var eyes: Eyes = .open
    /// 헐떡이거나 하품할 때 입을 벌린다.
    var mouthOpen = false
    /// 손 흔들기 진행(주기 단위). 그림 러너는 시트의 손 흔들기 줄로 그리고, 벡터 러너는 쓰지 않는다.
    var wave: CGFloat?
    /// 뛰는 진행 (0 도약 ~ 1 착지). 그림 러너는 시트의 점프 줄로 그리고, 벡터 러너는 쓰지 않는다.
    var jump: CGFloat?
    /// 생각하는 진행(주기 단위). 그림 러너는 시트의 검토 줄로 그리고, 벡터 러너는 쓰지 않는다.
    var review: CGFloat?
    /// 무언가를 기다린다 (Claude 승인 대기). 그림 러너는 시트의 기다리기 줄로 그리고, 벡터 러너는 쓰지 않는다.
    var waiting = false
    /// 앉은 자세에서 고개를 떨군다 (한도 경고). 그림 러너는 시트의 슬픔 줄로 그린다.
    var sad = false
    /// 왼쪽을 보고 있다. 장면이 좌우를 뒤집기 전에 정한다. 그림 러너는 시트에 왼쪽 달리기 줄이 있으면 그 줄로 그린다
    /// (뒤집은 그림은 든 물건·무늬가 거울처럼 바뀐다).
    var leftward = false

    var cycle: CGFloat { phase - floor(phase) }
}

// MARK: - 색

/// 캐릭터 고유색. 팝오버 무대와 '본래 색' 테마에서 쓴다.
struct CharacterPalette {
    var body: NSColor
    var belly: NSColor
    var dark: NSColor
    var accent: NSColor = NSColor(hex: 0xFF9F2E)
    var horn: NSColor = NSColor(hex: 0xFFD45E)
    var pink: NSColor = NSColor(hex: 0xFF8FA8)
    var extra: NSColor = NSColor(hex: 0xB48CFF)
    /// 그림 러너(Petdex, 내 그림)에 덧입힐 색. 그림의 명암은 두고 색만 바꾼다.
    var imageTint: NSColor?
}

enum Role {
    case body, belly, dark, accent, horn, pink, extra
    case white   // 눈 하이라이트·이빨처럼 항상 흰색
    case ink     // 코·입처럼 항상 진한 색
    case glass   // UFO 유리처럼 반투명
}

/// 그리는 방식. 메뉴바 기본은 단색 실루엣, 팝오버는 외곽선·명암을 넣은 컬러.
struct CharacterLook {
    var rich: Bool
    var palette: CharacterPalette
    /// 단색일 때 몸 색.
    var tint: NSColor
    /// 외곽선 두께(설계 좌표). 화면 배율이 크면 얇게 준다.
    var outline: CGFloat = 0.55
    /// 한도 경고: 빨갛게 덮는다.
    var alarm = false

    static func mono(_ color: NSColor) -> CharacterLook {
        CharacterLook(rich: false, palette: .init(body: color, belly: color, dark: color), tint: color)
    }

    func color(_ role: Role, far: Bool) -> NSColor? {
        let base: NSColor?
        if rich {
            switch role {
            case .body: base = palette.body
            case .belly: base = palette.belly
            case .dark: base = palette.dark
            case .accent: base = palette.accent
            case .horn: base = palette.horn
            case .pink: base = palette.pink
            case .extra: base = palette.extra
            case .white: base = .white
            case .ink: base = NSColor(hex: 0x231F2E)
            case .glass: base = NSColor(hex: 0xA8ECFF).withAlphaComponent(0.75)
            }
            return far ? base?.shaded(by: 0.22) : base
        }
        switch role {
        case .body, .belly, .dark, .extra: base = tint
        case .accent: base = .systemOrange
        case .horn: base = .systemYellow
        case .glass: base = tint.withAlphaComponent(0.45)
        case .pink, .white, .ink: base = nil   // 단색에선 세부 장식을 생략
        }
        return far ? base?.withAlphaComponent(0.5) : base
    }
}

// MARK: - 도형 모음

/// 캐릭터 한 장면을 이루는 도형. 채우기(fill)와 둥근 선(stroke)을 함께 쓸 수 있다.
struct Part {
    enum Layer { case base, detail, eye }

    var path: CGPath
    var fill: Bool
    var stroke: CGFloat
    var role: Role
    var far = false
    var layer: Layer = .base
    /// 앞쪽 다리처럼 몸 위에 겹쳐도 경계가 보여야 하는 도형.
    var ownOutline = false
    var eyeCenter = CGPoint.zero
    var eyeRadius: CGFloat = 0
    /// 내 러너: 도형 대신 그림을 그린다 (`imageRect`에, 아래끝 중심 기준 `imageRotation`만큼 기울여).
    var image: CGImage?
    var imageRect = CGRect.zero
    var imageRotation: CGFloat = 0
    /// 그림을 좌우로 뒤집어 그린다. 장면이 왼쪽을 보며 뒤집을 때, 이미 왼쪽을 보는 그림을 원래대로 보이게 한다.
    var imageMirrored = false
}

final class Sketch {
    private(set) var parts: [Part] = []
    let pose: CharacterPose

    init(pose: CharacterPose) { self.pose = pose }

    func add(_ part: Part) { parts.append(part) }

    func ellipse(_ c: CGPoint, _ rx: CGFloat, _ ry: CGFloat, rotation: CGFloat = 0,
                 _ role: Role = .body, far: Bool = false, own: Bool = false) {
        var t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotation)
        let path = CGPath(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2), transform: &t)
        add(Part(path: path, fill: true, stroke: 0, role: role, far: far, ownOutline: own))
    }

    func circle(_ c: CGPoint, _ r: CGFloat, _ role: Role = .body, far: Bool = false, own: Bool = false) {
        ellipse(c, r, r, role, far: far, own: own)
    }

    func shape(_ path: CGPath, round: CGFloat = 0, _ role: Role = .body, far: Bool = false,
               own: Bool = false, layer: Part.Layer = .base) {
        add(Part(path: path, fill: true, stroke: round * 2, role: role, far: far, layer: layer, ownOutline: own))
    }

    // MARK: 세부 (컬러에서만)

    func eye(_ c: CGPoint, _ r: CGFloat) {
        add(Part(path: CGPath(rect: .zero, transform: nil), fill: false, stroke: 0, role: .ink,
                 layer: .eye, eyeCenter: c, eyeRadius: r))
    }

    func detail(_ path: CGPath, _ role: Role) {
        add(Part(path: path, fill: true, stroke: 0, role: role, layer: .detail))
    }
}

/// 캐릭터 하나. 자세를 받아 도형을 쌓는다.
protocol CharacterRig {
    var palette: CharacterPalette { get }
    /// 그림(Petdex·내 그림) 러너인지. 그림은 돌리거나 찌그러뜨리면 도트가 깨져 어색하다.
    var isPicture: Bool { get }
    func draw(_ s: Sketch)
}

extension CharacterRig {
    var isPicture: Bool { false }
}

// MARK: - 걸음 계산

// MARK: - 수학

func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

func smoothstep(_ t: CGFloat) -> CGFloat {
    let x = min(max(t, 0), 1)
    return x * x * (3 - 2 * x)
}

extension CGPoint {
    init(_ x: CGFloat, _ y: CGFloat) { self.init(x: x, y: y) }

    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }

    var length: CGFloat { sqrt(x * x + y * y) }
    var normalized: CGPoint { length > 0 ? self * (1 / length) : CGPoint(x: 1, y: 0) }

    /// 원점 기준 회전 (y 아래 좌표라 양수 = 시계 방향).
    func rotated(_ angle: CGFloat) -> CGPoint {
        CGPoint(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle))
    }

    static func polar(_ angle: CGFloat, _ r: CGFloat) -> CGPoint {
        CGPoint(x: cos(angle) * r, y: sin(angle) * r)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// 어둡게 (0~1).
    func shaded(by amount: CGFloat) -> NSColor {
        blended(withFraction: amount, of: NSColor(hex: 0x1E1A2E)) ?? self
    }

    func tinted(by amount: CGFloat) -> NSColor {
        blended(withFraction: amount, of: .white) ?? self
    }
}
