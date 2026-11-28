import CoreML
import Foundation

/// Native Core ML runner for `stillerman/fdt-disfluency-distilbert-66m-v5`:
/// a 65M-parameter deletion-only disfluency tagger that removes spoken fillers
/// ("like", "um", "uh", false starts) in ~10 ms without ever inventing words.
final class DisfluencyCleaner: @unchecked Sendable {
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FluidAudio/Models/fdt-disfluency-66m-v5-coreml", isDirectory: true)

    static let shared = DisfluencyCleaner()

    private let lock = NSLock()
    private var model: MLModel?
    private var vocab: [String: Int32] = [:]
    private var clsID: Int32 = 101
    private var sepID: Int32 = 102
    private var unkID: Int32 = 100
    private var loaded = false

    private let maxLength = 512

    var isAvailable: Bool {
        let dir = Self.defaultDirectory
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("FDTDisfluency.mlmodelc").path)
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent("vocab.txt").path)
    }

    func warmUp() {
        _ = ensureLoaded()
    }

    /// Runs deletion-only disfluency cleanup on `text`. Falls back to `text` unchanged if the model
    /// is not installed or fails.
    func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, ensureLoaded(), let model else { return text }

        // Preserve explicit paragraph/line breaks by cleaning each non-empty line independently.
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

    private func cleanLine(_ line: String, model: MLModel) -> String {
        let words = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard words.count >= 2 else { return line }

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
        guard seqLen >= 2 else { return line }

        guard
            let idsArray = try? MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32),
            let maskArray = try? MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32),
            let posArray = try? MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32)
        else { return line }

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
            let out = try? model.prediction(from: provider),
            let logits = out.featureValue(for: "logits")?.multiArrayValue
        else { return line }

        // Shape is [1, seqLen, 4]. Take first subword prediction per word (matching HF word_ids).
        var labels = [Int](repeating: 0, count: words.count)
        var seen = [Bool](repeating: false, count: words.count)
        let strideSeq = logits.strides[1].intValue
        let strideClass = logits.strides[2].intValue

        for ti in 0..<seqLen {
            guard let wid = wordIDs[ti], !seen[wid] else { continue }
            seen[wid] = true
            let base = ti * strideSeq
            var bestClass = 0
            var bestVal = -Float.infinity
            for c in 0..<4 {
                let v = value(in: logits, at: base + c * strideClass)
                if v > bestVal {
                    bestVal = v
                    bestClass = c
                }
            }
            labels[wid] = bestClass
        }

        // Reconstruct: 0 = KEEP, 1 = DELETE, 2 = KEEP_STRIP_COMMA, 3 = KEEP_CAPITALIZE
        var kept: [String] = []
        kept.reserveCapacity(words.count)
        for (i, rawWord) in words.enumerated() {
            switch labels[i] {
            case 1:
                continue
            case 2:
                var w = rawWord
                while w.last == "," { w.removeLast() }
                if !w.isEmpty { kept.append(w) }
            case 3:
                if let first = rawWord.first {
                    kept.append(first.uppercased() + rawWord.dropFirst())
                }
            default:
                kept.append(rawWord)
            }
        }
        guard !kept.isEmpty else { return line }
        var result = kept.joined(separator: " ")
        result = result.replacingOccurrences(of: #" +([,.;:!?])"#, with: "$1", options: .regularExpression)
        return result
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

        let dir = Self.defaultDirectory
        let modelURL = dir.appendingPathComponent("FDTDisfluency.mlmodelc")
        let vocabURL = dir.appendingPathComponent("vocab.txt")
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
