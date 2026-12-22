import Foundation

/// Everyday English words that must never become a heard-as spelling on their own: a heard-as variant is
/// replaced everywhere, so "board" alone would break "board meeting" (SPEC 9.11). The app adds the system
/// spell checker on top of this list; tests and yapnip-cli use the list alone.
public enum CommonWords {
    /// The word, or the word without a plural, possessive, past or -ing ending, is on the built-in lists.
    public static func isCommon(_ word: String) -> Bool {
        let key = TextTools.norm(word)
        return ([key] + stems(of: key)).contains { functionWords.contains($0) || frequent.contains($0) }
    }

    /// "papers" to "paper", "fixes" to "fix", "merged" to "merge" and "merg", "running" to "runn" and "run".
    static func stems(of word: String) -> [String] {
        var out: [String] = []
        for suffix in ["s", "es", "ed", "d", "ing"] where word.count > suffix.count + 2 && word.hasSuffix(suffix) {
            let stem = String(word.dropLast(suffix.count))
            out.append(stem)
            if let last = stem.last, stem.dropLast().last == last { out.append(String(stem.dropLast())) }
        }
        return out
    }

    /// Articles, pronouns, prepositions, auxiliaries and conjunctions. A suggestion whose term is only these
    /// words is grammar, not vocabulary.
    public static func isFunctionWord(_ word: String) -> Bool { functionWords.contains(TextTools.norm(word)) }

    static let functionWords: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "i", "me", "my", "mine", "we", "us", "our", "you", "your",
        "he", "him", "his", "she", "her", "it", "its", "they", "them", "their", "what", "which", "who", "whom",
        "whose", "and", "or", "but", "nor", "so", "if", "then", "than", "because", "as", "while", "when", "where",
        "of", "in", "on", "at", "to", "for", "with", "by", "from", "about", "into", "onto", "over", "under", "up",
        "down", "out", "off", "is", "am", "are", "was", "were", "be", "been", "being", "do", "does", "did", "have",
        "has", "had", "will", "would", "shall", "should", "can", "could", "may", "might", "must", "not", "no",
        "yes", "im", "ive", "ill", "id", "youre", "theyre", "dont", "doesnt", "didnt", "isnt",
        "arent", "wasnt", "cant", "wont", "thats", "theres", "lets", "just", "also", "too", "very", "all", "any",
        "some", "each", "every", "both", "either", "neither", "there", "here", "now", "how", "why",
    ]

    static let frequent: Set<String> = [
        "about", "after", "again", "ago", "ahead", "all", "almost", "already", "always", "another", "ask", "away",
        "back", "bad", "base", "before", "best", "better", "big", "bit", "board", "book", "both", "box", "break",
        "bring", "broad", "build", "bug", "call", "case", "cash", "change", "check", "clean", "clear", "close",
        "code", "come", "copy", "could", "cut", "data", "day", "deal", "did", "done", "down", "each", "end", "even",
        "ever", "fact", "far", "feel", "few", "file", "find", "fine", "first", "fix", "form", "free", "full", "get",
        "give", "go", "going", "gonna", "good", "great", "group", "guess", "hand", "hard", "head", "help", "high",
        "hold", "home", "hope", "idea", "issue", "item", "keep", "kind", "know", "last", "late", "later", "lead",
        "least", "leave", "left", "less", "let", "level", "life", "light", "like", "line", "link", "list", "little",
        "live", "load", "long", "look", "lot", "low", "made", "main", "make", "many", "mark", "matter", "maybe",
        "mean", "meet", "mind", "miss", "mode", "more", "most", "move", "much", "name", "need", "never", "new",
        "next", "nice", "note", "number", "okay", "old", "once", "one", "only", "open", "order", "other", "page",
        "part", "pass", "past", "pay", "people", "pick", "place", "plan", "play", "point", "post", "pretty", "pull",
        "push", "put", "quick", "quite", "rate", "read", "ready", "real", "really", "right", "room", "round", "run",
        "same", "save", "say", "see", "seem", "send", "set", "show", "side", "sign", "simple", "since", "small",
        "some", "something", "sort", "sound", "start", "state", "still", "stop", "stuff", "sure", "take", "talk",
        "tell", "test", "thing", "things", "think", "time", "today", "together", "top", "try", "turn", "two", "type",
        "use", "used", "user", "want", "way", "week", "well", "went", "whole", "work", "world", "write", "yeah",
        "year", "yet",
        // Everyday words of developer speech: as a lone heard-as each would be rewritten everywhere.
        "actually", "answer", "anyway", "app", "basically", "branch", "button", "cache", "click", "client",
        "comment", "commit", "config", "content", "context", "debug", "default", "delete", "deploy", "design",
        "detail", "document", "error", "event", "example", "feature", "field", "folder", "format", "function",
        "hook", "image", "index", "input", "job", "key", "layer", "library", "local", "log", "logic", "login",
        "menu", "merge", "message", "method", "model", "module", "network", "object", "option", "output",
        "package", "paper", "patch", "path", "phone", "picture", "port", "price", "probably", "problem", "process",
        "product", "profile", "project", "prompt", "query", "question", "queue", "record", "release", "repo",
        "report", "request", "reset", "response", "result", "review", "role", "route", "rule", "schema", "screen",
        "script", "scroll", "search", "section", "select", "server", "service", "session", "setting", "share",
        "source", "space", "split", "stack", "status", "step", "store", "string", "style", "switch", "sync",
        "system", "table", "task", "team", "template", "text", "thread", "token", "tool", "track", "tree",
        "update", "value", "version", "video", "view", "wait", "watch", "window", "word", "worker",
    ]
}
