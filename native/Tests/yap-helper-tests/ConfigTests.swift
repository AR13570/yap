import AppKit
import XCTest

@testable import yap_helper

final class ConfigTests: XCTestCase {
    func testSwitchedOnUnlessTheConfigSaysOtherwise() throws {
        XCTAssertFalse(try decode("{}").paused)
        XCTAssertTrue(try decode(#"{"paused": true}"#).paused)
        // The rest of a partial config keeps its defaults.
        let config = try decode(#"{"paused": true, "hotkey": "right_option"}"#)
        XCTAssertEqual(config.hotkey, "right_option")
        XCTAssertTrue(config.format)
    }

    func testOffGlyphIsTheRestingGlyphDimmed() {
        let idle = coverage(of: .idle)
        let off = coverage(of: .off)
        XCTAssertGreaterThan(idle, 0)
        XCTAssertEqual(off / idle, 0.4, accuracy: 0.05)
    }

    func testConfigSaveAndLoadRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let file = tempDir.appendingPathComponent("config.json")

        var original = Config()
        original.hotkey = "right_option"
        original.mode = .toggle
        original.model = ModelID.ultra.rawValue
        original.paste = .clipboard
        original.vocabulary = ["Supabase", "FluidAudio"]
        original.replacements = ["clod code": "Claude Code"]
        original.sendApps = ["com.tinyspeck.slackmacgap"]
        original.save(to: file)

        let loaded = Config.load(from: file)
        XCTAssertEqual(loaded, original)
    }

    func testHistoryAppendEntriesAndClear() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let file = tempDir.appendingPathComponent("history.jsonl")

        History.append(text: "First dictation.", raw: "um first dictation", audioSeconds: 2.1, transcribeMs: 42, delivery: "pasted", to: file)
        History.append(text: "Second dictation.", raw: "Second dictation.", audioSeconds: 1.5, transcribeMs: 38, delivery: "copied", to: file)

        let entries = History.entries(from: file)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].text, "Second dictation.")
        XCTAssertNil(entries[0].raw)
        XCTAssertEqual(entries[0].delivery, "copied")
        XCTAssertEqual(entries[1].text, "First dictation.")
        XCTAssertEqual(entries[1].raw, "um first dictation")

        History.clear(at: file)
        XCTAssertTrue(History.entries(from: file).isEmpty)
    }

    func testHotkeyReverseTokenLookups() {
        XCTAssertEqual(HotkeySpec.modifierToken(for: 63), "fn")
        XCTAssertEqual(HotkeySpec.modifierToken(for: 61), "right_option")
        XCTAssertEqual(HotkeySpec.keyToken(for: 49), "space")
        XCTAssertEqual(HotkeySpec.keyToken(for: 79), "f18")
    }

    func testDisfluencyCleanerRemovesFillerLikeWithoutInventingWords() throws {
        guard DisfluencyCleaner.shared.isAvailable else {
            throw XCTSkip("FDT Core ML model not installed")
        }
        let cleaned = DisfluencyCleaner.shared.clean("I'm imagining, like, a way where the a creator can start a chat.")
        XCTAssertFalse(cleaned.lowercased().contains("like"))
        XCTAssertTrue(cleaned.contains("creator"))
        // Real non-filler "like" is preserved
        let preserved = DisfluencyCleaner.shared.clean("I like pizza.")
        XCTAssertEqual(preserved, "I like pizza.")
    }

    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    /// Sum of the glyph's alpha, drawn at 4×.
    private func coverage(of state: MenuBarIcon.State) -> Double {
        let size = 72
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 4, y: 4)
        MenuBarIcon.draw(state, in: context)
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: size * size * 4)
        return (0..<(size * size)).reduce(0.0) { $0 + Double(pixels[$1 * 4 + 3]) / 255 }
    }
}
