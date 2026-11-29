import Foundation

/// Cleans up Parakeet's output with plain text rules: spoken commands, filler words, false
/// starts and spoken lists. Parakeet already punctuates, capitalizes and writes most numbers, so
/// this only fixes what it leaves verbatim. It runs in well under a millisecond, where a
/// language model pass would add hundreds.
enum Formatter {
    static func format(_ input: String) -> String {
        var text = input
        text = retract(text)
        text = spokenPunctuation(text)
        text = lineBreaks(text)
        text = fillers.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "")
        text = spokenEmails(text)
        text = spokenCodeNames(text)
        text = fragments(text)
        // "like" goes before the repeats it sat between are looked for: "get a like a response".
        text = fillerLike(text)
        text = restarts(text)
        text = sentenceRestarts(text)
        text = prefixRepairs(text)
        text = stutters.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "$1")
        text = cleanDoubleTo(text)
        text = fillerWords(text)
        text = selfCorrections(text)
        text = slashPaths(text)
        text = canonicalBrands(text)
        text = indefiniteArticles(text)
        text = consistentAcronyms(text)
        text = spokenNumbers(text)
        text = quantities(text)
        text = list(text)
        text = spokenSeries(text)
        return tidy(text)
    }

    // MARK: - Spoken commands

    private static let scratchThat = regex(#"[,;:]?\s*\b(?:scratch|strike) that\b[.,;:!?]?\s*"#)
    /// Unambiguous spoken sentence-level retraction cues when followed by a replacement clause:
    /// "Ship it today. Wait, no, ship it tomorrow." -> "Ship it tomorrow."
    private static let retractionCue = regex(
        #"(?:(?<=[.!?]\s)|(?<=,\s)|^)\b(?:wait,?\s+no|no,?\s+wait|actually,?\s+no|never\s*mind)\b[.,;:!?]?\s+(?=\S)"#)

    /// "Let's meet at 5, scratch that, let's meet at 6" → "Let's meet at 6". Drops the sentence
    /// (or the clause, when spoken mid-sentence) before the command.
    private static func retract(_ input: String) -> String {
        var text = input
        while let match = scratchThat.firstMatch(in: text, range: text.fullRange),
            let range = Range(match.range, in: text)
        {
            var before = text[..<range.lowerBound]
            // When "Scratch that." is its own sentence, it retracts the previous one.
            while let last = before.last, last.isWhitespace || ".!?".contains(last) { before.removeLast() }
            let cut = before.lastIndex { ".!?\n".contains($0) }.map { text.index(after: $0) } ?? text.startIndex
            let kept = String(text[..<cut])
            let rest = String(text[range.upperBound...])
            text = kept.isEmpty || rest.isEmpty ? kept + rest : kept + " " + rest
        }
        while let match = retractionCue.firstMatch(in: text, range: text.fullRange),
            let range = Range(match.range, in: text)
        {
            var before = text[..<range.lowerBound]
            while let last = before.last, last.isWhitespace || ",.!?".contains(last) { before.removeLast() }
            guard !before.isEmpty else { break }
            let cut = before.lastIndex { ".!?\n".contains($0) }.map { text.index(after: $0) } ?? text.startIndex
            let kept = String(text[..<cut])
            let rest = String(text[range.upperBound...])
            let capRest = capitalizedFirst(rest)
            text = kept.isEmpty ? capRest : kept + " " + capRest
        }
        return text
    }

    private static let questionMark = regex(#"\s*,?\s*\bquestion mark\b[?.,!]?"#)
    private static let exclamationMark = regex(#"\s*,?\s*\bexclamation (?:mark|point)\b[!.,?]?"#)

    private static func spokenPunctuation(_ text: String) -> String {
        let text = questionMark.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "?")
        return exclamationMark.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "!")
    }

    private static let lineBreak = regex(#"\s*[,;:.]?\s*\bnew (line|paragraph)\b[,;:.]?\s*"#)

    /// "Dear team, new paragraph, the release slipped, new line, thanks" →
    /// "Dear team,\n\nThe release slipped.\nThanks". Short lines such as greetings and
    /// sign-offs end in a comma, longer ones in a period.
    private static func lineBreaks(_ input: String) -> String {
        var text = input
        for match in lineBreak.matches(in: input, range: input.fullRange).reversed() {
            guard let range = Range(match.range, in: text), let kind = Range(match.range(at: 1), in: text)
            else { continue }
            let breakText = text[kind].lowercased() == "paragraph" ? "\n\n" : "\n"
            let line = text[..<range.lowerBound].split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
            var ending = ""
            if let last = line.last, last.isLetter || last.isNumber {
                ending = line.split(separator: " ").count <= 3 ? "," : "."
            }
            text.replaceSubrange(range, with: ending + breakText)
        }
        return text
    }

    // MARK: - Disfluencies

    private static let fillers = regex(#"(?:,\s*)?(?<![\w'])(?:u+m+|u+h+m*|e+r+m+|h+m+)\b(?:[,.](?=\s|$))?"#)

    private static let stutters = regex(
        #"\b(?!had\b|that\b|very\b|bye\b|ha\b|no\b|yes\b|so\b|really\b|to\b|zero\b|oh\b|one\b|two\b|three\b|four\b|five\b|six\b|seven\b|eight\b|nine\b|ten\b|eleven\b|twelve\b|thirteen\b|fourteen\b|fifteen\b|sixteen\b|seventeen\b|eighteen\b|nineteen\b|twenty\b|thirty\b|forty\b|fifty\b|sixty\b|seventy\b|eighty\b|ninety\b)([a-z]{2,16}|i|a|i'm|it's)(?:\s+\1)+\b"#)

    /// Collapse "to to" only when NOT preceded by a verb/particle that legitimately takes a
    /// prepositional "to" object followed by an infinitive ("talking to to rename", "going to to get").
    private static let doubleTo = regex(#"\bto\s+to\b"#)
    private static let legitimateToPredecessors: Set<String> = [
        "talk", "talks", "talked", "talking", "speak", "speaks", "spoke", "speaking",
        "listen", "listens", "listened", "listening", "reply", "replies", "replied", "replying",
        "respond", "responds", "responded", "responding", "connect", "connected", "connecting",
        "refer", "refers", "referred", "referring", "point", "points", "pointed", "pointing",
        "link", "links", "linked", "linking", "send", "sent", "sending", "write", "wrote", "writing",
        "go", "goes", "went", "going", "come", "came", "coming", "reach", "reaches", "reached", "reaching",
        "out", "up", "back", "over",
    ]

    private static func cleanDoubleTo(_ input: String) -> String {
        var text = input
        let nonInfinitiveNext: Set<String> = ["the", "a", "an", "my", "your", "our", "their", "this", "that", "these", "those", "him", "her", "me", "us", "them"]
        for match in doubleTo.matches(in: input, range: input.fullRange).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let prevWord = before.split(whereSeparator: { !$0.isLetter && $0 != "'" }).last.map { $0.lowercased() } ?? ""
            let after = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
            let nextWord = after.split(whereSeparator: { !$0.isLetter && $0 != "'" }).first.map { $0.lowercased() } ?? ""
            // Only keep "to to" when preceded by a prepositional-object verb AND followed by an infinitive verb
            // ("talking to to rename", "going to to get"), never "going to to the store".
            if legitimateToPredecessors.contains(prevWord), !nextWord.isEmpty, !nonInfinitiveNext.contains(nextWord) {
                continue
            }
            let replacement = text[range].first?.isUppercase == true ? "To" : "to"
            text.replaceSubrange(range, with: replacement)
        }
        return text
    }

    /// Word-prefix self-repair: "tangent tangential" -> "tangential", "config configuration" -> "configuration".
    /// Requires both words lowercase, `cur` >= 4 chars, strict prefix of `next`, and the remainder not itself
    /// an inflection or standalone everyday word (so "pass password", "call callbacks", "back backend",
    /// "read README", "type TypeScript", "time timeout" are never corrupted).
    private static func prefixRepairs(_ input: String) -> String {
        let tokens = word.matches(in: input, range: input.fullRange).compactMap { Range($0.range, in: input) }
        var text = input
        for index in tokens.indices.reversed() where index + 1 < tokens.count {
            let cur = input[tokens[index]]
            let next = input[tokens[index + 1]]
            guard cur.count >= 4, next.count >= cur.count + 2,
                input[tokens[index].upperBound..<tokens[index + 1].lowerBound] == " ",
                cur.allSatisfy({ $0.isLowercase }),
                next.allSatisfy({ $0.isLowercase }),
                next.hasPrefix(cur)
            else { continue }
            let suffix = String(next.dropFirst(cur.count))
            // Skip inflections ("work working", "test tests") and real compound words ("pass password", "time timeout").
            if ["s", "es", "ed", "er", "ly", "ing", "al", "ic", "ist", "ism"].contains(suffix) { continue }
            if suffix.count >= 3 && Vocabulary.isEveryday(suffix) { continue }
            // Also skip if `suffix` minus trailing 's' is a real word ("call callbacks" -> "back").
            if suffix.hasSuffix("s") && suffix.count >= 4 && Vocabulary.isEveryday(String(suffix.dropLast())) { continue }
            text.removeSubrange(tokens[index].lowerBound..<tokens[index + 1].lowerBound)
        }
        return text
    }

    // MARK: - False starts

    private static let word = regex(#"[A-Za-z0-9]+(?:['’][A-Za-z]+)*"#)

    /// Every two-letter word and abbreviation worth keeping. Anything else that short, in
    /// lowercase, is the start of a word the speaker abandoned: "th", "ta", "wh".
    private static let twoLetterWords: Set<String> = [
        "ad", "ah", "ai", "am", "an", "as", "at", "ax", "be", "by", "cc", "cd", "ci", "cm", "co", "db", "dc", "do",
        "dr", "eg", "eh", "eu", "ex", "ft", "gb", "go", "ha", "he", "hi", "hm", "hr", "hz", "id", "ie", "if", "in",
        "ip", "is", "it", "js", "kb", "kg", "km", "la", "lb", "ma", "mb", "me", "mg", "ml", "mm", "mr", "ms", "my",
        "no", "ny", "of", "oh", "ok", "on", "or", "os", "ox", "oz", "pa", "pc", "pi", "pm", "pr", "pt", "px", "py",
        "qa", "re", "rs", "sf", "so", "st", "tb", "to", "ts", "tv", "ui", "uk", "um", "uh", "up", "us", "ux", "vm",
        "vs", "we", "ya", "ye", "yo",
    ]

    /// Drops the stub of a word the speaker cut off, which Parakeet writes as given:
    /// "so I think th if you give" → "so I think if you give", "to t test alerts" → "to test alerts".
    /// A lone letter goes only when the next word or the one after starts with it, so "plan b"
    /// and "x axis" are safe. Nothing next to a number is touched ("5 km", "v 2").
    private static func fragments(_ input: String) -> String {
        let tokens = word.matches(in: input, range: input.fullRange).compactMap { Range($0.range, in: input) }
        var text = input
        for index in tokens.indices.reversed() where index + 1 < tokens.count {
            let token = input[tokens[index]]
            guard token.count <= 2, token.allSatisfy({ $0.isLowercase }) else { continue }
            // Never delete a file extension (`.sh`, `.py`, `.ts`, `.go`) or path/identifier segment (`/a/`, `-x`).
            if tokens[index].lowerBound > input.startIndex {
                let prevChar = input[input.index(before: tokens[index].lowerBound)]
                if "./-_@".contains(prevChar) { continue }
            }
            let next = input[tokens[index + 1]]
            // Only a space may separate the stub from the word that replaced it.
            guard input[tokens[index].upperBound..<tokens[index + 1].lowerBound] == " ",
                !next.contains(where: \.isNumber), index == 0 || !input[tokens[index - 1]].contains(where: \.isNumber)
            else { continue }
            if token.count == 2 {
                guard !twoLetterWords.contains(String(token)) else { continue }
            } else {
                guard !"aio".contains(token) else { continue }
                let following = [next] + (index + 2 < tokens.count ? [input[tokens[index + 2]]] : [])
                guard following.contains(where: { $0.count > 2 && $0.lowercased().hasPrefix(token) }) else { continue }
            }
            text.removeSubrange(tokens[index].lowerBound..<tokens[index + 1].lowerBound)
        }
        return text
    }

    private static let alternatives: Set<String> = ["or", "and", "but", "nor", "then", "versus", "not"]
    private static let numberWordSet: Set<String> = Set(digitWords.keys).union(teenWords.keys).union(tensWords.keys)
    /// "The the", "a an": the speaker changed article; the second is the one they meant.
    private static let articleSwitch = regex(#"\b(?:the|a|an)\s+(the|a|an)\b(?=\s+\w)"#)
    /// "you're you just", "it's it keeps", "your you just": the same subject, started twice.
    private static let subjectRestart = regex(
        #"\b(?:(i|you|we|they|he|she|it|that|there)['’](?:m|re|s|ll|d|ve)\s+\1|your\s+(you))\b(?=\s+\w)"#)
    /// "this was this is": the same subject with the verb corrected.
    private static let verbRestart = regex(
        #"\b(i|you|we|they|he|she|it|this|that|there)\s+(?:is|was|are|were|am)\s+(\1\s+(?:is|was|are|were|am))\b"#)

    /// Keeps the second attempt when the speaker starts a phrase twice:
    /// "you should you should still store it" → "you should still store it",
    /// "enable it for the enable it for the workspace" → "enable it for the workspace".
    /// A run of two or more words said twice in a row is a restart; three or more may have a
    /// word or two of the abandoned attempt in between.
    private static func restarts(_ input: String) -> String {
        var text = input
        var changed = true
        // Collapsing one restart can bring the halves of another together.
        var passes = 0
        while changed, passes < 4 {
            changed = false
            passes += 1
            let tokens = word.matches(in: text, range: text.fullRange).compactMap { Range($0.range, in: text) }
            let words = tokens.map { text[$0].lowercased() }
            var removals: [Range<String.Index>] = []
            var index = 0
            search: while index < tokens.count {
                for length in stride(from: min(6, (tokens.count - index) / 2), through: 2, by: -1) {
                    for gap in 0...(length >= 3 ? 2 : 1) {
                        let second = index + length + gap
                        guard second + length <= tokens.count,
                            words[index..<(index + length)] == words[second..<(second + length)],
                            // For a 2-word repeat with a 1-word gap ("what files the what files"),
                            // only allow a short function/article word in the gap.
                            !(length == 2 && gap == 1 && !["the", "a", "an", "to", "of", "that", "it", "uh", "um"].contains(words[index + length])),
                            // "this one or this one first" offers two things, and "on and on and on"
                            // is said on purpose; nothing was abandoned.
                            !words[(index + length)..<second].contains(where: { alternatives.contains($0) }),
                            length > 2 || !words[index..<(index + length)].contains(where: { alternatives.contains($0) }),
                            // Counting aloud is not a restart: "one two one two".
                            !words[index..<(index + length)].contains(where: { numberWordSet.contains($0) || $0.first!.isNumber }),
                            // A restart stays within a sentence, and a pair of words within a clause.
                            !text[tokens[index].upperBound..<tokens[second + length - 1].lowerBound].contains(where: {
                                ".!?;:\n".contains($0) || (length == 2 && $0 == ",")
                            })
                        else { continue }
                        removals.append(tokens[index].lowerBound..<tokens[second].lowerBound)
                        index = second
                        changed = true
                        continue search
                    }
                }
                index += 1
            }
            for range in removals.reversed() { text.removeSubrange(range) }
        }
        text = articleSwitch.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "$1")
        text = subjectRestart.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "$1$2")
        return verbRestart.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "$2")
    }

    private static let danglingEndWords: Set<String> = [
        "to", "the", "a", "an", "for", "with", "of", "that", "if", "when", "whether", "about", "into", "from",
        "or", "and", "but", "should", "would", "could", "can", "will", "my", "your", "our", "their", "this",
        "these", "those",
    ]
    private static let emphaticOpeners: Set<String> = [
        "wait", "really", "seriously", "no", "yes", "yeah", "hey", "oh", "wow", "please", "never", "stop", "hold",
    ]
    private static let continuationBlockers: Set<String> = [
        "also", "too", "and", "or", "but", "then", "next", "instead", "either", "plus", "still", "again",
    ]
    private static let trailingContrastBlockers: Set<String> = ["too", "instead", "either"]

    /// High-precision Tier-1 cross-punctuation false-start restarts:
    /// 1) Verbatim strict-prefix restart across `.`, `?`, or `,` ("Fix the crash. Fix the crash that happens...").
    /// 2) Syntactically dangling clause before `.` or `?` followed by a restart sharing its opening
    ///    ("Can you add an option to? Can you add a setting that...").
    private static func sentenceRestarts(_ input: String) -> String {
        var text = input
        var passes = 0
        while passes < 4 {
            passes += 1
            // Split into clause/sentence spans separated by `.`, `?`, `!`, or `,` followed by whitespace.
            struct Span {
                let range: Range<String.Index>
                let words: [String]
                let terminator: Character?
            }
            var spans: [Span] = []
            var segStart = text.startIndex
            var i = text.startIndex
            while i < text.endIndex {
                let ch = text[i]
                if ".!?,;\n".contains(ch) {
                    let next = text.index(after: i)
                    let isBoundary = ch == "\n" || next == text.endIndex || text[next].isWhitespace
                    if isBoundary {
                        let rawSeg = String(text[segStart..<i])
                        let w = word.matches(in: rawSeg, range: rawSeg.fullRange)
                            .compactMap { Range($0.range, in: rawSeg) }
                            .map { rawSeg[$0].lowercased().replacingOccurrences(of: "’", with: "'") }
                        if !w.isEmpty {
                            spans.append(Span(range: segStart..<next, words: w, terminator: ch))
                        }
                        var after = next
                        while after < text.endIndex && text[after] == " " { after = text.index(after: after) }
                        segStart = after
                        i = after
                        continue
                    }
                }
                i = text.index(after: i)
            }
            if segStart < text.endIndex {
                let rawSeg = String(text[segStart..<text.endIndex])
                let w = word.matches(in: rawSeg, range: rawSeg.fullRange)
                    .compactMap { Range($0.range, in: rawSeg) }
                    .map { rawSeg[$0].lowercased().replacingOccurrences(of: "’", with: "'") }
                if !w.isEmpty {
                    spans.append(Span(range: segStart..<text.endIndex, words: w, terminator: nil))
                }
            }
            guard spans.count >= 2 else { break }

            var dropRange: Range<String.Index>?
            var shouldCapitalizeNext = false
            for idx in 0..<(spans.count - 1) {
                let s1 = spans[idx]
                let s2 = spans[idx + 1]
                guard let term = s1.terminator, term != "\n", term != "!", term != ";" else { continue }
                let w1 = s1.words
                let w2 = s2.words
                guard (2...8).contains(w1.count), w2.count > w1.count else { continue }
                if w1.contains(where: { numberWordSet.contains($0) || $0.first?.isNumber == true }) { continue }
                if w1.count <= 2, let first = w1.first, emphaticOpeners.contains(first) { continue }

                // Tier 1a: exact strict-prefix restart across `.`, `?`, or `,` (require >=3 words across `,`).
                let minPrefixLen = term == "," ? 3 : 2
                let isVerbatimPrefix = w1.count >= minPrefixLen && Array(w2.prefix(w1.count)) == w1
                if isVerbatimPrefix {
                    let tail = Array(w2.dropFirst(w1.count))
                    if let firstTail = tail.first, continuationBlockers.contains(firstTail) { continue }
                    if let lastTail = tail.last, trailingContrastBlockers.contains(lastTail) { continue }
                    if tail.count >= 2 && tail.suffix(2) == ["as", "well"] { continue }
                    dropRange = s1.range.lowerBound..<s2.range.lowerBound
                    shouldCapitalizeNext = term != "," || s1.range.lowerBound == text.startIndex
                    break
                }

                // Tier 1b: syntactically dangling clause before `.` or `?` followed by a restart sharing >=2 opening words.
                if (term == "." || term == "?"),
                    let lastW1 = w1.last, danglingEndWords.contains(lastW1),
                    w2.count >= 3,
                    Array(w1.prefix(2)) == Array(w2.prefix(2))
                {
                    let tail = Array(w2.dropFirst(2))
                    if let firstTail = tail.first, continuationBlockers.contains(firstTail) { continue }
                    dropRange = s1.range.lowerBound..<s2.range.lowerBound
                    shouldCapitalizeNext = true
                    break
                }
            }

            guard let drop = dropRange else { break }
            let prefix = String(text[..<drop.lowerBound])
            let suffix = String(text[drop.upperBound...])
            text = prefix + (shouldCapitalizeNext ? capitalizedFirst(suffix) : suffix)
        }
        return text
    }

    // MARK: - Filler words

    private static let like = regex(#"\blike\b"#)
    /// Words after which "like" is the verb or a comparison, not a filler: "feels like",
    /// "I like", "would like", "something like".
    private static let likeKeepers: Set<String> = [
        "feel", "feels", "felt", "feeling", "look", "looks", "looked", "looking", "sound", "sounds", "sounded",
        "sounding", "seem", "seems", "seemed", "taste", "tastes", "smell", "smells", "act", "acts", "acted",
        "behave", "behaves", "work", "works", "worked",
        "i", "you", "we", "they", "people", "don't", "doesn't", "didn't", "do", "does", "did", "would", "wouldn't",
        "i'd", "you'd", "we'd", "they'd", "he'd", "she'd", "will", "i'll", "you'll", "we'll", "they'll", "might",
        "really", "not", "never", "always", "also", "still", "who",
        "something", "anything", "nothing", "everything", "things", "stuff", "someone", "anyone", "everyone",
        "more", "much", "exactly", "kinda", "unlike",
    ]
    private static let likePointers: Set<String> = ["this", "that", "these", "those"]

    /// "that okay, the user is away": "okay" introducing what someone should understand.
    private static let quotedOkay = regex(
        #"(?<!\b(?:is|was|isn't|wasn't|if|whether|hope|all)\s)\bthat,?\s+okay(?:,\s+(?=\w)|\s+(?=(?:the|it|it's|they|there|there's|we|you|i|i'm|he|she|a|an|this|these|those)\b))"#)
    private static let trailingFiller = regex(#",?\s+(?:i mean|basically)(?=\s*(?:[.!?]|$))"#)
    /// "So" opening a sentence as a filler. Kept where it carries meaning: "So that…", "So far…",
    /// "So do I", "So what?".
    private static let openingSo = regex(
        #"(?:^\s*|(?<=[.!?] )|(?<=\n))so,?\s+(?!what\s*[?.!]|(?:that|far|long|much|many|be|do|does|did|is|are|was|were|am|can|could|will|would|should|have|has|had)\b)(?=\w)"#)
    private static let casual: [(NSRegularExpression, String)] = [
        (regex(#"\bgonna\b"#), "going to"), (regex(#"\bwanna\b"#), "want to"),
    ]

    /// Takes out words said to hold the floor: "that okay, …", a trailing "I mean" or
    /// "basically", and "So" opening a sentence. "Gonna" and "wanna" are written out.
    private static func fillerWords(_ input: String) -> String {
        var text = quotedOkay.stringByReplacingMatches(in: input, range: input.fullRange, withTemplate: "that ")
        text = trailingFiller.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "")
        text = openingSo.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: "")
        for (pattern, written) in casual {
            for match in pattern.matches(in: text, range: text.fullRange).reversed() {
                guard let range = Range(match.range, in: text) else { continue }
                text.replaceSubrange(range, with: text[range].first!.isUppercase ? capitalizedFirst(written) : written)
            }
        }
        return text
    }

    /// Drops "like" where it is a filler ("it should like be able to", "for like an hour") and
    /// keeps it where it means something: after the words in `likeKeepers`, before "to", before
    /// "this" or "that", before a name ("platforms like Netflix"), and at the end of a sentence
    /// ("what does it look like?").
    private static func fillerLike(_ input: String) -> String {
        var text = input
        var previousDropped = false
        var edits: [(Range<String.Index>, String)] = []
        let matches = like.matches(in: input, range: input.fullRange).compactMap { Range($0.range, in: input) }
        for range in matches {
            let before = input[..<range.lowerBound]
            let after = input[range.upperBound...]
            let leading = before.reversed().prefix(while: { $0 == " " || $0 == "," })
            let previous = before.dropLast(leading.count).reversed().prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" })
            let previousWord = String(previous.reversed()).lowercased().replacingOccurrences(of: "’", with: "'")
            let opensSentence = before.dropLast(leading.count).last.map { ".!?\n".contains($0) } ?? true
            let trailing = after.prefix(while: { $0 == " " || $0 == "," })
            let rest = after.dropFirst(trailing.count)
            let nextWord = String(rest.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" }))
            let endsSentence = rest.first.map { ".!?\n".contains($0) } ?? true

            // A "like" just dropped does not vouch for the next one: "like, like I had".
            let afterKeeper = likeKeepers.contains(previousWord) && !(previousDropped && previousWord == "like")
            let isName = nextWord.first?.isUppercase == true && nextWord != "I" && !nextWord.hasPrefix("I'")
                && !nextWord.hasPrefix("I’")
            let keep = endsSentence || afterKeeper || nextWord.lowercased() == "to"
                || (!opensSentence && (likePointers.contains(nextWord.lowercased()) || isName))
            previousDropped = !keep
            guard !keep else { continue }
            // ", like," leaves one comma; otherwise the comma that set the filler off goes with it.
            let commaBefore = leading.contains(",")
            let start = commaBefore ? range.lowerBound : input.index(range.lowerBound, offsetBy: -leading.count)
            let end = input.index(range.upperBound, offsetBy: trailing.count)
            edits.append((start..<end, commaBefore || leading.isEmpty ? "" : " "))
        }
        for (range, replacement) in edits.reversed() { text.replaceSubrange(range, with: replacement) }
        return text
    }

    // MARK: - Self-corrections, slash paths, articles, acronym consistency

    /// "sync and just update the, not sync, I mean just update the" -> "just update the",
    /// and "Keel, I mean Klee, is..." -> "Klee is..." (single-word immediate self-correction).
    private static let notIMean = regex(#"[,;:\s]*\bnot\s+([a-z]{3,20})[,;:\s]+i mean[,;:\s]+"#)
    /// Require NO comma after "I mean" so parenthetical filler ("It's fine, I mean, really,") is never mistaken for a correction.
    private static let wordIMeanWord = regex(#"\b([A-Za-z][A-Za-z0-9'-]{1,24}),\s+i mean\s+([A-Za-z][A-Za-z0-9'-]{1,24}),(?=\s)"#)

    private static func selfCorrections(_ input: String) -> String {
        var text = input
        while let match = notIMean.firstMatch(in: text, range: text.fullRange),
            let fullRange = Range(match.range, in: text),
            let retractedRange = Range(match.range(at: 1), in: text)
        {
            let retractedWord = text[retractedRange].lowercased()
            let before = text[..<fullRange.lowerBound]
            // Look back within the current clause (capped to 80 chars, stopping at sentence/clause boundaries
            // so "We use Docker for builds, and GitHub for reviews, not Docker, I mean Podman" never deletes GitHub!).
            let clauseStart = before.lastIndex(where: { ".!?\n;".contains($0) }).map { text.index(after: $0) } ?? text.startIndex
            let maxLookbackStart = text.index(fullRange.lowerBound, offsetBy: -80, limitedBy: clauseStart) ?? clauseStart
            let windowStart = max(clauseStart, maxLookbackStart)
            let window = text[windowStart..<fullRange.lowerBound]
            // Do not cross an independent ", and " clause.
            if window.lowercased().contains(", and ") { break }
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: retractedWord) + "\\b"
            if let backRegex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                let backMatch = backRegex.matches(in: String(window), range: NSRange(location: 0, length: window.utf16.count)).last
            {
                let cutOffset = backMatch.range.location
                let cutIndex = text.utf16.index(windowStart, offsetBy: cutOffset)
                // If the retracted word is directly preceded by "not " ("not slow, not slow, I mean"), include "not ".
                let prefixBeforeCut = text[windowStart..<cutIndex]
                if prefixBeforeCut.lowercased().hasSuffix("not ") {
                    let notStart = text.index(cutIndex, offsetBy: -4)
                    text.replaceSubrange(notStart..<fullRange.upperBound, with: "")
                } else {
                    text.replaceSubrange(cutIndex..<fullRange.upperBound, with: "")
                }
            } else {
                // Couldn't find the retracted word nearby; leave untouched to stay safe.
                break
            }
        }
        // Immediate single-word name/term correction: "Keel, I mean Klee, is..." -> "Klee is..."
        // Only fires when BOTH words are capitalized or phonetically/orthographically close,
        // and preserves `second`'s own capitalization unless at sentence start.
        for match in wordIMeanWord.matches(in: text, range: text.fullRange).reversed() {
            guard let fullRange = Range(match.range, in: text),
                let firstRange = Range(match.range(at: 1), in: text),
                let secondRange = Range(match.range(at: 2), in: text)
            else { continue }
            let first = String(text[firstRange])
            let second = String(text[secondRange])
            let nonCorrections: Set<String> = ["yeah", "yes", "no", "well", "okay", "ok", "so", "but", "and", "like", "actually", "honestly", "really", "seriously", "mostly", "privately"]
            if nonCorrections.contains(first.lowercased()) || nonCorrections.contains(second.lowercased()) { continue }
            let bothCapitalized = first.first?.isUppercase == true && second.first?.isUppercase == true
            let closeSpelling = Vocabulary.similarity(Array(first.lowercased().utf8), Array(second.lowercased().utf8)) >= 0.50
                || Vocabulary.soundKey(first) == Vocabulary.soundKey(second)
            guard bothCapitalized || closeSpelling else { continue }
            let atSentenceStart = fullRange.lowerBound == text.startIndex
                || text[..<fullRange.lowerBound].trimmingCharacters(in: .whitespaces).last.map { ".!?\n".contains($0) } == true
            let replacement = atSentenceStart ? capitalizedFirst(second) : second
            text.replaceSubrange(fullRange, with: replacement)
        }
        return iMeanSlotRepair(text)
    }

    /// Handles explicit "I mean ..." sentence and partial-phrase slot corrections:
    /// - "Is there season three in Chainsaw Man? In I mean season two in Chainsaw Man?" -> "Is there season two in Chainsaw Man?"
    /// - "Is there season three in Chainsaw Man? I mean season two." -> "Is there season two in Chainsaw Man?"
    /// - "Let's meet on Tuesday at 5. I mean Wednesday at 5." -> "Let's meet on Wednesday at 5."
    /// - "Send it to John. I mean Sarah." -> "Send it to Sarah."
    /// Leaves ordinary discourse "I mean" untouched ("It's fine, I mean, really, it's fine.", "The code is messy. I mean, we should refactor it.").
    private static let iMeanClauseRegex = regex(
        #"([.!?]\s+|,\s+)(?:([A-Za-z']{1,12})\s+)?\bi mean\b(,\s*|\s+)([^.!?\n]+[.!?]?)"#)
    private static let iMeanStumbleWords: Set<String> = [
        "in", "on", "at", "to", "for", "of", "the", "a", "an", "or", "no", "wait", "sorry", "well",
        "is", "are", "was", "were", "do", "did", "does", "can", "could", "i", "we", "you", "it",
    ]
    private static let iMeanStopWords: Set<String> = [
        "the", "a", "an", "in", "on", "at", "to", "for", "of", "with", "by", "from", "is", "are", "was", "were",
        "be", "been", "being", "it", "this", "that", "there", "here", "and", "or", "but", "if", "so", "as",
        "i", "you", "we", "they", "he", "she", "my", "your", "our", "their", "do", "does", "did", "can", "could",
        "will", "would", "should", "have", "has", "had",
    ]
    private static let weekdaySet: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
    private static let monthSet: Set<String> = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
    ]

    private static func iMeanSlotRepair(_ input: String) -> String {
        var text = input
        var passes = 0
        while passes < 4 {
            passes += 1
            var applied = false
            for match in iMeanClauseRegex.matches(in: text, range: text.fullRange) {
                guard let fullRange = Range(match.range, in: text),
                    let sepRange = Range(match.range(at: 1), in: text),
                    let afterCueRange = Range(match.range(at: 3), in: text),
                    let repRange = Range(match.range(at: 4), in: text)
                else { continue }

                let sep = String(text[sepRange])
                let isCommaSep = sep.first == ","
                let afterCue = String(text[afterCueRange])
                // Never treat parenthetical ", I mean, ..." as a slot correction.
                if isCommaSep && afterCue.contains(",") { continue }

                // Locate the immediately preceding sentence S1.
                let beforeSep = text[..<sepRange.lowerBound]
                let s1Start = beforeSep.lastIndex(where: { ".!?\n".contains($0) }).map { text.index(after: $0) } ?? text.startIndex
                let leadingSpaces = text[s1Start..<sepRange.lowerBound].prefix(while: { $0 == " " })
                let s1ContentStart = text.index(s1Start, offsetBy: leadingSpaces.count)
                let s1Body = String(text[s1ContentStart..<sepRange.lowerBound])
                // For mid-sentence ", I mean", never cross ", and " or interfere with "not X, I mean" clauses.
                if isCommaSep, s1Body.lowercased().contains(", and ") || s1Body.lowercased().contains(", not ") { continue }
                let tok1 = word.matches(in: s1Body, range: s1Body.fullRange).compactMap { Range($0.range, in: s1Body) }
                let w1 = tok1.map { s1Body[$0].lowercased().replacingOccurrences(of: "’", with: "'") }
                guard w1.count >= 2, w1.count <= 28 else { continue }

                // Optional 1-word stumble before "I mean" ("In I mean season two...") must be a short function word or in S1.
                if match.range(at: 2).location != NSNotFound, let stRange = Range(match.range(at: 2), in: text) {
                    let stumble = text[stRange].lowercased()
                    if !iMeanStumbleWords.contains(stumble) && !w1.contains(stumble) { continue }
                }

                let rawRep = String(text[repRange]).trimmingCharacters(in: .whitespaces)
                let repTerm: String = rawRep.last.map({ ".!?".contains($0) ? String($0) : "" }) ?? ""
                let repBody = repTerm.isEmpty ? rawRep : String(rawRep.dropLast()).trimmingCharacters(in: .whitespaces)
                let tokR = word.matches(in: repBody, range: repBody.fullRange).compactMap { Range($0.range, in: repBody) }
                let wR = tokR.map { repBody[$0].lowercased().replacingOccurrences(of: "’", with: "'") }
                guard (1...14).contains(wR.count) else { continue }

                let s1Term: String = isCommaSep ? "" : String(sep.prefix(1))
                let finalTerm: String = (s1Term == "?" || s1Term == "!") ? s1Term : (!repTerm.isEmpty ? repTerm : s1Term)

                var spliced: String?

                // Strategy 1: Full-sentence replacement (shares opening 2+ words OR >=50% content overlap at similar length).
                if wR.count >= 3, w1.count >= 3 {
                    let sameOpening = Array(wR.prefix(2)) == Array(w1.prefix(2))
                    let c1 = Set(w1.filter { !iMeanStopWords.contains($0) })
                    let cR = Set(wR.filter { !iMeanStopWords.contains($0) })
                    let sharedContent = c1.intersection(cR).count
                    let highOverlap = wR.count >= w1.count - 1 && c1.count >= 2 && Double(sharedContent) / Double(c1.count) >= 0.5
                    if (sameOpening || highOverlap) && w1 != wR {
                        spliced = capitalizedFirst(repBody) + finalTerm
                    }
                }

                // Strategy 2a: Shared left + right anchor splice inside S1
                // ("Is there [season three in Chainsaw Man]? In I mean [season two in Chainsaw Man]?").
                if spliced == nil, wR.count >= 2 {
                    var bestSpan: (Int, Int)?
                    var bestScore = 0
                    for i in 1..<w1.count where w1[i] == wR[0] {
                        for k in stride(from: min(wR.count - 1, w1.count - i - 1), through: 1, by: -1) {
                            let suffixR = Array(wR.suffix(k))
                            for j in (i + k + 1)...w1.count {
                                if Array(w1[(j - k)..<j]) == suffixR,
                                    abs((j - i) - wR.count) <= 2,
                                    Array(w1[i..<j]) != wR
                                {
                                    let score = k + 1
                                    if score > bestScore {
                                        bestScore = score
                                        bestSpan = (i, j)
                                    }
                                    break
                                }
                            }
                        }
                    }
                    if let (i, j) = bestSpan {
                        let beforeAnchor = String(s1Body[..<tok1[i].lowerBound])
                        let afterAnchor = String(s1Body[tok1[j - 1].upperBound...])
                        spliced = beforeAnchor + repBody + afterAnchor + finalTerm
                    }
                }

                // Strategy 2b: Shared right anchor (k >= 2 words, e.g. "Let's meet on Tuesday at 5. I mean Wednesday at 5.").
                if spliced == nil, wR.count >= 3 {
                    outer: for k in stride(from: wR.count - 1, through: 2, by: -1) {
                        let suffixR = Array(wR.suffix(k))
                        let leadLen = wR.count - k
                        for j in stride(from: w1.count, through: k + leadLen, by: -1) {
                            if Array(w1[(j - k)..<j]) == suffixR {
                                let startIdx = j - k - leadLen
                                if Array(w1[startIdx..<j]) != wR {
                                    let beforeAnchor = String(s1Body[..<tok1[startIdx].lowerBound])
                                    let afterAnchor = String(s1Body[tok1[j - 1].upperBound...])
                                    let repFixed = startIdx == 0 ? capitalizedFirst(repBody) : repBody
                                    spliced = beforeAnchor + repFixed + afterAnchor + finalTerm
                                    break outer
                                }
                            }
                        }
                    }
                }

                // Strategy 2c: Shared left content-word anchor ("Is there season three in Chainsaw Man? I mean season two.").
                if spliced == nil, (2...4).contains(wR.count),
                    wR[0].count >= 4, !iMeanStopWords.contains(wR[0])
                {
                    if let i = w1.indices.last(where: { $0 > 0 && w1[$0] == wR[0] && $0 + wR.count <= w1.count }),
                        Array(w1[i..<(i + wR.count)]) != wR
                    {
                        let beforeAnchor = String(s1Body[..<tok1[i].lowerBound])
                        let afterAnchor = String(s1Body[tok1[i + wR.count - 1].upperBound...])
                        spliced = beforeAnchor + repBody + afterAnchor + finalTerm
                    }
                }

                // Strategy 3: Same-category single-token tail replacement ("Meet me at 5. I mean 6.", "Send it to John. I mean Sarah.").
                if spliced == nil, wR.count == 1, let lastTok = tok1.last, let newTok = tokR.first {
                    let oldWord = String(s1Body[lastTok])
                    let newWord = String(repBody[newTok])
                    let oldLow = oldWord.lowercased()
                    let newLow = newWord.lowercased()
                    if oldLow != newLow {
                        let bothNumeric = (oldWord.allSatisfy(\.isNumber) || numberWordSet.contains(oldLow))
                            && (newWord.allSatisfy(\.isNumber) || numberWordSet.contains(newLow))
                        let bothProper = oldWord.first?.isUppercase == true && newWord.first?.isUppercase == true
                            && oldWord != "I" && newWord != "I"
                        let bothWeekday = weekdaySet.contains(oldLow) && weekdaySet.contains(newLow)
                        let bothMonth = monthSet.contains(oldLow) && monthSet.contains(newLow)
                        if bothNumeric || bothProper || bothWeekday || bothMonth {
                            let beforeLast = String(s1Body[..<lastTok.lowerBound])
                            let afterLast = String(s1Body[lastTok.upperBound...])
                            spliced = beforeLast + newWord + afterLast + finalTerm
                        }
                    }
                }

                if let spliced {
                    text.replaceSubrange(s1ContentStart..<fullRange.upperBound, with: spliced)
                    applied = true
                    break
                }
            }
            if !applied { break }
        }
        return text
    }

    // MARK: - Spoken email addresses

    private static let emailTLDs = "com|org|net|io|ai|app|dev|co|me|how|edu|gov|in|uk|so|gg|xyz|sh|tech|email|ca|de|fr|au"
    private static let webmailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com",
        "yahoo.com", "icloud.com", "me.com", "proton.me", "protonmail.com", "hey.com", "fastmail.com",
    ]
    private static let explicitEmailCueWords: Set<String> = [
        "email", "mail", "address", "cc", "bcc", "mailto", "contact",
    ]
    /// Never allow whitespace after a literal `.` in domains so two sentences
    /// ("Let's meet at five. So I can show you.", "We started at 9. In the morning...") can NEVER form an email!
    private static let spokenEmailRegex = regex(
        #"(?:^|(?<=[ \t(\["':,]))([A-Za-z0-9._+-]+(?:[ \t]+(?:(?:dot|underscore|dash|hyphen|plus)[ \t]+)?[A-Za-z0-9._+-]+){0,5})[ \t]+(at|@)[ \t]+([A-Za-z0-9-]+(?:(?:\.(?!\s)|[ \t]+\bdot\b[ \t]+)[A-Za-z0-9-]+)*(?:\.(?!\s)|[ \t]+\bdot\b[ \t]+)(?:"# + emailTLDs + #"))\b"#)
    private static let emailBoundaryWords: Set<String> = [
        "my", "your", "his", "her", "their", "our", "the", "a", "an", "is", "was", "are", "be", "am", "i", "i'm", "we", "we're", "you", "you're", "they", "they're",
        "email", "address", "mail", "to", "from", "for", "of", "on", "in", "at", "with", "by",
        "send", "sent", "contact", "reach", "use", "using", "try", "check", "checking", "add", "cc", "bcc",
        "reply", "and", "or", "it", "it's", "that", "this", "here", "me", "him", "them", "like",
        "find", "see", "visit", "read", "hosted", "available", "live", "docs", "documentation",
        "shop", "buy", "order", "browse", "look", "looking", "meet", "meeting", "work", "works", "working",
        "team", "office", "headquarters", "people", "folks", "everyone", "someone", "anyone", "stay", "go", "going", "come", "coming",
    ]

    /// Assembles spoken email addresses:
    /// "Raj.fps 2000 at gmail.com." -> "raj.fps2000@gmail.com"
    /// "My email is john dot doe at company dot io." -> "My email is john.doe@company.io."
    /// Does NOT turn ordinary prose ("I am at apple.com", "shop at amazon.com", "team at Linear dot app") into an email.
    private static func spokenEmails(_ input: String) -> String {
        var text = input
        for match in spokenEmailRegex.matches(in: text, range: text.fullRange).reversed() {
            guard let fullRange = Range(match.range, in: text),
                let localRange = Range(match.range(at: 1), in: text),
                let atRange = Range(match.range(at: 2), in: text),
                let domainRange = Range(match.range(at: 3), in: text)
            else { continue }

            let rawLocal = String(text[localRange])
            let rawParts = rawLocal.split(separator: " ").map(String.init)
            var keepFrom = rawParts.count
            var idx = rawParts.count - 1
            while idx >= 0 {
                let tok = rawParts[idx]
                let lower = tok.lowercased()
                let isJoiner = ["dot", "underscore", "dash", "hyphen", "plus"].contains(lower)
                if isJoiner {
                    if idx > 0 && !emailBoundaryWords.contains(rawParts[idx - 1].lowercased()) {
                        keepFrom = idx
                        idx -= 1
                        continue
                    }
                    break
                }
                if emailBoundaryWords.contains(lower) { break }
                if keepFrom < rawParts.count {
                    let nextIsJoiner = ["dot", "underscore", "dash", "hyphen", "plus"].contains(rawParts[keepFrom].lowercased())
                    let nextIsDigits = rawParts[keepFrom].allSatisfy(\.isNumber)
                    let curHasSep = tok.contains(".") || tok.contains("_") || tok.contains("-")
                    guard nextIsJoiner || nextIsDigits || curHasSep else { break }
                }
                keepFrom = idx
                idx -= 1
            }
            guard keepFrom < rawParts.count else { continue }

            let prefixWords = rawParts[..<keepFrom].joined(separator: " ")
            let localParts = Array(rawParts[keepFrom...])
            var local = ""
            var i = 0
            while i < localParts.count {
                let part = localParts[i]
                let lower = part.lowercased()
                switch lower {
                case "dot": local += "."
                case "underscore": local += "_"
                case "dash", "hyphen": local += "-"
                case "plus": local += "+"
                default:
                    let cleaned = (i < localParts.count - 1 && part.hasSuffix(".")) ? String(part.dropLast()) : part
                    local += cleaned.lowercased()
                }
                i += 1
            }
            guard !local.isEmpty, local.first != ".", local.last != ".", !local.contains("..") else { continue }

            // Replace ONLY `.` or standalone word `dot` as domain label separators (never inside `dotfiles` or `godot`!).
            let domain = String(text[domainRange])
                .replacingOccurrences(of: #"\s*\.\s*|\s+\bdot\b\s+"#, with: ".", options: [.regularExpression, .caseInsensitive])
                .lowercased()
            guard !domain.hasPrefix("."), !domain.hasSuffix("."), !domain.contains("..") else { continue }

            // Require clear email evidence when "at" (not "@") is used so prose like
            // "I am at apple.com", "meet Sarah at google.com", "shop at amazon.com" is NEVER turned into an email.
            let isExplicitAt = text[atRange] == "@"
            let hasLocalStructure = localParts.count > 1 || local.contains(".") || local.contains("_")
                || local.contains("-") || local.contains("+") || local.contains(where: \.isNumber)
            let isWebmail = webmailDomains.contains(domain)
            let isStandalone = prefixWords.isEmpty && fullRange.lowerBound == text.startIndex
                && text[fullRange.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ".!?, \n")).isEmpty
            // Look back up to 5 words for an explicit email cue ("email", "mail", "address", "cc", "bcc", "send ... to").
            let contextBefore = (text[..<fullRange.lowerBound] + " " + prefixWords)
                .split(whereSeparator: { !$0.isLetter })
                .suffix(5)
                .map { $0.lowercased() }
            let hasExplicitCue = contextBefore.contains(where: { explicitEmailCueWords.contains($0) })
            let isSingleLetterSendTo = local.count == 1 && local.first?.isLetter == true
                && contextBefore.contains("to")
                && (contextBefore.contains("send") || contextBefore.contains("write") || contextBefore.contains("reply"))
            guard isExplicitAt || hasLocalStructure || isWebmail || isStandalone || hasExplicitCue || isSingleLetterSendTo else { continue }

            let email = "\(local)@\(domain)"
            let replacement = prefixWords.isEmpty ? email : "\(prefixWords) \(email)"
            text.replaceSubrange(fullRange, with: replacement)
        }
        // If the entire dictation is just a standalone email address ("raj.fps2000@gmail.com."), drop the trailing period.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("."),
            !trimmed.contains(" "),
            trimmed.contains("@"),
            trimmed.filter({ $0 == "@" }).count == 1
        {
            text = String(trimmed.dropLast())
        }
        return text
    }

    // MARK: - Canonical split tech brand names

    private static let brandPatterns: [(NSRegularExpression, String)] = [
        (regex(#"\bopen[ \t]+ai\b(?!\s+(?:conference|conferences|session|sessions|meeting|meetings|event|events|tab|tabs|window|windows|file|files|doc|docs|panel|panels|models?)\b)"#), "OpenAI"),
        (regex(#"\bopen[ \t]+router\b(?!\s+(?:config|settings|page|tab|port|ports|admin)\b)"#), "OpenRouter"),
        (regex(#"\bgit[ \t]+hub\b"#), "GitHub"),
        (regex(#"\bgit[ \t]+lab\b"#), "GitLab"),
        (regex(#"\bchat[ \t]+gpt\b"#), "ChatGPT"),
        (regex(#"\btype[ \t]+script\b"#), "TypeScript"),
        (regex(#"\bjava[ \t]+script\b"#), "JavaScript"),
        (regex(#"\byou[ \t]+tube\b"#), "YouTube"),
        (regex(#"\bwhats[ \t]+app\b"#), "WhatsApp"),
        (regex(#"(?<!\b(?:i|we|they|he|she|it|is|was|are|were|been|being|get|gets|got)[ \t])\blinked[ \t]+in\b(?![ \t]+(?:the|a|an|this|that|my|our|your|his|her|their|to|with|from|here|there)\b)"#), "LinkedIn"),
        (regex(#"\bmac[ \t]+os\b"#), "macOS"),
        (regex(#"(?<!\b(?:a|very|super|really|pretty|more|too)[ \t])\bfast[ \t]+api\b"#), "FastAPI"),
        (regex(#"\bcloud[ \t]+flare\b"#), "Cloudflare"),
        (regex(#"\bpost[ \t]+hog\b"#), "PostHog"),
        (regex(#"\blang[ \t]+chain\b"#), "LangChain"),
        (regex(#"\btan[ \t]+stack\b"#), "TanStack"),
        (regex(#"\bsupa[ \t]+base\b"#), "Supabase"),
        (regex(#"\bnext[ \t]+js\b"#), "Next.js"),
        (regex(#"\bnode[ \t]+js\b"#), "Node.js"),
    ]

    private static func canonicalBrands(_ input: String) -> String {
        var text = input
        for (pattern, canonical) in brandPatterns {
            text = pattern.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: canonical)
        }
        return text
    }

    /// "the slash pricing page" -> "the /pricing page", "slash settings tab" -> "/settings tab",
    /// and spoken multi-segment file paths:
    /// "Test slash yap-helper test slash formatter test.swift" -> "Test/yap-helper test/formatter test.swift"
    /// "src slash components slash Button.tsx" -> "src/components/Button.tsx"
    private static let spokenSlash = regex(
        #"(?<!\b(?:to|will|would|should|can|could|must|we|they|you|i)[ \t])\bslash[ \t]+([A-Za-z][A-Za-z0-9_-]{1,24})(?=[ \t]+(?:page|route|endpoint|path|tab|screen|view|link|url|api|docs|settings|dashboard|landing)\b)"#)
    private static let spokenMultiSlash = regex(
        #"\b([A-Za-z0-9_.-]+(?:\s+[A-Za-z0-9_.-]+)?(?:\s+slash\s+[A-Za-z0-9_.-]+(?:\s+[A-Za-z0-9_.-]+)?){2,})\b"#)
    private static let spokenFileSlash = regex(
        #"\b([A-Za-z0-9_.-]+\s+slash\s+[A-Za-z0-9_.-]+(?:\s+[A-Za-z0-9_.-]+)?\.(?:swift|ts|tsx|js|jsx|mjs|cjs|py|rs|go|rb|java|kt|cpp|hpp|json|jsonl|yaml|yml|toml|md|mdx|sh|zsh|bash|css|scss|html|sql|plist|dmg|txt|csv|xml|vue|svelte|prisma|graphql|proto|lock))\b"#)
    private static let spokenDirSlash = regex(
        #"\b((?:src|app|apps|lib|bin|dist|docs|test|tests|scripts|native|sources|components|pages|api|config|utils|hooks|models|packages|web|server|client|public|assets|styles)\s+slash\s+[A-Za-z0-9_.-]+)\b"#)
    private static let slashWord = regex(#"\s+slash\s+"#)

    private static func slashPaths(_ input: String) -> String {
        var text = input
        let proseSlashBlockers: Set<String> = [
            "we", "to", "they", "you", "i", "will", "should", "can", "could", "must", "and", "or",
            "the", "a", "an", "of", "for", "with", "costs", "prices", "budgets", "rates", "fees", "taxes", "jobs",
        ]
        // 1) Multi-segment spoken paths (2+ "slash" words) and directory/file paths.
        for pattern in [spokenMultiSlash, spokenFileSlash, spokenDirSlash] {
            for match in pattern.matches(in: text, range: text.fullRange).reversed() {
                guard let whole = Range(match.range(at: 1), in: text) else { continue }
                let span = String(text[whole])
                let segs = span.components(separatedBy: " slash ")
                // Reject prose ("cut costs and slash prices and slash budgets") where segments contain prose verbs/conjunctions.
                let hasProseBlocker = segs.contains { seg in
                    seg.split(separator: " ").contains { proseSlashBlockers.contains($0.lowercased()) }
                }
                if hasProseBlocker { continue }
                let collapsed = slashWord.stringByReplacingMatches(in: span, range: span.fullRange, withTemplate: "/")
                text.replaceSubrange(whole, with: collapsed)
            }
        }
        // 2) Single leading route: "the slash pricing page" -> "the /pricing page".
        for match in spokenSlash.matches(in: text, range: text.fullRange).reversed() {
            guard let whole = Range(match.range, in: text), let slug = Range(match.range(at: 1), in: text) else { continue }
            text.replaceSubrange(whole, with: "/" + text[slug].lowercased())
        }
        return text
    }

    /// "a external" -> "an external", "a opt-in" -> "an opt-in". Skips words pronounced with /j/ or /w/ ("a user", "a USB"),
    /// and NEVER converts mid-sentence capital labels ("Track A and Track B", "Model A outperformed").
    private static let aBeforeVowel = regex(#"\b(a|A)[ \t]+([aeiouAEIOU][a-zA-Z-]{2,})\b"#, caseSensitive: true)
    private static let consonantSoundPrefixes = ["uni", "use", "usu", "uti", "uro", "eur", "one", "onc", "oui", "ubiq", "u-turn", "uturn"]
    private static let consonantSoundWords: Set<String> = ["ui", "ux", "url", "urls", "utc", "uuid", "usb", "uri", "udp", "uk"]
    private static let letterLabelBeforeA: Set<String> = [
        "vitamin", "grade", "plan", "type", "option", "part", "section", "group", "class", "level", "tier", "appendix", "model", "track",
    ]

    private static func indefiniteArticles(_ input: String) -> String {
        var text = input
        for match in aBeforeVowel.matches(in: input, range: input.fullRange).reversed() {
            guard let aRange = Range(match.range(at: 1), in: text),
                let nextRange = Range(match.range(at: 2), in: text)
            else { continue }
            let isUpperA = text[aRange] == "A"
            let beforeTrimmed = text[..<aRange.lowerBound].trimmingCharacters(in: .whitespaces)
            // Capital "A" is only an indefinite article at sentence start ("A external..." -> "An external..."),
            // never mid-sentence labels like "Track A and Track B" or "Model A outperformed".
            if isUpperA && !beforeTrimmed.isEmpty && !beforeTrimmed.last.map({ ".!?\n".contains($0) })! {
                continue
            }
            let prevWord = text[..<aRange.lowerBound].split(whereSeparator: { !$0.isLetter }).last.map { $0.lowercased() } ?? ""
            if letterLabelBeforeA.contains(prevWord) { continue }
            let nextLower = text[nextRange].lowercased()
            if consonantSoundWords.contains(nextLower) || consonantSoundPrefixes.contains(where: { nextLower.hasPrefix($0) }) {
                continue
            }
            let replacement = isUpperA ? "An" : "an"
            text.replaceSubrange(aRange, with: replacement)
        }
        return text
    }

    /// If a transcript mentions an uppercase acronym (3-6 letters, e.g. IMAI) and also a 1-edit
    /// near-miss uppercase acronym (e.g. IMI) that is not a common tech acronym, unify to the longer one.
    private static let acronymToken = regex(#"\b[A-Z]{3,6}\b"#, caseSensitive: true)
    private static let commonAcronyms: Set<String> = [
        "API", "APP", "ARN", "AWS", "CLI", "CPU", "CSS", "CSV", "DNS", "DOM", "ENV", "EOF", "FAQ", "FPS",
        "GCP", "GDP", "GDPR", "GIF", "GIT", "GPU", "GUI", "HTML", "HTTP", "HTTPS", "IDE", "IOS", "JPG", "JSON", "JWT",
        "K8S", "LLM", "LOG", "MAC", "MCP", "MD5", "MIME", "MVP", "NPM", "OTP", "PDF", "PHP", "PID", "PNG",
        "POC", "PR", "RAM", "REST", "RGB", "RSS", "SDK", "SEO", "SHA", "SLA", "SMS", "SQL", "SSH", "SSL",
        "SSO", "SVG", "TCP", "TLS", "TTL", "TXT", "UDP", "UI", "UID", "URI", "URL", "USB", "UTC", "UUID",
        "UX", "VIP", "VPN", "WAV", "XML", "YAML", "YML",
    ]

    private static func consistentAcronyms(_ input: String) -> String {
        let matches = acronymToken.matches(in: input, range: input.fullRange).compactMap { Range($0.range, in: input) }
        guard matches.count >= 2 else { return input }
        var seenOrder: [String] = []
        var counts: [String: Int] = [:]
        for r in matches {
            let tok = String(input[r])
            if counts[tok] == nil { seenOrder.append(tok) }
            counts[tok, default: 0] += 1
        }
        guard counts.count >= 2 else { return input }

        let lowerInput = input.lowercased()
        var remap: [String: String] = [:]
        for candidate in seenOrder where !commonAcronyms.contains(candidate) {
            for target in seenOrder where target != candidate && target.count > candidate.count && target.count <= candidate.count + 1 {
                // Never merge two acronyms explicitly contrasted ("X and Y", "X or Y", "X vs Y").
                let cL = candidate.lowercased(), tL = target.lowercased()
                if lowerInput.contains("\(cL) and \(tL)") || lowerInput.contains("\(tL) and \(cL)")
                    || lowerInput.contains("\(cL) or \(tL)") || lowerInput.contains("\(tL) or \(cL)")
                    || lowerInput.contains("\(cL) vs \(tL)") || lowerInput.contains("\(tL) vs \(cL)")
                {
                    continue
                }
                if isOneEditAway(candidate, target) && candidate.first == target.first {
                    remap[candidate] = target
                    break
                }
            }
        }
        guard !remap.isEmpty else { return input }
        var text = input
        for r in matches.reversed() {
            let tok = String(text[r])
            if let target = remap[tok] {
                text.replaceSubrange(r, with: target)
            }
        }
        return text
    }

    private static func isOneEditAway(_ shorter: String, _ longer: String) -> Bool {
        let a = Array(shorter), b = Array(longer)
        guard b.count == a.count + 1 else { return false }
        var i = 0, j = 0, diffs = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] {
                i += 1; j += 1
            } else {
                diffs += 1
                if diffs > 1 { return false }
                j += 1
            }
        }
        return true
    }

    // MARK: - Numbers

    private static let digitWords = [
        "zero": 0, "oh": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9,
    ]
    private static let teenWords = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let tensWords = [
        "twenty": 2, "thirty": 3, "forty": 4, "fifty": 5, "sixty": 6, "seventy": 7, "eighty": 8, "ninety": 9,
    ]
    private static let numberWord = regex(
        #"\b(?:zero|oh|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)\b"#)

    /// Numbers read out in pieces become digits: "seven two seven" → 727, "four oh four" → 404,
    /// "one twenty eight k" → 128k, "twenty twenty six" → 2026. Parakeet already writes ordinary
    /// numbers as digits; a single number word ("one of them") is left alone.
    private static func spokenNumbers(_ input: String) -> String {
        let matches = numberWord.matches(in: input, range: input.fullRange).compactMap { Range($0.range, in: input) }
        guard matches.count >= 2 else { return input }

        // Group number words separated only by a single space or hyphen.
        var runs: [[Range<String.Index>]] = []
        for range in matches {
            if let last = runs.last?.last, input[last.upperBound..<range.lowerBound] == " "
                || input[last.upperBound..<range.lowerBound] == "-"
            {
                runs[runs.count - 1].append(range)
            } else {
                runs.append([range])
            }
        }

        var text = input
        for run in runs.reversed() {
            var words = run.map { input[$0].lowercased() }
            var ranges = run
            // A leading "oh" is an interjection, not a zero.
            while words.first == "oh" {
                words.removeFirst()
                ranges.removeFirst()
            }
            guard let digits = digitString(words), let first = ranges.first, let last = ranges.last else { continue }
            var end = last.upperBound
            var replacement = digits
            // "one twenty eight k" → 128k
            if text[end...].hasPrefix(" k"), text[text.index(end, offsetBy: 2)...].first.map({ !$0.isLetter }) ?? true {
                replacement += "k"
                end = text.index(end, offsetBy: 2)
            }
            text.replaceSubrange(first.lowerBound..<end, with: replacement)
        }
        return text
    }

    /// Reads number words as a sequence of digit groups. Needs at least two groups, so a lone
    /// "seven" or "twenty eight" stays as written.
    private static func digitString(_ words: [String]) -> String? {
        var groups: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            if let digit = digitWords[word] {
                groups.append(String(digit))
            } else if let teen = teenWords[word] {
                groups.append(String(teen))
            } else if let tens = tensWords[word] {
                if index + 1 < words.count, let unit = digitWords[words[index + 1]], unit > 0, words[index + 1] != "oh" {
                    groups.append("\(tens)\(unit)")
                    index += 1
                } else {
                    groups.append("\(tens)0")
                }
            } else {
                return nil
            }
            index += 1
        }
        return groups.count >= 2 ? groups.joined() : nil
    }

    private static let cardinal =
        #"(?:(?:a|one|two|three|four|five|six|seven|eight|nine)\s+hundred(?:\s+(?:and\s+)?(?:(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?:[ -](?:one|two|three|four|five|six|seven|eight|nine))?|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|one|two|three|four|five|six|seven|eight|nine))?"#
        + #"|(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?:[ -](?:one|two|three|four|five|six|seven|eight|nine))?"#
        + #"|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|hundred)"#
    private static let units =
        #"(?:seconds?|minutes?|mins?|hours?|days?|weeks?|months?|years?|ms|kb|mb|gb|tb|px|percent|dollars?|bucks)"#
    /// A number of ten or more before a unit: "thirty-five minutes", "sixty four MB", "five hundred dollars".
    private static let measured = regex(#"\b("# + cardinal + #")([ -])("# + units + #")\b"#)

    /// Measurements are written in digits: "thirty-five minutes" → "35 minutes", "twenty
    /// dollars" → "$20", "five hundred dollars" → "$500", "hundred percent" → "100%".
    private static func quantities(_ input: String) -> String {
        var text = input
        for match in measured.matches(in: input, range: input.fullRange).reversed() {
            guard let whole = Range(match.range, in: text), let number = Range(match.range(at: 1), in: text),
                let unit = Range(match.range(at: 3), in: text), let value = cardinalValue(String(text[number]))
            else { continue }
            switch text[unit].lowercased() {
            case "percent": text.replaceSubrange(whole, with: "\(value)%")
            case "dollar", "dollars", "bucks": text.replaceSubrange(whole, with: "$\(value)")
            default: text.replaceSubrange(number, with: String(value))
            }
        }
        return text
    }

    private static func cardinalValue(_ words: String) -> Int? {
        let parts = words.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "-" })
            .map(String.init)
            .filter { $0 != "and" }
        guard !parts.isEmpty else { return nil }
        if let hIdx = parts.firstIndex(of: "hundred") {
            let mult: Int
            if hIdx == 0 {
                mult = 1
            } else if hIdx == 1 {
                if parts[0] == "a" { mult = 1 }
                else if let d = digitWords[parts[0]], d > 0 { mult = d }
                else { return nil }
            } else {
                return nil
            }
            var total = mult * 100
            let tail = Array(parts[(hIdx + 1)...])
            if !tail.isEmpty {
                guard let tailVal = smallCardinal(tail) else { return nil }
                total += tailVal
            }
            return total
        }
        return smallCardinal(parts)
    }

    private static func smallCardinal(_ parts: [String]) -> Int? {
        if parts.count == 2, let tens = tensWords[parts[0]], let unit = digitWords[parts[1]], unit > 0 {
            return tens * 10 + unit
        }
        guard parts.count == 1 else { return nil }
        return teenWords[parts[0]] ?? tensWords[parts[0]].map { $0 * 10 } ?? digitWords[parts[0]]
    }

    // MARK: - Lists

    private static let numberWords = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    ]
    private static let ordinalWords = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10,
    ]

    /// Clause-initial list markers as Parakeet writes them: "1. Milk", "Number two, eggs",
    /// "and three: bread", "One milk, two eggs", "First, we refactor", "Secondly, ...".
    /// A bare number word counts only when it is not a quantity ("one of", "two days").
    private static let listMarker = regex(
        #"(?:^|(?<=[.!?:;,] )|(?<=\n))(?:(?:and|then|or) )?"#
            + #"(?:(\d{1,2})[.)](?=\s)"#
            + #"|number (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten)\b[,.:]?"#
            + #"|(one|two|three|four|five|six|seven|eight|nine|ten)(?:[,.:]|\b(?!\s+"# + quantityWords + #"\b))(?=\s)"#
            + #"|(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)(?:ly)?\b,?)\s*"#)
    private static let quantityWords =
        #"(?:of|or|and|to|more|less|hundred|thousand|million|billion|times|percent|point|half"#
        + #"|seconds?|minutes?|hours?|days?|weeks?|months?|years?)"#
    private static let itemTail = regex(#"[\s,;:.]*(?:\b(?:and|or|then)\b)?[\s,;:.]*$"#)
    private static let sentenceEnd = regex(#"[.!?](?=\s|$)|\n\n"#)

    private struct Marker {
        let range: Range<String.Index>
        let value: Int
        let ordinal: Bool
    }

    /// Turns a spoken enumeration of two or more items into a numbered list.
    private static func list(_ text: String) -> String {
        let markers: [Marker] = listMarker.matches(in: text, range: text.fullRange).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            for group in 1...4 {
                guard let captured = Range(match.range(at: group), in: text) else { continue }
                let word = text[captured].lowercased()
                let value = Int(word) ?? numberWords[word] ?? ordinalWords[word]
                return value.map { Marker(range: range, value: $0, ordinal: group == 4) }
            }
            return nil
        }

        // The first run that counts 1, 2, 3… with the same kind of marker.
        var run: [Marker] = []
        for marker in markers {
            if marker.value == 1 {
                if run.count >= 2 { break }
                run = [marker]
            } else if let last = run.last, marker.value == last.value + 1, marker.ordinal == last.ordinal {
                run.append(marker)
            }
        }
        guard run.count >= 2 else { return text }

        var items: [String] = []
        for (index, marker) in run.enumerated() {
            let end = index + 1 < run.count ? run[index + 1].range.lowerBound : text.endIndex
            items.append(String(text[marker.range.upperBound..<end]))
        }
        // The last item runs to the end of its sentence; anything after is a new paragraph.
        var rest = ""
        if let last = items.last, let stop = sentenceEnd.firstMatch(in: last, range: last.fullRange),
            let stopRange = Range(stop.range, in: last)
        {
            rest = String(last[stopRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            items[items.count - 1] = String(last[..<stopRange.upperBound])
        }
        items = items.map { item in
            let trimmed = itemTail.stringByReplacingMatches(in: item, range: item.fullRange, withTemplate: "")
            return capitalizedFirst(trimmed.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard !items.contains(where: \.isEmpty) else { return text }

        var intro = String(text[..<run[0].range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = intro.last, ",;:.".contains(last) { intro.removeLast() }

        var lines = intro.isEmpty ? [] : [intro + ":"]
        lines += items.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return lines.joined(separator: "\n") + (rest.isEmpty ? "" : "\n\n" + rest)
    }

    // MARK: - Lists said naturally

    /// "Intro: a, b, c" within one sentence. Parakeet writes the colon when the speaker pauses
    /// before a list, which is what makes this safe to act on.
    private static let seriesSentence = regex(
        #"(?:^|(?<=[.!?] )|(?<=\n))([^\n:.!?]{2,200}): ([^\n.!?]+)([.!?]?)(?= |\n|$)"#)
    /// "three things", "2 options": the number of items the speaker announced.
    private static let announcedCount = regex(
        #"\b(\d{1,2}|two|three|four|five|six|seven|eight|nine|ten)\s+[a-z]+"#)
    private static let finalConjunction = regex(#"^(?:and|or) "#)
    /// Items that open like a clause mean the "list" is really a run-on sentence.
    private static let clauseStart = regex(
        #"^(?:then|so|but|because|which|that|we|i|you|they|he|she|it|this|there)\b"#)

    /// "I need three things from the store: milk, eggs and a loaf of bread." →
    /// "I need three things from the store:\n- Milk\n- Eggs\n- A loaf of bread".
    /// Needs three or more short items, or exactly as many as the intro announced.
    private static func spokenSeries(_ input: String) -> String {
        var text = input
        for match in seriesSentence.matches(in: input, range: input.fullRange).reversed() {
            guard let whole = Range(match.range, in: text), let introRange = Range(match.range(at: 1), in: text),
                let seriesRange = Range(match.range(at: 2), in: text)
            else { continue }
            let intro = String(text[introRange])
            guard let items = seriesItems(String(text[seriesRange]), announced: announcedItemCount(in: intro))
            else { continue }

            let bullets = items.map { "- " + capitalizedFirst($0) }.joined(separator: "\n")
            let after = text[whole.upperBound...].trimmingCharacters(in: .whitespaces)
            let replacement = intro + ":\n" + bullets + (after.isEmpty || after.hasPrefix("\n") ? "" : "\n\n")
            text.replaceSubrange(whole.lowerBound..<text.endIndex, with: replacement + after)
        }
        return text
    }

    private static func announcedItemCount(in intro: String) -> Int? {
        guard let match = announcedCount.firstMatch(in: intro, range: intro.fullRange),
            let range = Range(match.range(at: 1), in: intro)
        else { return nil }
        let word = intro[range].lowercased()
        return Int(word) ?? numberWords[word]
    }

    private static func seriesItems(_ series: String, announced: Int?) -> [String]? {
        var parts = series.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last else { return nil }
        // "…, and bread": the Oxford comma already separated the last item.
        parts[parts.count - 1] = finalConjunction.stringByReplacingMatches(
            in: last, range: last.fullRange, withTemplate: "")

        // "eggs and a loaf of bread" may be two items or one ("salt and pepper").
        var split = parts
        let tail = parts[parts.count - 1]
        if let range = tail.range(of: " and ", options: .backwards) ?? tail.range(of: " or ", options: .backwards) {
            split.removeLast()
            split += [String(tail[..<range.lowerBound]), String(tail[range.upperBound...])]
        }

        let candidates = split.count == parts.count ? [parts] : [split, parts]
        let chosen: [String]?
        if let announced {
            chosen = candidates.first { $0.count == announced && announced >= 2 }
        } else {
            chosen = candidates.first { $0.count >= 3 }
        }
        // An announced count is strong evidence, so it allows longer items.
        let maxWords = announced == nil ? 6 : 8
        guard let items = chosen,
            items.allSatisfy({ item in
                !item.isEmpty && item.split(separator: " ").count <= maxWords
                    && clauseStart.firstMatch(in: item, range: item.fullRange) == nil
            })
        else { return nil }
        return items
    }

    // MARK: - Tidy

    private static let tidyRules: [(NSRegularExpression, String)] = [
        (regex(#"[ \t]+"#), " "),
        (regex(#" *\n *"#), "\n"),
        (regex(#"\n{3,}"#), "\n\n"),
        (regex(#"(?m)^(?:[,;:]+|\.(?![A-Za-z_./])) *"#), ""),
        (regex(#" +([,;:!?]|\.(?![A-Za-z_]))"#), "$1"),
        (regex(#",(?: *,)+"#), ","),
        (regex(#"[,;:]([.!?])"#), "$1"),
        (regex(#"([.!?]),"#), "$1"),
        (regex(#"\?{2,}"#), "?"),
        (regex(#"!{2,}"#), "!"),
    ]

    /// Sentence starts that the edits above may have left lowercase (skips emails/filenames like `raj.fps2000@gmail.com` or `package.json`).
    private static let sentenceStart = regex(#"(?:^|[.!?] +|\n)(\p{Ll}+)(?=[\s,;!?']|\.(?![A-Za-z0-9_])|$)"#, caseSensitive: true)

    static func tidy(_ input: String) -> String {
        var text = input
        for (pattern, template) in tidyRules {
            text = pattern.stringByReplacingMatches(in: text, range: text.fullRange, withTemplate: template)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for match in sentenceStart.matches(in: text, range: text.fullRange).reversed() {
            guard let word = Range(match.range(at: 1), in: text) else { continue }
            text.replaceSubrange(word, with: capitalizedFirst(String(text[word])))
        }
        return text
    }

    // MARK: - Spoken code names & Markdown inline code

    private static let spokenDotfiles = regex(
        #"\bdot\s+(env\s+(?:local|example|prod|production|dev|development|test)|env(?:\.(?:local|example|prod|production|dev|development|test))?|gitignore|gitattributes|gitmodules|git|zshrc|bashrc|profile|npmrc|nvmrc|eslintrc(?:\.(?:json|js|cjs))?|prettierrc(?:\.(?:json|js))?|dockerignore|editorconfig|vscode|cursor|github|config|claude|DS_Store)\b"#)

    private static let spokenFileExtension = regex(
        #"\b([A-Za-z][A-Za-z0-9_-]{1,32})\s+dot\s+(swift|ts|tsx|js|jsx|mjs|cjs|py|rs|go|rb|java|kt|cpp|hpp|json|jsonl|yaml|yml|toml|md|mdx|sh|zsh|bash|css|scss|html|sql|plist|dmg|mlmodelc|mlpackage|gguf|wav|txt|csv|xml|vue|svelte|prisma|graphql|proto|lock)\b"#)

    /// Turns spoken dotfiles ("dot env", "dot gitignore", "dot env local") and filenames
    /// ("Transcriber dot swift", "package dot json") into real code filenames.
    private static func spokenCodeNames(_ input: String) -> String {
        var text = input
        for match in spokenDotfiles.matches(in: text, range: text.fullRange).reversed() {
            guard let whole = Range(match.range, in: text),
                let nameRange = Range(match.range(at: 1), in: text)
            else { continue }
            let rawName = String(text[nameRange])
            let normalizedName = rawName.replacingOccurrences(of: #"\s+"#, with: ".", options: .regularExpression)
            let cased = normalizedName.lowercased() == "ds_store" ? "DS_Store" : normalizedName.lowercased()
            text.replaceSubrange(whole, with: "." + cased)
        }
        for match in spokenFileExtension.matches(in: text, range: text.fullRange).reversed() {
            guard let whole = Range(match.range, in: text),
                let stemRange = Range(match.range(at: 1), in: text),
                let extRange = Range(match.range(at: 2), in: text)
            else { continue }
            let stem = String(text[stemRange])
            let ext = String(text[extRange]).lowercased()
            // Avoid collapsing ordinary English phrases like "a dot py" or "the dot json".
            guard !["a", "an", "the", "to", "in", "on", "of", "or", "is", "my", "this", "that"].contains(stem.lowercased())
            else { continue }
            text.replaceSubrange(whole, with: "\(stem).\(ext)")
        }
        return text
    }

    private static let codeFileRegex = regex(
        #"^[A-Za-z0-9_~./-]+\.(?:swift|ts|tsx|js|jsx|mjs|cjs|py|rs|go|rb|java|kt|c|h|cpp|hpp|cs|php|json|jsonl|yaml|yml|toml|md|mdx|sh|zsh|bash|css|scss|html|sql|env|local|lock|plist|dmg|pkg|mlmodelc|mlpackage|pt|gguf|wav|txt|csv|xml|vue|svelte|astro|prisma|graphql|proto|tf|gradle|xcodeproj|pbxproj)$"#)
    private static let dotfileRegex = regex(
        #"^\.(?:env(?:\.[A-Za-z0-9_-]+)?|git(?:ignore|attributes|modules)?|zshrc|bashrc|zprofile|profile|npmrc|nvmrc|eslintrc(?:\.[A-Za-z0-9_-]+)?|prettierrc(?:\.[A-Za-z0-9_-]+)?|dockerignore|editorconfig|vscode|cursor|github|config|claude|DS_Store|swift|ts|tsx|js|jsx|py|json|md|yml|yaml|toml|sh)$"#)
    private static let specialCodeFiles: Set<String> = [
        "Dockerfile", "Makefile", "Procfile", "Gemfile", "Podfile", "Cartfile", "Brewfile", "Package.swift",
    ]
    private static let snakeCaseRegex = regex(#"^[a-z][a-z0-9]*(?:_[a-z0-9]+)+$"#, caseSensitive: true)
    private static let screamingConstRegex = regex(#"^[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+$"#, caseSensitive: true)
    private static let lowerCamelCaseRegex = regex(#"^[a-z]{2,}[A-Z][A-Za-z0-9]*$"#, caseSensitive: true)
    private static let memberAccessRegex = regex(#"^[A-Za-z_][A-Za-z0-9_]*\.[a-z_][A-Za-z0-9_]*(?:\(\))?$"#, caseSensitive: true)
    private static let funcCallRegex = regex(#"^[A-Za-z_][A-Za-z0-9_]*\(\)$"#, caseSensitive: true)
    private static let slashRouteRegex = regex(#"^(?:~/[A-Za-z0-9_./-]+|/[a-z][a-z0-9_-]*(?:/[A-Za-z0-9_.:-]+)*)$"#, caseSensitive: true)
    private static let cliFlagRegex = regex(#"^--[a-z][a-z0-9-]{1,}$"#, caseSensitive: true)

    /// Brand/product names with lowercase-start camelCase that must stay plain text, never backticked.
    private static let camelCaseBrands: Set<String> = [
        "iphone", "ipad", "imac", "icloud", "imessage", "ipod", "itunes",
        "macos", "ios", "watchos", "tvos", "visionos", "ipados",
        "ebay", "xai", "trpc", "grpc", "phash", "npm", "pnpm", "vite",
    ]
    /// Common web TLDs so domain names (`fal.ai`, `linear.app`, `bot.dev`, `raj.how`) are never mistaken for `Type.member`.
    private static let domainTLDs: Set<String> = [
        "com", "org", "net", "io", "ai", "app", "dev", "co", "me", "how", "so", "gg", "sh", "xyz", "edu", "gov", "uk", "in",
    ]

    /// Wraps unambiguous code tokens (file names, dotfiles, `snake_case`, `camelCase`, `ALL_CAPS_VARS`,
    /// `Type.method`, `/routes`, `--flags`, and backticked tokens from screen context) in Markdown backticks.
    /// Designed for developer & Markdown-native apps (T3 Code, Cursor, VS Code, Terminal, Slack, Linear, etc.).
    static func formatInlineCode(_ input: String, screenCodeTokens: Set<String> = []) -> String {
        guard !input.isEmpty else { return input }
        // Process per line so paragraph breaks stay untouched.
        return input
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { formatInlineCodeLine(String($0), screenCodeTokens: screenCodeTokens) }
            .joined(separator: "\n")
    }

    private static func formatInlineCodeLine(_ line: String, screenCodeTokens: Set<String>) -> String {
        guard !line.isEmpty else { return line }
        // Never touch content already inside backticks: split on existing `...` spans.
        let segments = splitPreservingBackticks(line)
        var out = ""
        for (text, isCode) in segments {
            if isCode {
                out += text
                continue
            }
            var segment = text
            // 1) Wrap multi-word screen-backticked commands/phrases first (e.g., `yap logs`, `npm run build`).
            let multiWordScreen = screenCodeTokens.filter { $0.contains(" ") }.sorted { $0.count > $1.count }
            for phrase in multiWordScreen {
                let pattern = #"(?<![`\w])"# + NSRegularExpression.escapedPattern(for: phrase) + #"(?![`\w])"#
                if let rx = try? NSRegularExpression(pattern: pattern, options: []) {
                    segment = rx.stringByReplacingMatches(in: segment, range: segment.fullRange, withTemplate: "`$0`")
                }
            }
            // Re-split so newly wrapped phrases aren't double-wrapped during single-token pass.
            for (sub, alreadyCode) in splitPreservingBackticks(segment) {
                if alreadyCode {
                    out += sub
                } else {
                    out += wrapSingleCodeTokens(sub, screenCodeTokens: screenCodeTokens)
                }
            }
        }
        return out
    }

    private static func splitPreservingBackticks(_ line: String) -> [(String, Bool)] {
        var result: [(String, Bool)] = []
        var cur = ""
        var inCode = false
        for ch in line {
            if ch == "`" {
                if inCode {
                    cur.append(ch)
                    result.append((cur, true))
                    cur = ""
                    inCode = false
                } else {
                    if !cur.isEmpty { result.append((cur, false)) }
                    cur = "`"
                    inCode = true
                }
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty {
            // Unclosed backtick stays as-is.
            result.append((cur, false))
        }
        return result
    }

    private static func wrapSingleCodeTokens(_ text: String, screenCodeTokens: Set<String>) -> String {
        // Split while preserving exact whitespace separators.
        let parts = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == " " || $0 == "\t" })
        // Rebuild preserving exact spacing.
        var result = ""
        var idx = text.startIndex
        for rawPart in parts {
            let token = String(rawPart)
            if !token.isEmpty {
                result += wrapTokenIfCode(token, screenCodeTokens: screenCodeTokens)
                idx = text.index(idx, offsetBy: token.count)
            }
            if idx < text.endIndex {
                result.append(text[idx])
                idx = text.index(after: idx)
            }
        }
        return result
    }

    private static func wrapTokenIfCode(_ token: String, screenCodeTokens: Set<String>) -> String {
        // Peel outer delimiters like quotes/parens/trailing punctuation so they stay outside backticks.
        var lead = ""
        var core = token
        var trail = ""
        while let first = core.first, "(\"'[".contains(first) {
            lead.append(first)
            core.removeFirst()
        }
        while let last = core.last, ".,!?;:)\"']".contains(last) {
            // Keep `()` at the end of a function call like `clean()` inside the backticks!
            if last == ")" && core.hasSuffix("()") { break }
            trail = String(last) + trail
            core.removeLast()
        }
        guard !core.isEmpty, !core.contains("`") else { return token }
        // Never wrap URLs (`https://...`) or email addresses (`r@raj.how`).
        if core.contains("://") || core.contains("@") { return token }

        if isInlineCodeToken(core, screenCodeTokens: screenCodeTokens) {
            return "\(lead)`\(core)`\(trail)"
        }
        return token
    }

    /// Known code receivers/modules so `Formatter.format` or `console.log` get backticked
    /// without falsely backticking email prefixes (`Raj.fps`) or missing spaces after a period.
    private static let codeMemberReceivers: Set<String> = [
        "formatter", "dictation", "vocabulary", "disfluencycleaner", "screencontext", "editlearner",
        "transcriber", "recorder", "inserter", "config", "history", "string", "array", "dictionary",
        "set", "url", "date", "data", "filemanager", "nsworkspace", "userdefaults", "dispatchqueue",
        "task", "json", "math", "object", "promise", "react", "console", "process", "window",
        "document", "self", "this", "super", "os", "sys", "fs", "path", "np", "torch", "nn", "ct",
        "pd", "plt", "re", "http", "https", "req", "res", "ctx", "db", "api", "env",
    ]
    private static let multiDotCodeRegex = regex(#"^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*){2,}(?:\(\))?$"#, caseSensitive: true)

    /// Brand/framework names ending in `.js` that are prose brands, not code files to backtick.
    private static let jsFrameworkBrands: Set<String> = [
        "next.js", "node.js", "vue.js", "nuxt.js", "react.js", "three.js", "express.js", "nest.js", "bun.js", "deno.js",
    ]

    private static func isInlineCodeToken(_ core: String, screenCodeTokens: Set<String>) -> Bool {
        if jsFrameworkBrands.contains(core.lowercased()) { return false }
        if specialCodeFiles.contains(core) { return true }
        if screenCodeTokens.contains(core) { return true }
        let range = core.fullRange
        if dotfileRegex.firstMatch(in: core, range: range) != nil { return true }
        if codeFileRegex.firstMatch(in: core, range: range) != nil { return true }
        if snakeCaseRegex.firstMatch(in: core, range: range) != nil { return true }
        if screamingConstRegex.firstMatch(in: core, range: range) != nil { return true }
        if lowerCamelCaseRegex.firstMatch(in: core, range: range) != nil,
            !camelCaseBrands.contains(core.lowercased())
        {
            return true
        }
        if funcCallRegex.firstMatch(in: core, range: range) != nil { return true }
        if multiDotCodeRegex.firstMatch(in: core, range: range) != nil {
            let parts = core.split(separator: ".")
            // Reject abbreviations with single-letter segments ("U.S.A.", "e.g.", "i.e.").
            if parts.allSatisfy({ $0.count >= 2 }), let last = parts.last, !domainTLDs.contains(last.lowercased()) {
                return true
            }
        }
        if memberAccessRegex.firstMatch(in: core, range: range) != nil {
            let parts = core.split(separator: ".")
            if parts.count == 2, !domainTLDs.contains(parts[1].lowercased()) {
                let lhs = String(parts[0])
                let rhs = String(parts[1])
                let hasCall = rhs.hasSuffix("()")
                let hasCodeCase = lhs.contains("_") || rhs.contains("_")
                    || (lhs.first?.isLowercase == true && lhs.dropFirst().contains(where: \.isUppercase))
                    || (rhs.first?.isLowercase == true && rhs.dropFirst().contains(where: \.isUppercase))
                if hasCall || hasCodeCase || codeMemberReceivers.contains(lhs.lowercased()) {
                    return true
                }
            }
        }
        if slashRouteRegex.firstMatch(in: core, range: range) != nil { return true }
        if cliFlagRegex.firstMatch(in: core, range: range) != nil { return true }
        return false
    }

    // MARK: - Helpers

    private static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static func regex(_ pattern: String, caseSensitive: Bool = false) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive])
    }
}

extension String {
    fileprivate var fullRange: NSRange { NSRange(startIndex..., in: self) }
}
