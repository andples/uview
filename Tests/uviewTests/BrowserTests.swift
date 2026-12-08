import XCTest
@testable import uview

final class FuzzyTests: XCTestCase {
    func testSubsequenceAndMisses() {
        XCTAssertNotNil(Fuzzy.match("mpk", "Mac-Pink.jpg"))
        XCTAssertNil(Fuzzy.match("mpk", "Mac-Purple.jpg"))
        XCTAssertNil(Fuzzy.match("zz", "photo.png"))
        XCTAssertEqual(Fuzzy.match("", "x")?.positions, [])
    }

    func testSmartCase() {
        XCTAssertNotNil(Fuzzy.match("pink", "Mac-Pink.jpg"))
        XCTAssertNil(Fuzzy.match("PINK", "Mac-Pink.jpg"))
        XCTAssertNotNil(Fuzzy.match("Pink", "Mac-Pink.jpg"))
    }

    func testPrefersWordStarts() {
        // "p" should land on the P of Pink, not the p in "jpg" or a mid-word p.
        XCTAssertEqual(Fuzzy.match("mp", "Mac-Pink.jpg")?.positions, [0, 4])
        XCTAssertEqual(Fuzzy.match("ss", "Screen Shot.png")?.positions, [0, 7])
    }

    func testLookAheadNeverDropsAMatch() {
        // Jumping to the word-start "b" would leave no room for "x"; the earlier b must be used.
        XCTAssertEqual(Fuzzy.match("bx", "abx-b")?.positions, [1, 2])
    }

    func testRanking() {
        let names = ["holiday-2024.jpg", "photo-hol.png", "h_o_l.png", "Holland.png"]
        let ranked = names.compactMap { n in Fuzzy.match("hol", n).map { (n, $0.score) } }
            .sorted { $0.1 > $1.1 }.map(\.0)
        XCTAssertEqual(Set(ranked.prefix(2)), ["holiday-2024.jpg", "Holland.png"])
        XCTAssertEqual(ranked.last, "h_o_l.png")
    }

    func testUnicodeNames() {
        // Positions count Characters, so the emoji is one step, and accents don't matter.
        XCTAssertEqual(Fuzzy.match("cafe", "Café-🌅-café.png")?.positions, [0, 1, 2, 3])
        XCTAssertEqual(Fuzzy.match("🌅c", "Café-🌅-café.png")?.positions, [5, 7])
        XCTAssertEqual(Fuzzy.match("CAFÉ", "Café-🌅-CAFE.png")?.positions, [7, 8, 9, 10])
    }
}

final class FormatTests: XCTestCase {
    func testSizes() {
        XCTAssertEqual(Format.size(0), "0B")
        XCTAssertEqual(Format.size(1023), "1023B")
        XCTAssertEqual(Format.size(1536), "1.5K")
        XCTAssertEqual(Format.size(240 * 1024), "240K")
        XCTAssertEqual(Format.size(3 * 1024 * 1024 + 1), "3.0M")
    }

    func testDims() {
        XCTAssertEqual(Format.dims(CGSize(width: 1920, height: 1080)), "1920×1080")
        XCTAssertEqual(Format.dims(nil), "")
        XCTAssertEqual(Format.dims(.zero), "")
    }
}

final class CrumbTests: XCTestCase {
    func testCrumbsStartAtHome() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let c = BrowserView.crumbs(for: home.appendingPathComponent("code/uview"))
        XCTAssertEqual(c.map(\.label), ["~", "code", "uview"])
        XCTAssertEqual(BrowserView.crumbs(for: URL(fileURLWithPath: "/tmp/x")).map(\.label), ["/", "tmp", "x"])
    }

    func testChildTowardAndInside() {
        let deep = URL(fileURLWithPath: "/a/b/c/d")
        XCTAssertEqual(BrowserView.child(of: URL(fileURLWithPath: "/a"), toward: deep)?.path, "/a/b")
        XCTAssertNil(BrowserView.child(of: URL(fileURLWithPath: "/x"), toward: deep))
        XCTAssertTrue(BrowserView.isInside(deep, URL(fileURLWithPath: "/a/b")))
        XCTAssertFalse(BrowserView.isInside(URL(fileURLWithPath: "/a/bc"), URL(fileURLWithPath: "/a/b")))
        XCTAssertTrue(BrowserView.isInside(deep, URL(fileURLWithPath: "/")))
    }
}

final class TrashTests: XCTestCase {
    /// Moving to the Bin is recoverable: the file leaves, and restore puts it back with its contents.
    func testTrashAndRestore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("uview-trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.png")
        try Data("x".utf8).write(to: file)
        let (moved, failed) = Trash.move([file])
        XCTAssertEqual(failed, [])
        XCTAssertEqual(moved.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(Trash.restore(moved), [file])
        XCTAssertEqual(try Data(contentsOf: file), Data("x".utf8))
    }
}
