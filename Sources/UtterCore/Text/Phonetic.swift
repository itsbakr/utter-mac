import Foundation

/// Sound-alike keys for dictionary near-miss detection.
enum Phonetic {
    /// Lowercase letters and digits as Unicode scalar values.
    static func normalized(_ text: some StringProtocol) -> [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            switch v {
            case 0x30...0x39, 0x61...0x7A: out.append(v)
            case 0x41...0x5A: out.append(v + 32)
            case 0..<0x80: continue
            default:
                guard CharacterSet.alphanumerics.contains(scalar) else { continue }
                out.append(contentsOf: String(scalar).lowercased().unicodeScalars.map(\.value))
            }
        }
        return out
    }

    /// Consonant skeleton: vowels dropped (a leading vowel becomes "a"), similar consonants merged,
    /// repeats collapsed unless a vowel separates them. P and B share a class because the speaker's
    /// accent swaps them ("broad" for "prod").
    static func key(_ text: some StringProtocol) -> String {
        let letters = Array(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        var out: [Character] = []
        var vowelSinceLast = false
        func push(_ c: Character) {
            if out.last != c || vowelSinceLast { out.append(c) }
            vowelSinceLast = false
        }
        var i = 0
        while i < letters.count {
            let c = Character(letters[i])
            let next: Character? = i + 1 < letters.count ? Character(letters[i + 1]) : nil
            switch c {
            case "a", "e", "i", "o", "u", "y", "h", "w":
                if out.isEmpty, "aeiouy".contains(c) { out.append("a") }
                if "aeiouy".contains(c) { vowelSinceLast = true }
            case "b", "p":
                if c == "p", next == "h" { push("f"); i += 1 } else { push("b") }
            case "c":
                if let next, "eiy".contains(next) { push("s") } else { push("k") }
                if next == "k" { i += 1 }
            case "k", "q", "g": push("k")
            case "d", "t": push("t")
            case "f", "v": push("f")
            case "s", "z": push("s")
            case "x": push("k"); push("s")
            default: push(c)
            }
            i += 1
        }
        return String(out)
    }

    /// Levenshtein distance, or nil once it must exceed `max`.
    static func distance(_ a: [UInt32], _ b: [UInt32], max limit: Int) -> Int? {
        if abs(a.count - b.count) > limit { return nil }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMin = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMin = min(rowMin, current[j])
            }
            if rowMin > limit { return nil }
            swap(&previous, &current)
        }
        return previous[b.count] <= limit ? previous[b.count] : nil
    }
}
