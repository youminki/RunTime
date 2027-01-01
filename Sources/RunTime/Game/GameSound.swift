import AppKit

/// 게임과 무대 효과음 (CC0, 출처는 Assets/Game/CREDITS.txt). 메뉴바 앱이라 작게 낸다.
final class GameSound {
    enum Effect: String, CaseIterable {
        case jump, coin, hit, milestone, record, airjump, shield, nearmiss
        // 짧은 음악: 신기록·고스트 이김, 게임 오버
        case fanfare, gameover
        // 무대: 쓰다듬기
        case pet
    }

    static let shared = GameSound()

    private static let key = "gameSoundOn"
    private var sounds: [Effect: NSSound] = [:]

    var isOn: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    /// 소리 파일을 읽고 오디오 서버에 묻는 일이라 메인에서 하면 무대가 늦게 뜬다. 무대가 생길 때 미리 부른다.
    func prepare() {
        guard !preparing else { return }
        preparing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Self.load()
            DispatchQueue.main.async { self.sounds = loaded }
        }
    }

    private var preparing = false

    private init() {}

    private static func load() -> [Effect: NSSound] {
        var sounds: [Effect: NSSound] = [:]
        let folder = Bundle.assets.resourceURL?.appendingPathComponent("Assets/Game")
        for effect in Effect.allCases {
            guard let url = folder?.appendingPathComponent("\(effect.rawValue).m4a"),
                  let sound = NSSound(contentsOf: url, byReference: false) else { continue }
            sound.volume = switch effect {
            case .jump, .nearmiss, .pet: 0.25
            case .fanfare, .gameover: 0.3
            default: 0.35
            }
            sounds[effect] = sound
        }
        return sounds
    }

    func play(_ effect: Effect) {
        guard isOn, let sound = sounds[effect] else { return }
        // 같은 소리가 겹치면 처음부터 다시
        if sound.isPlaying { sound.stop() }
        sound.play()
    }
}
