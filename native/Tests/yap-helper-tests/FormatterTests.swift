import XCTest

@testable import yap_helper

/// Inputs are real Parakeet v2 transcripts of dictated phrases.
final class FormatterTests: XCTestCase {
    private func assertFormats(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Formatter.format(input), expected, file: file, line: line)
    }

    func testLeavesCleanTextAlone() {
        let text = "Okay so I'm thinking we refactor the authentication middleware first, then move the session store to Redis."
        assertFormats(text, text)
        assertFormats("Hey, can you send me the updated deck before the 3 o'clock meeting? Thanks.",
                      "Hey, can you send me the updated deck before the 3 o'clock meeting? Thanks.")
        assertFormats("My iPhone runs macOS apps.", "My iPhone runs macOS apps.")
    }

    func testRemovesFillers() {
        assertFormats("Um, I think we should, uh, ship it tomorrow, you know, after the review.",
                      "I think we should ship it tomorrow, you know, after the review.")
        assertFormats("Great. Uhm, let's go.", "Great. Let's go.")
        assertFormats("Hmm, not sure.", "Not sure.")
        // Words that merely contain a filler survive.
        assertFormats("The umbrella is humming.", "The umbrella is humming.")
    }

    func testRemovesStutters() {
        assertFormats("The the build is failing because I I forgot to commit the the lock file",
                      "The build is failing because I forgot to commit the lock file")
        assertFormats("I think that that is fine and we had had enough.", "I think that that is fine and we had had enough.")
    }

    // The cases below follow disfluencies in real dictations, with the subject matter changed.

    func testDropsFillerLike() {
        assertFormats("It should like be able to do this on its own.", "It should be able to do this on its own.")
        assertFormats("We can set up like a schedule that runs for like an hour.",
                      "We can set up a schedule that runs for an hour.")
        assertFormats("Or, like, have it as an option first.", "Or, have it as an option first.")
        assertFormats("Yes should be enough, or even if, like, like I had said.", "Yes should be enough, or even if, I had said.")
        assertFormats("It sends you messages. Like it just does not wake up.", "It sends you messages. It just does not wake up.")
        assertFormats("Send it and get a like a response there.", "Send it and get a response there.")
        assertFormats("Stop once it hits like $20.", "Stop once it hits $20.")
    }

    func testKeepsLikeThatMeansSomething() {
        for text in [
            "All this music feels like elevator music.",
            "I don't like how the arrow looks here.",
            "I would like to see something like this.",
            "Tell me about normal platforms like Netflix or Amazon.",
            "What does it look like?",
            "Looks nothing like the design system.",
            "It should not restrict the approval like this.",
            "They really like it and we like to ship early.",
        ] {
            assertFormats(text, text)
        }
    }

    func testDropsCutOffWords() {
        assertFormats("I think th if you give it the context, it can build the app.",
                      "I think if you give it the context, it can build the app.")
        assertFormats("Make a call to t test the alerts.", "Make a call to test the alerts.")
        // Short words, letters and units that were meant.
        for text in ["Go with plan b for the x axis.", "It is 5 km away, so use v 2 of the API.", "Is it ok to go up?"] {
            assertFormats(text, text)
        }
    }

    func testKeepsTheSecondAttempt() {
        assertFormats("If you need to store something you should you should still store it.",
                      "If you need to store something you should still store it.")
        assertFormats("The web UI the web UI version shows a dialog.", "The web UI version shows a dialog.")
        // The cut-off word goes first, which brings the two attempts together.
        assertFormats("They can ask to enable it for the ta enable it for the workspace.",
                      "They can ask to enable it for the workspace.")
        assertFormats("A way where the a creator can start a chat.", "A way where a creator can start a chat.")
        assertFormats("Otherwise you're you just don't wake up.", "Otherwise you just don't wake up.")
        assertFormats("Otherwise your you just don't wake up.", "Otherwise you just don't wake up.")
        assertFormats("It's it keeps capping the time.", "It keeps capping the time.")
        assertFormats("Start with the context that this was this is a shared thing.",
                      "Start with the context that this is a shared thing.")
    }

    func testRepeatsSaidOnPurposeStay() {
        for text in [
            "Delete this one and create it in the other one or create it in the other one first.",
            "It goes on and on and on.",
            "Maybe I'm missing an account or something or something just got logged out.",
            "That's that.",
            "I think it's it.",
        ] {
            assertFormats(text, text)
        }
    }

    func testDropsWordsThatHoldTheFloor() {
        assertFormats("It should know that okay, the user is not replying.", "It should know that the user is not replying.")
        assertFormats("Warn me that okay there's a reset coming.", "Warn me that there's a reset coming.")
        assertFormats("Is everything moved? Once it is, I mean.", "Is everything moved? Once it is.")
        assertFormats("Move it to a shared place basically.", "Move it to a shared place.")
        assertFormats("The fix is in. So, when the user asks, enable it.", "The fix is in. When the user asks, enable it.")
        assertFormats("So check if this is intended.", "Check if this is intended.")
        assertFormats("It resets weekly. So, what do you think we should do?", "It resets weekly. What do you think we should do?")
        assertFormats("This is gonna go down if the card fails.", "This is going to go down if the card fails.")
        for text in [
            "Is that okay with you?",
            "I hope that okay is enough.",
            "It basically works, and I mean that.",
            "So that it works, restart it.",
            "So far so good.",
            "So what?",
            "This is so much better. So is the other one.",
        ] {
            assertFormats(text, text)
        }
    }

    func testMeasurementsBecomeDigits() {
        assertFormats("This should not take thirty-five minutes.", "This should not take 35 minutes.")
        assertFormats("It needs more than sixty four MB of memory.", "It needs more than 64 MB of memory.")
        assertFormats("Check every fifteen or thirty minutes.", "Check every fifteen or 30 minutes.")
        assertFormats("Once it hits twenty dollars, stop.", "Once it hits $20, stop.")
        assertFormats("I am a hundred percent sure.", "I am 100% sure.")
    }

    func testScratchThat() {
        assertFormats("Let's meet at 5, scratch that, let's meet at 6", "Let's meet at 6")
        assertFormats("Send the report. Let's meet at 5. Scratch that. Six works for me.",
                      "Send the report. Six works for me.")
    }

    func testSpokenPunctuation() {
        assertFormats("Can you check if the tests pass question mark?", "Can you check if the tests pass?")
        assertFormats("We shipped it exclamation point", "We shipped it!")
    }

    func testLineBreaks() {
        assertFormats("Dear team, new paragraph, the release is delayed until Friday, new line, thanks, Raj",
                      "Dear team,\n\nThe release is delayed until Friday.\nThanks, Raj")
    }

    func testDigitList() {
        assertFormats("I need three things from the store. 1. Milk. 2. Eggs. 3. A loaf of bread.",
                      "I need three things from the store:\n1. Milk\n2. Eggs\n3. A loaf of bread")
    }

    func testOrdinalList() {
        assertFormats(
            "Here's the plan. First, we refactor the auth module. Second, we migrate the database. Third, we delete the old code.",
            "Here's the plan:\n1. We refactor the auth module\n2. We migrate the database\n3. We delete the old code")
    }

    func testNumberWordList() {
        assertFormats("Number one, update the docs. Number two, fix the tests. Number three, cut the release",
                      "1. Update the docs\n2. Fix the tests\n3. Cut the release")
        assertFormats("Two options. One, ship now, and two, wait a week.",
                      "Two options:\n1. Ship now\n2. Wait a week")
    }

    func testNumberWordsWithoutCommas() {
        // How Parakeet writes a list spoken at natural speed.
        assertFormats("I need three things from the store. One milk, two eggs, three a loaf of bread.",
                      "I need three things from the store:\n1. Milk\n2. Eggs\n3. A loaf of bread")
    }

    func testListSaidNaturally() {
        // Both of these are real transcripts of the same sentence.
        let expected = "I need three things from the store:\n- Milk\n- Eggs\n- A loaf of bread"
        assertFormats("I need three things from the store: milk, eggs, a loaf of bread", expected)
        assertFormats("I need three things from the store: milk, eggs and a loaf of bread.", expected)
        assertFormats("Grab these: milk, eggs, and bread.", "Grab these:\n- Milk\n- Eggs\n- Bread")
    }

    func testAnnouncedCountDecidesTheItems() {
        assertFormats("Pick up two things: milk and eggs.", "Pick up two things:\n- Milk\n- Eggs")
        assertFormats("We need three things: salt and pepper, bread, and cheese.",
                      "We need three things:\n- Salt and pepper\n- Bread\n- Cheese")
    }

    func testNaturalListKeepsSurroundingText() {
        assertFormats("Hey Sam. I need three things: milk, eggs, bread. Thanks!",
                      "Hey Sam. I need three things:\n- Milk\n- Eggs\n- Bread\n\nThanks!")
    }

    func testColonSentencesThatAreNotLists() {
        assertFormats("Quick note: I pushed the fix.", "Quick note: I pushed the fix.")
        assertFormats("Two options: ship it tonight.", "Two options: ship it tonight.")
        assertFormats(
            "The plan: we refactor the whole authentication module first, then we migrate every single table, then we delete it.",
            "The plan: we refactor the whole authentication module first, then we migrate every single table, then we delete it.")
        assertFormats("Meet at 3:30, bring snacks, and a charger.", "Meet at 3:30, bring snacks, and a charger.")
    }

    func testQuantitiesAreNotLists() {
        assertFormats("One of the tests failed, two of them passed.", "One of the tests failed, two of them passed.")
        assertFormats("We waited one day, two days, then three days.", "We waited one day, two days, then three days.")
        assertFormats("One more thing, two hundred people signed up.", "One more thing, two hundred people signed up.")
    }

    func testListFollowedByMoreText() {
        assertFormats("Steps. 1. Build it. 2. Test it. Then we can talk about the launch.",
                      "Steps:\n1. Build it\n2. Test it\n\nThen we can talk about the launch.")
    }

    func testSingleMarkerIsNotAList() {
        assertFormats("First, let me say thanks for the review.", "First, let me say thanks for the review.")
        assertFormats("One of the tests failed. We shipped version 2. It works.",
                      "One of the tests failed. We shipped version 2. It works.")
    }

    func testNumbersReadOutInPieces() {
        // Real transcripts.
        assertFormats("Re seven two seven of Re Seven Two Nine.", "Re 727 of Re 729.")
        assertFormats("I don't think the context window is one twenty eight k.", "I don't think the context window is 128k.")
        assertFormats("It returns a four oh four", "It returns a 404")
        assertFormats("Back in twenty twenty six", "Back in 2026")
    }

    func testSingleNumberWordsStayWords() {
        assertFormats("Oh, one or two things.", "Oh, one or two things.")
        assertFormats("One of the tests failed.", "One of the tests failed.")
        assertFormats("I have seven apples and twenty eight pears.", "I have seven apples and twenty eight pears.")
    }

    func testSelfCorrectionNotIMean() {
        assertFormats("Please sync and update the, not sync, I mean just update the proxy.",
                      "Please just update the proxy.")
    }

    func testSpokenSlashPaths() {
        assertFormats("Check the slash pricing page and slash settings tab.",
                      "Check the /pricing page and /settings tab.")
        // Ordinary "slash" without a route/page noun stays untouched.
        assertFormats("We should slash costs this quarter.", "We should slash costs this quarter.")
    }

    func testIndefiniteArticleAgreement() {
        assertFormats("It is a external service with a opt-in flow and a user token.",
                      "It is an external service with an opt-in flow and a user token.")
    }

    func testConsistentAcronymsWithinNote() {
        assertFormats("Your IMAI should approve it, because the web version of your IMI knows it is online.",
                      "Your IMAI should approve it, because the web version of your IMAI knows it is online.")
        // Common acronyms like API and APP must never be collapsed into each other.
        assertFormats("Check the API and the APP logs.", "Check the API and the APP logs.")
    }

    func testPreservesLegitimateDoubleTo() {
        assertFormats("The one I was talking to to rename the workspace.", "The one I was talking to to rename the workspace.")
        assertFormats("Who are you going to to get approval?", "Who are you going to to get approval?")
        assertFormats("We need to to ship this today.", "We need to ship this today.")
    }

    func testSpokenCodeNamesAndInlineBackticks() {
        // Spoken dotfiles & filenames collapse cleanly in Formatter.format.
        assertFormats("Update dot env and dot gitignore plus Transcriber dot swift and package dot json.",
                      "Update .env and .gitignore plus Transcriber.swift and package.json.")
        // Inline code backticking wraps unambiguous code syntax while preserving punctuation & brands.
        let formatted = Formatter.formatInlineCode(
            "Check Transcriber.swift, .env, .gitignore, edit_logits, YAP_REQUIRE_SIGNING, unifyWithinNote, Formatter.format, /pricing, and --release.",
            screenCodeTokens: ["yap logs", "DisfluencyCleaner"])
        XCTAssertEqual(
            formatted,
            "Check `Transcriber.swift`, `.env`, `.gitignore`, `edit_logits`, `YAP_REQUIRE_SIGNING`, `unifyWithinNote`, `Formatter.format`, `/pricing`, and `--release`.")
        // Screen-backticked tokens & phrases wrap cleanly too.
        XCTAssertEqual(
            Formatter.formatInlineCode("Run yap logs to inspect DisfluencyCleaner.", screenCodeTokens: ["yap logs", "DisfluencyCleaner"]),
            "Run `yap logs` to inspect `DisfluencyCleaner`.")
        // Brand names, URLs, domains, emails, and decimals stay plain text (no stray backticks).
        let plain = "Use macOS, iPhone, iMessage, fal.ai, linear.app, r@raj.how, https://github.com/xrehpicx/yap, and Sol 6.2."
        XCTAssertEqual(Formatter.formatInlineCode(plain), plain)
        // App gating: T3 Code, Claude, Slack, Linear get inline code; shells, editors, browsers, iMessage, WhatsApp stay plain text.
        XCTAssertTrue(ScreenContext.supportsInlineCode(bundleIdentifier: "com.t3tools.t3code"))
        XCTAssertTrue(ScreenContext.supportsInlineCode(bundleIdentifier: "com.tinyspeck.slackmacgap"))
        XCTAssertFalse(ScreenContext.supportsInlineCode(bundleIdentifier: "com.apple.Terminal"))
        XCTAssertFalse(ScreenContext.supportsInlineCode(bundleIdentifier: "com.mitchellh.ghostty"))
        XCTAssertFalse(ScreenContext.supportsInlineCode(bundleIdentifier: "com.microsoft.VSCode"))
        XCTAssertFalse(ScreenContext.supportsInlineCode(bundleIdentifier: "com.google.Chrome"))
        XCTAssertFalse(ScreenContext.supportsInlineCode(bundleIdentifier: "com.apple.MobileSMS"))
        XCTAssertFalse(ScreenContext.supportsInlineCode(bundleIdentifier: "net.whatsapp.WhatsApp"))
        // Arbitrary dotted names, abbreviations, and framework brands must NOT be backticked.
        XCTAssertEqual(Formatter.formatInlineCode("Raj.fps"), "Raj.fps")
        XCTAssertEqual(Formatter.formatInlineCode("U.S.A. uses Next.js and Node.js."), "U.S.A. uses Next.js and Node.js.")
    }

    func testSpokenEmailsAndSelfCorrectionAndBrands() {
        assertFormats("Raj.fps 2000 at gmail.com.", "raj.fps2000@gmail.com")
        assertFormats("My email is raj dot fps 2000 at gmail dot com.", "My email is raj.fps2000@gmail.com.")
        assertFormats("Send it to r at raj dot how.", "Send it to r@raj.how.")
        assertFormats("Email alice at dotfiles dot com.", "Email alice@dotfiles.com.")
        assertFormats("Email alice at godot dot org.", "Email alice@godot.org.")
        assertFormats("Keel, I mean Klee, is presenting a form button.", "Klee is presenting a form button.")
        assertFormats("Switch from Open router to Open AI and Git hub.", "Switch from OpenRouter to OpenAI and GitHub.")
        assertFormats("The cap is five hundred dollars. It took two hundred seconds.", "The cap is $500. It took 200 seconds.")
        assertFormats("Dot gitignore", ".gitignore")
        assertFormats("Use dot env local for testing.", "Use .env.local for testing.")
        assertFormats("README dot md and setup dot sh", "README.md and setup.sh")
        assertFormats("I am going to to the store.", "I am going to the store.")
        // Two-sentence "at five. So ..." must NOT become "meet@five.so" (opening "So" drops normally).
        assertFormats("Let's meet at five. So I can show you.", "Let's meet at five. I can show you.")
        // Adversarial no-op corpus: ordinary prose that MUST stay untouched!
        for unchanged in [
            "Meet me at 2000 tomorrow.",
            "We started at 9. In the morning we shipped.",
            "Look at that. How does it work?",
            "You can find documentation at example dot com.",
            "I am at apple.com right now.",
            "You can shop at amazon.com.",
            "The team at Linear dot app is great.",
            "../config.json",
            "src/Deploy/Run.sh now.",
            "It's fine, I mean, really, it's fine.",
            "Call John, I mean, tomorrow, not today.",
            "Let me know, I mean privately, if that happens.",
            "We use Docker for builds, and GitHub for reviews, not Docker, I mean Podman for builds.",
            "The files are linked in the ticket.",
            "We need a fast API for search.",
            "I'm going to open AI conferences.",
            "We should cut costs and slash prices and slash budgets.",
            "We should slash user settings.",
            "Track A and Track B are ready.",
            "Model A outperformed Model B.",
            "Check vitamin a intake and a USB drive.",
            "GDP and GDPR are different.",
            "We pass password hashes and call callbacks.",
            "Please read README when you type TypeScript.",
            "Push back backend changes before timeout.",
        ] {
            assertFormats(unchanged, unchanged)
        }
    }

    func testSpokenFilePathsSnapToScreenAndBacktick() {
        let screen = ScreenVocabulary(
            texts: [
                "yap/native/Tests/yap-helper-tests/FormatterTests.swift",
                "DisfluencyCleaner.swift",
                "Transcriber.swift",
                "src/Routes.ts",
                "https://docs.example.com/doc/install.md",
            ],
            always: ["RE-727"],
            supportsInlineCode: true)
        XCTAssertEqual(
            Dictation.text(
                from: "Test slash yap-helper test slash formatter test dot swift",
                format: true, useFDT: false, screen: screen),
            "`Tests/yap-helper-tests/FormatterTests.swift`")
        XCTAssertEqual(
            Dictation.text(
                from: "Check formatter test dot swift please.",
                format: true, useFDT: false, screen: screen),
            "Check `FormatterTests.swift` please.")
        XCTAssertEqual(
            Dictation.text(
                from: "Raj.fps 2000 at gmail.com.",
                format: true, useFDT: false, screen: screen),
            "raj.fps2000@gmail.com")
        // Never eat action/preposition words before exact paths, never overwrite distinct valid paths, never mutate emails.
        XCTAssertEqual(
            Dictation.text(from: "Open DisfluencyCleaner.swift", format: true, useFDT: false, screen: screen),
            "Open `DisfluencyCleaner.swift`")
        XCTAssertEqual(
            Dictation.text(from: "Fix the bug in Transcriber.swift", format: true, useFDT: false, screen: screen),
            "Fix the bug in `Transcriber.swift`")
        XCTAssertEqual(
            Dictation.text(from: "Open src/Router.ts now.", format: true, useFDT: false, screen: screen),
            "Open `src/Router.ts` now.")
        XCTAssertEqual(
            Dictation.text(from: "Send to re727@example.com.", format: true, useFDT: false, screen: screen),
            "Send to re727@example.com.")
    }

    func testPhase0SentenceRestartsAndRetractionCues() {
        // Explicit multi-word retraction cues
        assertFormats(
            "Ship it today. Wait, no, ship it tomorrow.",
            "Ship it tomorrow.")
        assertFormats(
            "Delete the branch. No, wait, rebase it first.",
            "Rebase it first.")
        assertFormats(
            "Use Redis. Actually, no, use SQLite.",
            "Use SQLite.")
        assertFormats(
            "Open Settings. Never mind, open History.",
            "Open History.")
        // Tier 1a: Verbatim cross-punctuation prefix restarts
        assertFormats(
            "Can you run auto update? Can you run auto update on startup when there is a new release?",
            "Can you run auto update on startup when there is a new release?")
        assertFormats(
            "We should move the button. We should move the button to the top right of the settings modal.",
            "We should move the button to the top right of the settings modal.")
        assertFormats(
            "Let's check the cache, let's check the cache invalidation logic in the worker.",
            "Let's check the cache invalidation logic in the worker.")
        assertFormats(
            "Fix the crash. Fix the crash that happens when you press the hotkey twice quickly.",
            "Fix the crash that happens when you press the hotkey twice quickly.")
        // Tier 1b: Syntactically dangling clauses before `.` / `?`
        assertFormats(
            "Can you add an option to? Can you add a setting that lets users disable notifications?",
            "Can you add a setting that lets users disable notifications?")
        assertFormats(
            "I think we should use a. I think we should use a background queue for transcription.",
            "I think we should use a background queue for transcription.")

        // Hard negatives: MUST NOT be altered!
        for unchanged in [
            "Did you run the tests? Did they pass?",
            "How much has moved? How much of Klee is implemented?",
            "Did the deploy finish? Did it roll out to all regions without errors?",
            "Wait, really? Really, we shipped that?",
            "No way. No way that actually passed on the first try.",
            "Can you fix the bug? Can you also write a test?",
            "Can you update the changelog? Can you bump the version in package.json too?",
            "Can you run the linter? Can you then commit the formatting fixes?",
            "Can you run it locally? Can you run it in CI too?",
            "Should we use Redis? Should we use SQLite instead for local caching?",
            "Does it work on macOS 14? Does it work on macOS 15?",
            "Can you check the logs? Can you summarize the logs and send them to the team before standup?",
            "Can you build the app? Can you test the app on Apple Silicon to verify the updater?",
            "Did you review the PR? Did you merge the PR after CI finished?",
            "Let's back up the database. Let's migrate the database to the new schema tonight.",
            "We are having things like browser based. We are having bot.dev.",
            "Can you check if auto-update is enabled? Can you leave auto-update off by default for new installs?",
            "Wait, no.",
            "Never mind.",
        ] {
            assertFormats(unchanged, unchanged)
        }
    }

    func testUncuedSentenceRepairerWhenModelPresent() throws {
        try XCTSkipUnless(SentenceRepairer.shared.isAvailable, "YapRepair-22M model not installed")
        XCTAssertEqual(
            SentenceRepairer.shared.repair(
                "Can you run auto update? Can you create an auto-update thing that just updates the app when there is a new release with an option to enable auto updating and just notification that there is an update also."),
            "Can you create an auto-update thing that just updates the app when there is a new release with an option to enable auto updating and just notification that there is an update also.")
        XCTAssertEqual(
            SentenceRepairer.shared.repair(
                "Can you email the landlord? Can you text the landlord about the leaking sink before Friday?"),
            "Can you text the landlord about the leaking sink before Friday?")
        let keep1 = "Can you build the app? Can you test the app on Apple Silicon to verify the updater?"
        XCTAssertEqual(SentenceRepairer.shared.repair(keep1), keep1)
        let keep2 = "Can you check the logs? Can you summarize the logs and send them to the team before standup?"
        XCTAssertEqual(SentenceRepairer.shared.repair(keep2), keep2)
    }

    func testIMeanSlotAndPhraseSelfCorrections() {
        // Real dictated case: stumble word + "I mean" + overlapping phrase anchor
        assertFormats(
            "Is there season three in Chainsaw Man? In I mean season two in Chainsaw Man?",
            "Is there season two in Chainsaw Man?")
        assertFormats(
            "Is there season three in Chainsaw Man? I mean season two in Chainsaw Man?",
            "Is there season two in Chainsaw Man?")
        // Left content-word anchor splice (short replacement inside longer sentence)
        assertFormats(
            "Is there season three in Chainsaw Man? I mean season two.",
            "Is there season two in Chainsaw Man?")
        // Right anchor splice
        assertFormats(
            "Let's meet on Tuesday at 5. I mean Wednesday at 5.",
            "Let's meet on Wednesday at 5.")
        // Full-sentence restart with "I mean"
        assertFormats(
            "We should ship it on Friday. I mean we should ship it on Monday.",
            "We should ship it on Monday.")
        // Same-category single-token tail replacements
        assertFormats("Meet me at 5. I mean 6.", "Meet me at 6.")
        assertFormats("Send it to John. I mean Sarah.", "Send it to Sarah.")
        assertFormats("Let's ship on Tuesday. I mean Thursday.", "Let's ship on Thursday.")
        // Hard negatives: discourse "I mean" MUST remain untouched
        for unchanged in [
            "It's fine, I mean, really, it's fine.",
            "Call John, I mean, tomorrow, not today.",
            "The code is messy. I mean, we should probably refactor it eventually.",
            "I mean it works great.",
        ] {
            assertFormats(unchanged, unchanged)
        }
    }

    func testIsFastEnoughToIgnore() {
        let text = String(repeating: "Um, so the the plan is, uh, simple. First, we build. Second, we ship. ", count: 4)
        let started = Date()
        for _ in 0..<200 { _ = Formatter.format(text) }
        let perCall = Date().timeIntervalSince(started) / 200 * 1000
        print("Formatter.format: \(String(format: "%.3f", perCall)) ms per call for \(text.count) characters")
        XCTAssertLessThan(perCall, 2)
    }
}
