import CoreGraphics
import Foundation

/// 앱 이름·창 제목 검색.
/// 한글은 자모로 풀어 비교한다. "크롬"을 치는 동안 글자는 "ㅋ → 크 → 클 → 크로 → 크롬"으로 바뀌는데,
/// 글자 단위로 비교하면 "클"에서 결과가 사라졌다가 다시 나타난다.
enum WindowSearch {
    /// 비교하기 좋게 풀어 둔 글자열
    struct Key {
        var units: [Character] = []
        /// 글자(음절)가 시작되는 자리인지. "ㄱ"이 "박"의 받침에 걸리지 않도록 여기서만 비교를 시작한다.
        var starts: [Bool] = []
        /// 단어가 시작되는 자리인지 (순위용)
        var wordStarts: [Bool] = []

        init(_ text: String) {
            // 파일 이름에서 온 제목은 자모가 분리된 형태(NFD)일 수 있어 먼저 합친다
            let folded = text.precomposedStringWithCanonicalMapping
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .precomposedStringWithCanonicalMapping
            var newWord = true
            for ch in folded {
                for (i, u) in Self.decompose(ch).enumerated() {
                    units.append(u)
                    starts.append(i == 0)
                    wordStarts.append(i == 0 && newWord)
                }
                newWord = !(ch.isLetter || ch.isNumber)
            }
        }

        private static let initials = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
        private static let vowels = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
        private static let finals = Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ")
        /// 두 번에 나눠 치는 자모 ("고 → 과", "달 → 닭"처럼 치는 도중에도 이어지게)
        private static let compounds: [Character: [Character]] = [
            "ㅘ": ["ㅗ", "ㅏ"], "ㅙ": ["ㅗ", "ㅐ"], "ㅚ": ["ㅗ", "ㅣ"], "ㅝ": ["ㅜ", "ㅓ"], "ㅞ": ["ㅜ", "ㅔ"],
            "ㅟ": ["ㅜ", "ㅣ"], "ㅢ": ["ㅡ", "ㅣ"], "ㄳ": ["ㄱ", "ㅅ"], "ㄵ": ["ㄴ", "ㅈ"], "ㄶ": ["ㄴ", "ㅎ"],
            "ㄺ": ["ㄹ", "ㄱ"], "ㄻ": ["ㄹ", "ㅁ"], "ㄼ": ["ㄹ", "ㅂ"], "ㄽ": ["ㄹ", "ㅅ"], "ㄾ": ["ㄹ", "ㅌ"],
            "ㄿ": ["ㄹ", "ㅍ"], "ㅀ": ["ㄹ", "ㅎ"], "ㅄ": ["ㅂ", "ㅅ"],
        ]

        private static func decompose(_ ch: Character) -> [Character] {
            ch.unicodeScalars.flatMap { s -> [Character] in
                let v = Int(s.value)
                switch v {
                case 0xAC00...0xD7A3:   // 완성된 음절
                    let i = v - 0xAC00
                    let parts = [initials[i / 588], vowels[i % 588 / 28]] + (i % 28 > 0 ? [finals[i % 28 - 1]] : [])
                    return parts.flatMap(split)
                case 0x1100...0x1112: return [initials[v - 0x1100]]   // 합쳐지지 않고 남은 자모
                case 0x1161...0x1175: return split(vowels[v - 0x1161])
                case 0x11A8...0x11C2: return split(finals[v - 0x11A8])
                default: return split(Character(s))
                }
            }
        }

        private static func split(_ c: Character) -> [Character] { compounds[c] ?? [c] }
    }

    private enum Place: Int { case inside = 1, word, prefix, whole }

    /// 가장 좋은 자리에서 맞은 결과. 맞지 않으면 nil
    private static func place(of token: [Character], in key: Key) -> Place? {
        guard !token.isEmpty, token.count <= key.units.count else { return nil }
        var found: Place?
        for i in 0...(key.units.count - token.count) where key.starts[i] {
            guard key.units[i..<(i + token.count)].elementsEqual(token) else { continue }
            if i == 0 { return token.count == key.units.count ? .whole : .prefix }
            if key.wordStarts[i] { return .word }
            found = .inside
        }
        return found
    }

    /// 띄어 쓴 낱말이 앱 이름이나 제목에 모두 있어야 결과. 클수록 알맞음, 없으면 nil.
    /// 앱 이름이 맞은 쪽을 제목보다 앞세운다.
    static func score(_ query: String, appName: String, title: String) -> Int? {
        let tokens = query.split(whereSeparator: \.isWhitespace).map { Key(String($0)).units }
        guard !tokens.isEmpty else { return nil }
        let app = Key(appName), title = Key(title)
        var total = 0
        for t in tokens {
            let a = place(of: t, in: app).map { $0.rawValue * 10 + 5 }
            let b = place(of: t, in: title).map { $0.rawValue * 10 }
            guard let best = [a, b].compactMap({ $0 }).max() else { return nil }
            total += best
        }
        return total
    }

    /// 맞는 창 번호를 알맞은 순서로 (같으면 앞에 있는 창부터). 검색어가 비었으면 nil = 거르지 않음
    static func matches(_ query: String, in items: [WindowItem]) -> [CGWindowID]? {
        guard query.contains(where: { !$0.isWhitespace }) else { return nil }
        return items.compactMap { w in score(query, appName: w.appName, title: w.title).map { (w, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.zIndex < $1.0.zIndex }
            .map(\.0.id)
    }
}
