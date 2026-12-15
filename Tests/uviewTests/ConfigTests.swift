import XCTest
@testable import uview

final class KeyChordTests: XCTestCase {
    func testModifiersAndNames() {
        XCTAssertEqual(KeyChord("cmd+w"), KeyChord(key: "w", cmd: true))
        XCTAssertEqual(KeyChord("Cmd+W")?.key, "w")
        XCTAssertEqual(KeyChord("Esc")?.key, "esc")
        XCTAssertEqual(KeyChord("escape")?.key, "esc")
        XCTAssertEqual(KeyChord("shift+space"), KeyChord(key: "space", shift: true))
        XCTAssertNil(KeyChord("hyper+x"))
        XCTAssertNil(KeyChord(""))
    }

    func testPlusKey() {
        XCTAssertEqual(KeyChord("+")?.key, "+")
        XCTAssertEqual(KeyChord("cmd++"), KeyChord(key: "+", cmd: true))
    }

    func testCaseMattersForLetters() {
        XCTAssertEqual(KeyChord("G")?.key, "G")
        XCTAssertNotEqual(KeyChord("G"), KeyChord("g"))
        // Shift is part of the character, so "shift+g" isn't a different chord from "g" + shift.
        XCTAssertEqual(KeyChord("shift+g")?.shift, false)
    }

    func testSequences() {
        XCTAssertEqual(KeyChord("gg")?.isSequence, true)
        XCTAssertEqual(KeyChord("left")?.isSequence, false)
        XCTAssertEqual(KeyChord("up")?.isSequence, false)
        XCTAssertNil(KeyChord("ctrl+gg"))
    }

    func testNoHomeOrEndByDefault() {
        let keys = Config.defaultKeys.keys.map(\.key)
        XCTAssertFalse(keys.contains("home"))
        XCTAssertFalse(keys.contains("end"))
    }
}

final class KeyReviewTests: XCTestCase {
    func testCapitalWithCmdMatchesTheEvent() {
        XCTAssertEqual(KeyChord("cmd+W"), KeyChord("cmd+w"))
    }

    func testShiftLetterIsTheCapital() {
        XCTAssertEqual(KeyChord("shift+g"), KeyChord("G"))
    }

    func testOldHomeAndEndStillParseAsKeysNotSequences() {
        XCTAssertEqual(KeyChord("home")?.isSequence, false)
        let (cfg, errors) = Config.parse("[keys]\nfirst = \"home\"")
        XCTAssertEqual(errors, [])
        var m = KeyMatcher()
        // h must not wait for the rest of "home".
        XCTAssertEqual(m.feed(KeyChord(key: "h"), cfg.keys), .action(.prev))
    }

    func testEmptyListUnbinds() {
        let (cfg, errors) = Config.parse("[keys]\nquit = []")
        XCTAssertEqual(errors, [])
        XCTAssertFalse(cfg.keys.values.contains(.quit))
    }

    func testBreakingKeyStartsANewSequence() {
        var keys = Config.defaultKeys
        keys[KeyChord(key: "ab")] = .fit
        var m = KeyMatcher()
        XCTAssertEqual(m.feed(KeyChord(key: "a"), keys), .waiting)
        XCTAssertEqual(m.feed(KeyChord(key: "a"), keys), .waiting)
        XCTAssertEqual(m.feed(KeyChord(key: "b"), keys), .action(.fit))
    }
}

final class KeyMatcherTests: XCTestCase {
    let keys = Config.defaultKeys

    func testVimKeys() {
        var m = KeyMatcher()
        XCTAssertEqual(m.feed(KeyChord(key: "h"), keys), .action(.prev))
        XCTAssertEqual(m.feed(KeyChord(key: "l"), keys), .action(.next))
        XCTAssertEqual(m.feed(KeyChord(key: "G"), keys), .action(.last))
    }

    func testGG() {
        var m = KeyMatcher()
        XCTAssertEqual(m.feed(KeyChord(key: "g"), keys), .waiting)
        XCTAssertEqual(m.feed(KeyChord(key: "g"), keys), .action(.first))
        XCTAssertEqual(m.pending, "")
    }

    func testBrokenSequenceFallsBackToTheSingleKey() {
        var m = KeyMatcher()
        XCTAssertEqual(m.feed(KeyChord(key: "g"), keys), .waiting)
        XCTAssertEqual(m.feed(KeyChord(key: "l"), keys), .action(.next))
        XCTAssertEqual(m.pending, "")
    }

    func testNamedKeysAndModifiers() {
        var m = KeyMatcher()
        XCTAssertEqual(m.feed(KeyChord("cmd+w")!, keys), .action(.close))
        XCTAssertEqual(m.feed(KeyChord("left")!, keys), .action(.prev))
        XCTAssertEqual(m.feed(KeyChord(key: "x"), keys), .unbound)
    }
}

final class ConfigParseTests: XCTestCase {
    func testTemplateParsesCleanlyToTheDefaults() {
        let (cfg, errors) = Config.parse(Config.template)
        XCTAssertEqual(errors, [])
        XCTAssertEqual(cfg, Config())
    }

    func testValuesAndClamps() {
        let (cfg, errors) = Config.parse("""
            background = "#fff"
            margin = -5
            prefetch = 40
            pixel_art = true
            controls_fade_ms = 1_000
            persist_zoom = false
            """)
        XCTAssertEqual(errors, [])
        XCTAssertEqual(cfg.background, RGBA(r: 1, g: 1, b: 1))
        XCTAssertEqual(cfg.margin, 0)
        XCTAssertEqual(cfg.prefetch, 8)
        XCTAssertEqual(cfg.pixelArt, .on)
        XCTAssertEqual(cfg.controlsFadeMs, 1000)
        XCTAssertFalse(cfg.persistZoom)
    }

    func testBadNumbersAreRejectedNotCrashed() {
        for bad in ["inf", "nan", "1e30", "-inf"] {
            let (cfg, errors) = Config.parse("prefetch = \(bad)\ncontrols_fade_ms = \(bad)")
            XCTAssertEqual(errors.count, 2, bad)
            XCTAssertEqual(cfg.prefetch, Config().prefetch)
        }
    }

    func testErrorsKeepTheRest() {
        let (cfg, errors) = Config.parse("""
            nonsense = 1
            background = "#zzz"
            margin = "wide"
            prefetch = 3
            """)
        XCTAssertEqual(errors, ["line 1: unknown setting nonsense", "line 2: bad colour #zzz",
                                "line 3: wrong type for margin"])
        XCTAssertEqual(cfg.prefetch, 3)
    }

    func testKeysReplaceTheActionsDefaults() {
        let (cfg, errors) = Config.parse("""
            [keys]
            next = ["n", "space"]
            first = "gg"   # still a sequence
            """)
        XCTAssertEqual(errors, [])
        XCTAssertEqual(cfg.keys[KeyChord(key: "n")], .next)
        XCTAssertEqual(cfg.keys[KeyChord("space")!], .next)
        XCTAssertNil(cfg.keys[KeyChord("right")!])
        XCTAssertNil(cfg.keys[KeyChord(key: "l")])
        XCTAssertEqual(cfg.keys[KeyChord(key: "h")], .prev)
    }

    func testUnquotedKeyIsAnErrorAndKeepsTheDefaults() {
        let (cfg, errors) = Config.parse("[keys]\nfit = 0")
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(cfg.keys[KeyChord(key: "0")], .fit)
    }

    func testOtherSectionsAreIgnored() {
        let (cfg, errors) = Config.parse("[future]\nbackground = 3")
        XCTAssertEqual(errors, [])
        XCTAssertEqual(cfg, Config())
    }
}

final class TOMLTests: XCTestCase {
    func testCommentsInsideStrings() {
        let (content, comment) = TOML.splitComment(##"background = "#1e1e1e"   # dark"##)
        XCTAssertEqual(content.trimmingCharacters(in: .whitespaces), ##"background = "#1e1e1e""##)
        XCTAssertEqual(comment, "# dark")
    }

    func testArrays() {
        XCTAssertEqual(TOML.value(#"["=", "+", ","]"#)?.strings, ["=", "+", ","])
        XCTAssertNil(TOML.value("[1, nope]"))
    }
}

final class RGBATests: XCTestCase {
    func testHex() {
        XCTAssertEqual(RGBA(hex: "#1e1e1e")?.hex, "#1e1e1e")
        XCTAssertEqual(RGBA(hex: "abc")?.hex, "#aabbcc")
        XCTAssertEqual(RGBA(hex: "#00000080")?.hex, "#00000080")
        XCTAssertNil(RGBA(hex: "#12345"))
        XCTAssertNil(RGBA(hex: "#gggggg"))
    }
}

final class ConfigFileTests: XCTestCase {
    func testChangesOneLineAndKeepsItsComment() {
        let text = "margin = 0               # px\nprefetch = 1\n\n[keys]\nmargin = \"x\"\n"
        let out = ConfigFile.setting("margin", to: "12", in: text)
        XCTAssertEqual(out, "margin = 12              # px\nprefetch = 1\n\n[keys]\nmargin = \"x\"\n")
    }

    func testAddsAMissingSettingBeforeTheFirstSection() {
        let text = "prefetch = 1\n\n[keys]\nnext = \"l\"\n"
        let out = ConfigFile.setting("margin", to: "4", in: text)
        XCTAssertEqual(out, "prefetch = 1\nmargin = 4\n\n[keys]\nnext = \"l\"\n")
        XCTAssertEqual(Config.parse(out).0.margin, 4)
    }
}

final class FolderTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("uview-tests-\(UUID().uuidString)")
        let fm = FileManager.default
        for d in ["b-folder", "A-folder", "Thing.app", ".hidden-folder"] {
            try fm.createDirectory(at: dir.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        for f in ["img10.png", "img2.png", "photo.JPG", "notes.txt", ".hidden.png"] {
            try Data().write(to: dir.appendingPathComponent(f))
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: dir)
    }

    func testBrowserListsFoldersThenImagesInFinderOrder() {
        let items = BrowserItem.list(dir)!
        XCTAssertEqual(items.map(\.url.lastPathComponent), ["A-folder", "b-folder", "img2.png", "img10.png", "photo.JPG"])
        XCTAssertEqual(items.map(\.isFolder), [true, true, false, false, false])
    }

    func testUnreadableFolderIsNil() {
        XCTAssertNil(BrowserItem.list(dir.appendingPathComponent("missing")))
    }

    func testViewerFileList() {
        XCTAssertEqual(FileList.images(in: dir).map(\.lastPathComponent), ["img2.png", "img10.png", "photo.JPG"])
        XCTAssertEqual(FileList.images(in: dir, order: SortOrder(key: .name, descending: true)).map(\.lastPathComponent),
                       ["photo.JPG", "img10.png", "img2.png"])
        let one = dir.appendingPathComponent("notes.txt")
        XCTAssertEqual(FileList.expand([one, dir]).count, 4)
    }
}

final class QuitKeyTests: XCTestCase {
    /// Only cmd+q quits and only cmd+w closes; esc goes back to the browser, q does nothing.
    func testEscNeverCloses() {
        let keys = Config.defaultKeys
        XCTAssertEqual(keys[KeyChord("esc")!], .browse)
        XCTAssertNil(keys[KeyChord("q")!])
        XCTAssertEqual(keys[KeyChord("cmd+w")!], .close)
        XCTAssertEqual(keys[KeyChord("cmd+q")!], .quit)
        XCTAssertEqual(Set(keys.filter { $0.value == .close || $0.value == .quit }.keys.map(\.cmd)), [true])
    }

    func testTemplateMatchesDefaults() {
        let (parsed, problems) = Config.parse(Config.template)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(parsed.keys, Config.defaultKeys)
    }
}
