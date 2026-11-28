import CoreML
import Foundation

/// Native Core ML runner for Yap's 65M DistilBERT formatting tagger:
/// - Prefers `yap-formatter-65m-coreml/YapFormatter.mlmodelc` (3-head joint tagger:
///   action [keep/delete], boundary [comma/period/question/paragraph], and spoken quotes).
/// - Falls back to `fdt-disfluency-66m-v5-coreml/FDTDisfluency.mlmodelc` (deletion-only).
/// Runs in ~10-20 ms on Apple Silicon with closed-set token tags only (zero hallucination possible).
final class DisfluencyCleaner: @unchecked Sendable {
    static let jointDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FluidAudio/Models/yap-formatter-65m-coreml", isDirectory: true)
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FluidAudio/Models/fdt-disfluency-66m-v5-coreml", isDirectory: true)

    static let shared = DisfluencyCleaner()

    private let lock = NSLock()
    private var model: MLModel?
    private var isJointModel = false
    private var vocab: [String: Int32] = [:]
    private var clsID: Int32 = 101
    private var sepID: Int32 = 102
    private var unkID: Int32 = 100
    private var loaded = false

    private let maxLength = 512

    // Conservative thresholds tuned on dev to eliminate false breaks / stray quotes while fixing walls of text & run-ons.
    var deleteProbThreshold: Float = 0.72
    var paragraphMinTotalWords = 58
    var paragraphMinWordsPerBlock = 20
    var paragraphMinTailWords = 16
    var paragraphProbThreshold: Float = 0.28
    var paragraphNoPunctProbThreshold: Float = 0.68
    var sentenceInsertProbThreshold: Float = 0.88
    var quoteSingleProbThreshold: Float = 0.82
    var quoteSpanProbThreshold: Float = 0.80
    var editProbThreshold: Float = 0.78

    private static let singleQuoteTriggers: Set<String> = [
        "say", "says", "said", "saying", "ask", "asks", "asked", "asking",
        "reply", "replies", "replied", "replying", "type", "types", "typed", "typing",
        "message", "messages", "messaged", "messaging", "write", "writes", "wrote", "writing",
        "click", "clicks", "clicked", "clicking", "select", "selects", "selected", "selecting",
        "labeled", "labelled", "called", "reads", "shows", "showing", "anything", "noting",
        "word", "button", "option", "tab", "status", "or",
    ]

    private static let nonTerminalWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "so", "that", "which", "who", "when", "where", "while",
        "of", "to", "in", "on", "at", "for", "from", "with", "about", "into", "through", "over", "after",
        "before", "between", "under", "as", "by", "is", "are", "was", "were", "be", "been", "have", "has",
        "had", "do", "does", "did", "can", "could", "will", "would", "should", "may", "might", "must",
        "my", "your", "our", "their", "his", "her", "its", "this", "these", "those", "very", "just",
    ]

    var isAvailable: Bool {
        hasJointModel || hasFDTModel
    }

    private var hasJointModel: Bool {
        let dir = Self.jointDirectory
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("YapFormatter.mlmodelc").path)
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent("vocab.txt").path)
    }

    private var hasFDTModel: Bool {
        let dir = Self.defaultDirectory
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("FDTDisfluency.mlmodelc").path)
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent("vocab.txt").path)
    }

    func warmUp() {
        _ = ensureLoaded()
    }

    /// Runs neural disfluency + boundary/paragraph/quote formatting on `text`.
    /// Falls back to `text` unchanged if no model is installed or inference fails.
    func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, ensureLoaded(), let model else { return text }

        if trimmed.contains("\n") {
            return trimmed
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line -> String in
                    let s = String(line)
                    return s.trimmingCharacters(in: .whitespaces).isEmpty ? s : cleanLine(s, model: model)
                }
                .joined(separator: "\n")
        }
        return cleanLine(trimmed, model: model)
    }

    private struct WordPrediction {
        var action: Int = 0
        var deleteProb: Float = 0
        var boundaryClass: Int = 0
        var boundaryProb: Float = 0
        var paraProb: Float = 0
        var quoteClass: Int = 0
        var quoteProb: Float = 0
        /// Optional 4th head (v3): 0=NONE, 1=MERGE_NEXT, 2=INSERT_THE_BEFORE, 3=INSERT_A_BEFORE, 4=INSERT_FOR_BEFORE
        var editClass: Int = 0
        var editProb: Float = 0
    }

    private struct KeptToken {
        var text: String
        var pred: WordPrediction
    }

    private func cleanLine(_ line: String, model: MLModel) -> String {
        let words = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard words.count >= 2 else { return line }

        // Chunk long transcripts (>~280 words) with overlap so we never silently stop past 512 tokens.
        let chunkWords = 280
        let overlapWords = 32
        var preds = [WordPrediction](repeating: WordPrediction(), count: words.count)

        var start = 0
        while start < words.count {
            let end = min(words.count, start + chunkWords)
            let slice = Array(words[start..<end])
            let slicePreds = predictChunk(slice, model: model)
            let commitFrom = start == 0 ? 0 : overlapWords / 2
            let commitTo = end == words.count ? slice.count : max(commitFrom, slice.count - overlapWords / 2)
            for i in commitFrom..<commitTo {
                preds[start + i] = slicePreds[i]
            }
            if end == words.count { break }
            start = end - overlapWords
        }

        // Guard against over-deletions: require confident delete probability for joint model,
        // and never break fixed 2-word pairs ("kind of", "sort of", "I mean", "you know") in half.
        for i in 0..<words.count where preds[i].action == 1 {
            if isJointModel && preds[i].deleteProb < deleteProbThreshold {
                preds[i].action = 0
                continue
            }
            let cur = words[i].lowercased().trimmingCharacters(in: .punctuationCharacters)
            if i > 0 {
                let prev = words[i - 1].lowercased().trimmingCharacters(in: .punctuationCharacters)
                if cur == "of" && (prev == "kind" || prev == "sort") {
                    preds[i].action = 0
                    continue
                }
            }
            if i + 1 < words.count {
                let next = words[i + 1].lowercased().trimmingCharacters(in: .punctuationCharacters)
                if (cur == "kind" || cur == "sort") && next == "of" {
                    preds[i].action = 0
                    continue
                }
                // "I mean" / "you know": delete BOTH words together or keep BOTH (never leave "Mean, ...").
                if (cur == "i" && next == "mean") || (cur == "you" && next == "know") {
                    if preds[i + 1].action == 1 || preds[i + 1].deleteProb >= 0.35 {
                        preds[i + 1].action = 1
                    } else {
                        preds[i].action = 0
                    }
                    continue
                }
            }
        }
        // Second pass: never delete "mean" after kept "I", or "know" after kept "you".
        for i in 1..<words.count where preds[i].action == 1 {
            let prev = words[i - 1].lowercased().trimmingCharacters(in: .punctuationCharacters)
            let cur = words[i].lowercased().trimmingCharacters(in: .punctuationCharacters)
            if ((prev == "i" && cur == "mean") || (prev == "you" && cur == "know")) && preds[i - 1].action != 1 {
                preds[i].action = 0
            }
        }

        // 1) Filter kept words and apply action head (KEEP / DELETE / STRIP_COMMA / CAPITALIZE).
        var kept: [KeptToken] = []
        kept.reserveCapacity(words.count)
        for (i, rawWord) in words.enumerated() {
            let p = preds[i]
            switch p.action {
            case 1:
                continue
            case 2:
                var w = rawWord
                while w.last == "," { w.removeLast() }
                if !w.isEmpty { kept.append(KeptToken(text: w, pred: p)) }
            case 3:
                if let first = rawWord.first {
                    kept.append(KeptToken(text: first.uppercased() + rawWord.dropFirst(), pred: p))
                }
            default:
                kept.append(KeptToken(text: rawWord, pred: p))
            }
        }
        guard !kept.isEmpty else { return line }

        // 2) If running the joint model, apply optional closed edits, balanced quotes,
        //    missing periods, and global DP paragraph segmentation.
        if isJointModel {
            applyClosedEdits(&kept)
            applyQuotes(&kept)
            return reconstructWithBoundaries(kept)
        }

        var result = kept.map(\.text).joined(separator: " ")
        result = result.replacingOccurrences(of: #" +([,.;:!?])"#, with: "$1", options: .regularExpression)
        return result
    }

    private func applyClosedEdits(_ kept: inout [KeptToken]) {
        // High-precision compound merge only ("team work" -> "teamwork"):
        // require the merged word to exist in the English dictionary so non-words ("thatthing")
        // are impossible. Article/preposition insertion (classes 2..4) hurt spoken gold WER and is disabled.
        guard kept.contains(where: { $0.pred.editClass == 1 && $0.pred.editProb >= editProbThreshold }) else { return }
        var out: [KeptToken] = []
        out.reserveCapacity(kept.count)
        var i = 0
        while i < kept.count {
            let cur = kept[i]
            if cur.pred.editClass == 1,
                cur.pred.editProb >= editProbThreshold,
                i + 1 < kept.count,
                cur.text.allSatisfy(\.isLetter),
                let nextFirst = kept[i + 1].text.first, nextFirst.isLowercase
            {
                let nextBare = kept[i + 1].text.trimmingCharacters(in: .punctuationCharacters)
                let mergedBare = (cur.text + nextBare).lowercased()
                if nextBare.allSatisfy(\.isLetter), Vocabulary.isEveryday(mergedBare) {
                    var merged = kept[i + 1]
                    merged.text = cur.text + kept[i + 1].text
                    out.append(merged)
                    i += 2
                    continue
                }
            }
            out.append(cur)
            i += 1
        }
        kept = out
    }

    private func applyQuotes(_ kept: inout [KeptToken]) {
        // Never double-quote text that already contains quotation marks.
        guard !kept.contains(where: { $0.text.contains("\"") }) else { return }

        var i = 0
        while i < kept.count {
            let p = kept[i].pred
            if p.quoteClass == 3 && p.quoteProb >= quoteSingleProbThreshold {
                let prevBare = i > 0 ? kept[i - 1].text.lowercased().trimmingCharacters(in: .punctuationCharacters) : ""
                let nextBare = i + 1 < kept.count ? kept[i + 1].text.lowercased().trimmingCharacters(in: .punctuationCharacters) : ""
                if Self.singleQuoteTriggers.contains(prevBare) || nextBare == "mode" || nextBare == "button" {
                    kept[i].text = wrapSingleQuote(kept[i].text)
                }
                i += 1
            } else if p.quoteClass == 1 && p.quoteProb >= quoteSpanProbThreshold {
                // Find balanced closing quote within 1..18 words.
                let searchEnd = min(kept.count - 1, i + 18)
                var closeIdx: Int?
                if i + 1 <= searchEnd {
                    for j in (i + 1)...searchEnd {
                        if kept[j].pred.quoteClass == 2 && kept[j].pred.quoteProb >= quoteSpanProbThreshold {
                            closeIdx = j
                            break
                        }
                        if kept[j].pred.quoteClass == 1 { break }
                    }
                }
                if let end = closeIdx {
                    kept[i].text = "\"" + kept[i].text
                    kept[end].text = appendClosingQuote(kept[end].text)
                    i = end + 1
                } else {
                    i += 1
                }
            } else {
                i += 1
            }
        }
    }

    private func wrapSingleQuote(_ token: String) -> String {
        var core = token
        var trailing = ""
        while let last = core.last, ".,!?;:".contains(last) {
            trailing = String(last) + trailing
            core.removeLast()
        }
        guard !core.isEmpty else { return token }
        return "\"\(core)\"\(trailing)"
    }

    private func appendClosingQuote(_ token: String) -> String {
        var core = token
        var trailing = ""
        while let last = core.last, ",;:".contains(last) {
            trailing = String(last) + trailing
            core.removeLast()
        }
        guard !core.isEmpty else { return token }
        return "\(core)\"\(trailing)"
    }

    /// Global dynamic-programming paragraph boundary decoder:
    /// Scores all candidate sentence ends (and high-confidence run-on boundaries) jointly with
    /// the model's paragraph probability + a soft block-length prior, choosing the globally optimal
    /// sequence of paragraph breaks (including 0 breaks for short/cohesive notes).
    private func chooseParagraphBreaks(_ kept: [KeptToken]) -> Set<Int> {
        let total = kept.count
        guard total >= paragraphMinTotalWords else { return [] }

        // Collect candidate break indices (word index i means break AFTER kept[i]).
        struct Candidate {
            let index: Int
            let bonus: Double
        }
        var candidates: [Candidate] = []
        for i in 0..<(total - 1) {
            let wordsBefore = i + 1
            let wordsAfter = total - 1 - i
            guard wordsBefore >= paragraphMinWordsPerBlock, wordsAfter >= paragraphMinTailWords else { continue }
            let token = kept[i].text
            let pred = kept[i].pred
            let hasTerminal = token.last.map { ".!?".contains($0) } ?? false
            let bare = token.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if Self.nonTerminalWords.contains(bare) { continue }
            let minP = hasTerminal ? paragraphProbThreshold : paragraphNoPunctProbThreshold
            guard pred.paraProb >= minP else { continue }
            // Log-odds evidence from the neural paragraph head, slightly favoring real sentence ends.
            let p = Double(min(max(pred.paraProb, 1e-4), 1 - 1e-4))
            let logOdds = log(p / (1.0 - p)) + (hasTerminal ? 0.85 : -0.45)
            candidates.append(Candidate(index: i, bonus: logOdds))
        }
        guard !candidates.isEmpty else { return [] }

        // Soft length prior for a paragraph block of `len` words.
        // Prefers ~35-85 word blocks, gently allows 16-35w intro/outro blocks when logOdds is strong,
        // and penalizes giant >105w walls of text so long notes reliably split at the best boundary.
        func blockScore(_ len: Int) -> Double {
            if len < paragraphMinWordsPerBlock { return -1e9 }
            if len < 26 { return -1.1 * Double(26 - len) / 10.0 }
            if len <= 85 { return 0.0 }
            // Gently increasing wall-of-text penalty past 85 words.
            let excess = Double(len - 85)
            return -(excess * excess) / 1600.0
        }

        // DP over candidate positions: nodes are start=-1, candidates[0..m-1], end=total-1.
        // `dp[k]` = best score ending a paragraph at candidate k.
        let m = candidates.count
        let breakCost = 1.45  // parsimony penalty calibrated for v3.1's sharper paragraph logits
        var dp = [Double](repeating: -1e9, count: m)
        var prev = [Int](repeating: -1, count: m)

        for k in 0..<m {
            let idx = candidates[k].index
            // Option 1: first break in the note at candidate k
            let firstLen = idx + 1
            dp[k] = blockScore(firstLen) + candidates[k].bonus - breakCost
            prev[k] = -1
            // Option 2: previous break at j < k
            for j in 0..<k {
                let blockLen = idx - candidates[j].index
                if blockLen < paragraphMinWordsPerBlock { continue }
                let score = dp[j] + blockScore(blockLen) + candidates[k].bonus - breakCost
                if score > dp[k] {
                    dp[k] = score
                    prev[k] = j
                }
            }
        }

        // Compare 0-break solution against best ending at each candidate k + tail block.
        var bestScore = blockScore(total)
        var bestLast = -1
        for k in 0..<m {
            let tailLen = total - 1 - candidates[k].index
            let score = dp[k] + blockScore(tailLen)
            if score > bestScore {
                bestScore = score
                bestLast = k
            }
        }

        var chosen: Set<Int> = []
        var cur = bestLast
        while cur >= 0 {
            chosen.insert(candidates[cur].index)
            cur = prev[cur]
        }
        return chosen
    }

    private func reconstructWithBoundaries(_ kept: [KeptToken]) -> String {
        let totalWords = kept.count
        let paragraphBreaks = chooseParagraphBreaks(kept)

        var out = ""
        var capitalizeNext = false

        for i in 0..<totalWords {
            var token = kept[i].text
            let pred = kept[i].pred

            if capitalizeNext {
                token = capitalizeFirstLetter(token)
                capitalizeNext = false
            }

            if i > 0 && !out.hasSuffix("\n") {
                out += " "
            }

            let remaining = totalWords - 1 - i
            let hasTerminalPunct = token.last.map { ".!?".contains($0) } ?? false
            let hasAnyPunct = token.last.map { ".,!?;:".contains($0) } ?? false
            let bareWord = token.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let isGlueWord = Self.nonTerminalWords.contains(bareWord)

            // 1) Globally-chosen paragraph break
            if paragraphBreaks.contains(i) {
                if !hasTerminalPunct {
                    while let last = token.last, ",;:".contains(last) { token.removeLast() }
                    token += (pred.boundaryClass == 3 ? "?" : ".")
                }
                out += token + "\n\n"
                capitalizeNext = true
                continue
            }

            // 2) Missing sentence end in run-on transcripts (never removes existing ASR punctuation)
            if !hasAnyPunct,
                !isGlueWord,
                remaining >= 1,
                (pred.boundaryClass == 2 || pred.boundaryClass == 3),
                pred.boundaryProb >= sentenceInsertProbThreshold
            {
                token += (pred.boundaryClass == 3 ? "?" : ".")
                out += token
                capitalizeNext = true
                continue
            }

            out += token
        }

        out = out.replacingOccurrences(of: #" +([,;:!?]|\.(?![A-Za-z_]))"#, with: "$1", options: .regularExpression)
        return out
    }

    private func capitalizeFirstLetter(_ token: String) -> String {
        let chars = Array(token)
        for idx in chars.indices {
            if chars[idx].isLetter {
                let upper = String(chars[idx]).uppercased()
                return String(chars[..<idx]) + upper + String(chars[(idx + 1)...])
            }
        }
        return token
    }

    private func predictChunk(_ words: [String], model: MLModel) -> [WordPrediction] {
        var tokenIDs: [Int32] = [clsID]
        var wordIDs: [Int?] = [nil]

        for (wordIndex, word) in words.enumerated() {
            let subTokens = tokenizeWord(word)
            if tokenIDs.count + subTokens.count + 1 > maxLength { break }
            for id in subTokens {
                tokenIDs.append(id)
                wordIDs.append(wordIndex)
            }
        }
        tokenIDs.append(sepID)
        wordIDs.append(nil)

        let seqLen = tokenIDs.count
        guard seqLen >= 2 else { return [WordPrediction](repeating: WordPrediction(), count: words.count) }

        guard
            let idsArray = try? MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32),
            let maskArray = try? MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32),
            let posArray = try? MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32)
        else { return [WordPrediction](repeating: WordPrediction(), count: words.count) }

        let idsPtr = idsArray.dataPointer.bindMemory(to: Int32.self, capacity: seqLen)
        let maskPtr = maskArray.dataPointer.bindMemory(to: Int32.self, capacity: seqLen)
        let posPtr = posArray.dataPointer.bindMemory(to: Int32.self, capacity: seqLen)
        for i in 0..<seqLen {
            idsPtr[i] = tokenIDs[i]
            maskPtr[i] = 1
            posPtr[i] = Int32(i)
        }

        guard
            let provider = try? MLDictionaryFeatureProvider(dictionary: [
                "input_ids": MLFeatureValue(multiArray: idsArray),
                "attention_mask": MLFeatureValue(multiArray: maskArray),
                "position_ids": MLFeatureValue(multiArray: posArray),
            ]),
            let out = try? model.prediction(from: provider)
        else { return [WordPrediction](repeating: WordPrediction(), count: words.count) }

        let actionLogits = (out.featureValue(for: "action_logits") ?? out.featureValue(for: "logits"))?.multiArrayValue
        guard let actionLogits else { return [WordPrediction](repeating: WordPrediction(), count: words.count) }
        let boundaryLogits = out.featureValue(for: "boundary_logits")?.multiArrayValue
        let quoteLogits = out.featureValue(for: "quote_logits")?.multiArrayValue
        let editLogits = out.featureValue(for: "edit_logits")?.multiArrayValue

        var preds = [WordPrediction](repeating: WordPrediction(), count: words.count)
        var seen = [Bool](repeating: false, count: words.count)
        let aStrideSeq = actionLogits.strides[1].intValue
        let aStrideCls = actionLogits.strides[2].intValue
        let bStrideSeq = boundaryLogits?.strides[1].intValue ?? 0
        let bStrideCls = boundaryLogits?.strides[2].intValue ?? 0
        let qStrideSeq = quoteLogits?.strides[1].intValue ?? 0
        let qStrideCls = quoteLogits?.strides[2].intValue ?? 0
        let eStrideSeq = editLogits?.strides[1].intValue ?? 0
        let eStrideCls = editLogits?.strides[2].intValue ?? 0

        for ti in 0..<seqLen {
            guard let wid = wordIDs[ti], !seen[wid] else { continue }
            seen[wid] = true

            var pred = WordPrediction()
            let aProbs = softmaxProbs(actionLogits, base: ti * aStrideSeq, stride: aStrideCls, count: 4)
            var aBest = 0
            for c in 1..<4 where aProbs[c] > aProbs[aBest] { aBest = c }
            pred.action = aBest
            pred.deleteProb = aProbs[1]

            if let boundaryLogits {
                let probs = softmaxProbs(boundaryLogits, base: ti * bStrideSeq, stride: bStrideCls, count: 5)
                var bestIdx = 0
                for c in 1..<5 where probs[c] > probs[bestIdx] { bestIdx = c }
                pred.boundaryClass = bestIdx
                pred.boundaryProb = probs[bestIdx]
                pred.paraProb = probs[4]
            }

            if let quoteLogits {
                let (qBest, qProb) = softmaxArgmax(quoteLogits, base: ti * qStrideSeq, stride: qStrideCls, count: 4)
                pred.quoteClass = qBest
                pred.quoteProb = qProb
            }

            if let editLogits {
                let (eBest, eProb) = softmaxArgmax(editLogits, base: ti * eStrideSeq, stride: eStrideCls, count: 5)
                pred.editClass = eBest
                pred.editProb = eProb
            }

            preds[wid] = pred
        }
        return preds
    }

    private func softmaxProbs(_ array: MLMultiArray, base: Int, stride: Int, count: Int) -> [Float] {
        var vals = [Float](repeating: 0, count: count)
        var maxV: Float = -.infinity
        for c in 0..<count {
            let v = value(in: array, at: base + c * stride)
            vals[c] = v
            if v > maxV { maxV = v }
        }
        var sum: Float = 0
        for c in 0..<count {
            let e = exp(vals[c] - maxV)
            vals[c] = e
            sum += e
        }
        if sum > 0 {
            for c in 0..<count { vals[c] /= sum }
        }
        return vals
    }

    private func softmaxArgmax(_ array: MLMultiArray, base: Int, stride: Int, count: Int) -> (Int, Float) {
        let probs = softmaxProbs(array, base: base, stride: stride, count: count)
        var best = 0
        for c in 1..<count where probs[c] > probs[best] { best = c }
        return (best, probs[best])
    }

    private func value(in array: MLMultiArray, at offset: Int) -> Float {
        switch array.dataType {
        case .float16:
            return Float(array.dataPointer.bindMemory(to: Float16.self, capacity: offset + 1)[offset])
        case .float32:
            return array.dataPointer.bindMemory(to: Float.self, capacity: offset + 1)[offset]
        default:
            return array[offset].floatValue
        }
    }

    // MARK: - Loading & BERT Cased WordPiece Tokenizer

    private func ensureLoaded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if loaded { return model != nil }
        loaded = true

        let chosenDir: URL
        let modelFile: String
        let joint: Bool
        if hasJointModel {
            chosenDir = Self.jointDirectory
            modelFile = "YapFormatter.mlmodelc"
            joint = true
        } else if hasFDTModel {
            chosenDir = Self.defaultDirectory
            modelFile = "FDTDisfluency.mlmodelc"
            joint = false
        } else {
            return false
        }

        let modelURL = chosenDir.appendingPathComponent(modelFile)
        let vocabURL = chosenDir.appendingPathComponent("vocab.txt")
        guard
            FileManager.default.fileExists(atPath: modelURL.path),
            let vocabText = try? String(contentsOf: vocabURL, encoding: .utf8)
        else { return false }

        var map: [String: Int32] = [:]
        map.reserveCapacity(32_000)
        var idx: Int32 = 0
        for line in vocabText.split(separator: "\n", omittingEmptySubsequences: false) {
            let token = String(line)
            if !token.isEmpty { map[token] = idx }
            idx += 1
        }
        self.vocab = map
        self.clsID = map["[CLS]"] ?? 101
        self.sepID = map["[SEP]"] ?? 102
        self.unkID = map["[UNK]"] ?? 100

        let config = MLModelConfiguration()
        config.computeUnits = .all
        self.model = try? MLModel(contentsOf: modelURL, configuration: config)
        self.isJointModel = joint && (self.model != nil)
        return self.model != nil
    }

    /// Splits a single whitespace-delimited word the way BERT's BasicTokenizer + WordPieceTokenizer does (cased).
    private func tokenizeWord(_ word: String) -> [Int32] {
        var pieces: [String] = []
        var current = ""
        for scalar in word.unicodeScalars {
            if isBertPunctuation(scalar) {
                if !current.isEmpty {
                    pieces.append(current)
                    current = ""
                }
                pieces.append(String(scalar))
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty { pieces.append(current) }

        var ids: [Int32] = []
        for piece in pieces {
            ids.append(contentsOf: wordPiece(piece))
        }
        return ids.isEmpty ? [unkID] : ids
    }

    private func wordPiece(_ token: String) -> [Int32] {
        let chars = Array(token)
        guard !chars.isEmpty, chars.count <= 100 else { return [unkID] }
        if let exact = vocab[token] { return [exact] }

        var subIDs: [Int32] = []
        var start = 0
        while start < chars.count {
            var end = chars.count
            var matchedID: Int32?
            while start < end {
                var slice = String(chars[start..<end])
                if start > 0 { slice = "##" + slice }
                if let id = vocab[slice] {
                    matchedID = id
                    break
                }
                end -= 1
            }
            guard let id = matchedID else { return [unkID] }
            subIDs.append(id)
            start = end
        }
        return subIDs
    }

    private func isBertPunctuation(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if (v >= 33 && v <= 47) || (v >= 58 && v <= 64) || (v >= 91 && v <= 96) || (v >= 123 && v <= 126) {
            return true
        }
        return CharacterSet.punctuationCharacters.contains(scalar)
    }
}
