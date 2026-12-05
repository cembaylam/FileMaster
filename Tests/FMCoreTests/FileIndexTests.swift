import Foundation
import Testing
@testable import FMCore

@Suite struct MatcherTests {
    func score(_ name: String, _ q: String) -> Int? {
        Array(name.utf8).withUnsafeBufferPointer { Matcher.score($0, Matcher.prepare(q)) }
    }

    @Test func tiersRankExactPrefixSubstringHumpsSubsequence() {
        let exact = score("readme", "readme")!
        let extOnly = score("README.md", "readme")!
        let prefix = score("readme-old.txt", "readme")!
        let wordStart = score("old_readme.txt", "readme")!
        let middle = score("xreadmex", "readme")!
        let humps = score("FunctionBarView.swift", "fbv")!
        let subseq = score("fabulous_vibe", "fbv") // f…b…v, but b is not a word start
        #expect(exact > extOnly && extOnly > prefix && prefix > wordStart && wordStart > middle && middle > humps)
        #expect(subseq != nil && humps > subseq!)
        #expect(score("FunctionBarView.swift", "funbarv") != nil)
        #expect(score("abc", "abd") == nil)
        #expect(score("GetLeftOperandDisplayNamesParameter.cs", "toplama") == nil) // scattered letters
        #expect(score("readme.md", "rdm") != nil)
    }

    @Test func positionsForHighlighting() {
        #expect(Matcher.positions("FunctionBarView", Matcher.prepare("fbv")) == [0, 8, 11])
        #expect(Matcher.positions("ROADMAP.md", Matcher.prepare("road")) == [0, 1, 2, 3])
    }

    @Test func indexSearchNarrowsIncrementally() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fm-index-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/docs/node_modules", withIntermediateDirectories: true)
        for f in ["docs/ROADMAP.md", "docs/readme.md", "notes.txt", "docs/node_modules/roadmap.js"] {
            FileManager.default.createFile(atPath: root + "/" + f, contents: Data())
        }
        let snap = FileIndex.build(roots: [root])
        let session = FileIndex.Session(snapshot: snap)
        #expect(FileIndex.search(session, query: "ro").total == 1) // node_modules is skipped
        let r = FileIndex.search(session, query: "road")
        #expect(r.results.map { snap.name($0.index) } == ["ROADMAP.md"])
        #expect(snap.path(r.results[0].index).hasSuffix("/docs/ROADMAP.md"))
        #expect(FileIndex.search(session, query: "docs/read").total == 1)
        #expect(FileIndex.search(session, query: "zzz/read").total == 0)
    }

    @Test func liveUpdatesSeeNewAndDeletedFiles() async throws {
        // realpath: FSEvents reports /private/var/... for the temp folder.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fm-live-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: tmp + "/docs", withIntermediateDirectories: true)
        let root = String(cString: realpath(tmp, nil)) // /private/var/…, as FSEvents reports it
        defer { try? FileManager.default.removeItem(atPath: root) }
        FileManager.default.createFile(atPath: root + "/docs/old-notes.txt", contents: Data())

        let index = FileIndex()
        index.rebuild(cacheURL: nil, roots: [root])
        index.startWatching(roots: [root])
        try await Task.sleep(for: .milliseconds(300))

        func count(_ q: String) -> Int {
            guard let s = index.snapshot else { return -1 }
            return FileIndex.search(FileIndex.Session(snapshot: s), query: q).total
        }
        #expect(count("oldnotes") == 1)

        FileManager.default.createFile(atPath: root + "/docs/brand-new-report.md", contents: Data())
        try FileManager.default.createDirectory(atPath: root + "/fresh-folder/inner", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root + "/fresh-folder/inner/deep-file.swift", contents: Data())
        try FileManager.default.removeItem(atPath: root + "/docs/old-notes.txt")

        for _ in 0..<40 where count("brandnewreport") != 1 || count("deepfile") != 1 || count("oldnotes") != 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(count("brandnewreport") == 1)
        #expect(count("freshfolder") == 1)
        #expect(count("deepfile") == 1)
        #expect(count("oldnotes") == 0)
    }
}

