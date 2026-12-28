import Foundation

/// 이름 뒤에 붙는 조사를 받침에 맞춰 고른다.
public enum Josa {
    public enum Kind {
        case eul, i, eun, ro

        fileprivate var pair: (final: String, open: String) {
            switch self {
            case .eul: return ("을", "를")
            case .i: return ("이", "가")
            case .eun: return ("은", "는")
            case .ro: return ("으로", "로")
            }
        }
    }

    /// 영문처럼 읽는 법을 모르는 말로 끝나면 `을(를)`처럼 둘 다 쓴다.
    public static func of(_ word: String, _ kind: Kind) -> String {
        let pair = kind.pair
        guard let last = word.precomposedStringWithCanonicalMapping.last(where: { $0.isLetter || $0.isNumber }),
              let final = finalConsonant(last) else {
            return kind == .ro ? "(으)로" : "\(pair.final)(\(pair.open))"
        }
        // '로'는 ㄹ 받침 뒤에서도 '으'가 붙지 않는다
        if final == 0 || (kind == .ro && final == rieul) { return pair.open }
        return pair.final
    }

    private static let rieul = 8

    /// 끝소리 번호 (0은 받침 없음). 숫자는 한자음으로 읽는다. 모르면 nil.
    private static func finalConsonant(_ character: Character) -> Int? {
        if let digit = character.wholeNumberValue, (0...9).contains(digit) {
            return [21, rieul, 0, 16, 0, 0, 1, rieul, rieul, 0][digit]
        }
        guard character.unicodeScalars.count == 1, let value = character.unicodeScalars.first?.value,
              (0xAC00...0xD7A3).contains(value) else { return nil }
        return Int((value - 0xAC00) % 28)
    }
}
