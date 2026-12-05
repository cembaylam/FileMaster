import Foundation

/// In-memory index of file names for ⌘S "Search Everywhere" (Rider-style). Covers the home folder (minus ~/Library,
/// dependency/build folders and most hidden folders) and /Applications. Struct-of-arrays layout (~20 bytes/entry +
/// names) so a full scan of ~500k entries per keystroke runs in a few ms across all cores. Built in parallel with
/// getattrlistbulk, cached on disk for instant availability at launch, refreshed in the background.
public final class FileIndex: @unchecked Sendable {
    public static let shared = FileIndex()

    /// Immutable index generation. Entry 0..<rootCount are the roots themselves (name = absolute path, not searchable).
    public final class Snapshot: @unchecked Sendable {
        let names: [UInt8]
        let nameStart: [UInt32]
        let nameLen: [UInt16]
        let parent: [Int32]
        let masks: [UInt64]
        let flags: [UInt8] // bit0 directory, bit1 root (not searchable)
        let depth: [UInt8]
        public let builtAt: Date
        public var count: Int { nameStart.count }

        init(names: [UInt8], nameStart: [UInt32], nameLen: [UInt16], parent: [Int32], masks: [UInt64], flags: [UInt8],
             depth: [UInt8], builtAt: Date) {
            self.names = names; self.nameStart = nameStart; self.nameLen = nameLen; self.parent = parent
            self.masks = masks; self.flags = flags; self.depth = depth; self.builtAt = builtAt
        }

        public func name(_ i: Int) -> String {
            let s = Int(nameStart[i]), n = Int(nameLen[i])
            return names.withUnsafeBufferPointer { String(decoding: UnsafeBufferPointer(rebasing: $0[s..<s + n]), as: UTF8.self) }
        }

        public func isDirectory(_ i: Int) -> Bool { flags[i] & 1 != 0 }

        public func path(_ i: Int) -> String {
            var parts: [String] = []
            var j = i
            while j >= 0 { parts.append(name(j)); j = Int(parent[j]) }
            let root = parts.removeLast()
            return parts.reversed().reduce(root) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
        }

        public func parentPath(_ i: Int) -> String { parent[i] >= 0 ? path(Int(parent[i])) : "" }
    }

    private let lock = NSLock()
    private var _snapshot: Snapshot?
    private var building = false
    public var snapshot: Snapshot? { lock.withLock { _snapshot } }
    public var isBuilding: Bool { lock.withLock { building } }

    /// Posted (on any thread) when a new snapshot is available.
    public static let didUpdate = Notification.Name("fm.fileIndexDidUpdate")

    /// ~/Library is skipped under the home root, but its cloud folders (OneDrive, Google Drive, Dropbox via File
    /// Provider; iCloud Drive) are user files, so they are roots of their own.
    public static var defaultRoots: [String] {
        let home = NSHomeDirectory()
        return [home, home + "/Library/CloudStorage", home + "/Library/Mobile Documents", "/Applications", "/System/Applications"]
    }

    static let skipNames: Set<String> = [
        "node_modules", ".git", ".svn", ".hg", ".Trash", "DerivedData", ".build", "Pods", "__pycache__", ".gradle",
        ".DS_Store", ".venv", "venv", ".tox", ".next", ".nuxt", ".turbo", ".pnpm-store",
    ]
    /// Hidden folders that hold user-edited files are still indexed.
    static let hiddenAllow: Set<String> = [".config", ".ssh", ".claude", ".github", ".vscode", ".idea"]

    // MARK: Building

    /// Load the disk cache (if any) synchronously-fast, then rebuild in the background.
    public func start(cacheURL: URL) {
        DispatchQueue.global(qos: .utility).async {
            if self.snapshot == nil, let s = Self.load(cacheURL) {
                self.publish(s)
            }
            self.rebuild(cacheURL: cacheURL)
        }
    }

    /// Rebuild if older than `maxAge` (called when the search opens).
    public func refreshIfStale(cacheURL: URL, maxAge: TimeInterval = 600) {
        guard let s = snapshot else { return }
        if Date().timeIntervalSince(s.builtAt) > maxAge {
            DispatchQueue.global(qos: .utility).async { self.rebuild(cacheURL: cacheURL) }
        }
    }

    public func rebuild(cacheURL: URL?, roots: [String] = FileIndex.defaultRoots) {
        let begin: Bool = lock.withLock {
            if building { return false }
            building = true
            return true
        }
        guard begin else { return }
        let s = Self.build(roots: roots)
        lock.withLock { building = false }
        publish(s)
        if let cacheURL { Self.save(s, to: cacheURL) }
    }

    private func publish(_ s: Snapshot) {
        lock.withLock { _snapshot = s }
        NotificationCenter.default.post(name: Self.didUpdate, object: nil)
    }

    public static func build(roots: [String]) -> Snapshot {
        var names: [UInt8] = []
        var nameStart: [UInt32] = []
        var nameLen: [UInt16] = []
        var parent: [Int32] = []
        var masks: [UInt64] = []
        var flags: [UInt8] = []
        var depth: [UInt8] = []
        names.reserveCapacity(8 << 20)

        func add(_ name: String, parent p: Int, dir: Bool, root: Bool, d: Int) {
            let bytes = Array(name.utf8.prefix(Int(UInt16.max)))
            nameStart.append(UInt32(names.count))
            nameLen.append(UInt16(bytes.count))
            names.append(contentsOf: bytes)
            parent.append(Int32(p))
            masks.append(Matcher.mask(bytes))
            flags.append((dir ? 1 : 0) | (root ? 2 : 0))
            depth.append(UInt8(min(d, 255)))
        }

        // Breadth-first, one level at a time; each level's directories are listed in parallel.
        var level: [(index: Int, path: String)] = []
        for r in roots where FileManager.default.fileExists(atPath: r) {
            add(r, parent: -1, dir: true, root: true, d: 0)
            level.append((nameStart.count - 1, r))
        }
        let home = NSHomeDirectory()
        let skipPaths: Set<String> = [home + "/Library", home + "/.Trash"]
        var d = 1
        while !level.isEmpty {
            let dirs = level
            var listed = [[FileEntry]?](repeating: nil, count: dirs.count)
            listed.withUnsafeMutableBufferPointer { out in
                let base = out.baseAddress!
                DispatchQueue.concurrentPerform(iterations: dirs.count) { k in
                    (base + k).initialize(to: try? DirLister.list(dirs[k].path))
                }
            }
            var next: [(Int, String)] = []
            for (k, entries) in listed.enumerated() {
                guard let entries else { continue }
                let (pi, ppath) = dirs[k]
                for e in entries {
                    if skipNames.contains(e.name) { continue }
                    let hidden = e.isHidden
                    let isDir = e.kind == .directory
                    add(e.name, parent: pi, dir: isDir || e.isDirectoryLike, root: false, d: d)
                    guard isDir, !Walker.packageExtensions.contains(e.extensionLowercased) else { continue }
                    if hidden && !hiddenAllow.contains(e.name) { continue }
                    let child = ppath == "/" ? "/" + e.name : ppath + "/" + e.name
                    if skipPaths.contains(child) { continue }
                    next.append((nameStart.count - 1, child))
                }
            }
            level = next
            d += 1
        }
        return Snapshot(names: names, nameStart: nameStart, nameLen: nameLen, parent: parent, masks: masks,
                        flags: flags, depth: depth, builtAt: Date())
    }

    // MARK: Disk cache (raw arrays; ~15 MB for 500k entries, loads in tens of ms)

    private static let magic: UInt32 = 0x464D_4958 // "FMIX"
    private static let version: UInt32 = 1

    static func save(_ s: Snapshot, to url: URL) {
        var data = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { data.append(contentsOf: $0) } }
        func putArray<T>(_ a: [T]) { put(UInt64(a.count)); a.withUnsafeBytes { data.append(contentsOf: $0) } }
        put(magic); put(version); put(s.builtAt.timeIntervalSince1970)
        putArray(s.names); putArray(s.nameStart); putArray(s.nameLen); putArray(s.parent)
        putArray(s.masks); putArray(s.flags); putArray(s.depth)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func load(_ url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return data.withUnsafeBytes { raw -> Snapshot? in
            var o = 0
            func get<T>(_: T.Type) -> T? {
                guard o + MemoryLayout<T>.size <= raw.count else { return nil }
                defer { o += MemoryLayout<T>.size }
                return raw.loadUnaligned(fromByteOffset: o, as: T.self)
            }
            func getArray<T>(_: T.Type) -> [T]? {
                guard let n = get(UInt64.self).map(Int.init), o + n * MemoryLayout<T>.stride <= raw.count else { return nil }
                let a = [T](unsafeUninitializedCapacity: n) { buf, count in
                    memcpy(buf.baseAddress!, raw.baseAddress! + o, n * MemoryLayout<T>.stride)
                    count = n
                }
                o += n * MemoryLayout<T>.stride
                return a
            }
            guard get(UInt32.self) == magic, get(UInt32.self) == version, let t = get(Double.self),
                  let names = getArray(UInt8.self), let ns = getArray(UInt32.self), let nl = getArray(UInt16.self),
                  let p = getArray(Int32.self), let m = getArray(UInt64.self), let f = getArray(UInt8.self),
                  let d = getArray(UInt8.self), [nl.count, p.count, m.count, f.count, d.count].allSatisfy({ $0 == ns.count })
            else { return nil }
            return Snapshot(names: names, nameStart: ns, nameLen: nl, parent: p, masks: m, flags: f, depth: d,
                            builtAt: Date(timeIntervalSince1970: t))
        }
    }

    // MARK: Searching

    public struct Result: Sendable {
        public let index: Int
        public let score: Int
    }

    /// Incremental search state: when the next query extends this one, only the previous matches are rescanned.
    public final class Session: @unchecked Sendable {
        public let snapshot: Snapshot
        var lastQuery: [UInt8] = []
        var lastDirParts: [[UInt8]] = []
        var candidates: [Int32]?
        private var progressParts: [[UInt8]] = []
        private var progress: [UInt8] = []
        public init(snapshot: Snapshot) { self.snapshot = snapshot }

        /// For every entry: how many folder parts of `parts` its path (itself included, if a folder) matches in order,
        /// one part per folder name (substring or camel humps: `fm` → FileMaster). One linear pass (parents precede
        /// children in the BFS order), cached per parts.
        func folderProgress(_ parts: [[UInt8]]) -> [UInt8] {
            if parts == progressParts, !progress.isEmpty { return progress }
            let s = snapshot
            let masks = parts.map(Matcher.mask)
            var prog = [UInt8](repeating: 0, count: s.count)
            s.names.withUnsafeBufferPointer { names in
                for i in 0..<s.count {
                    let p = Int(s.parent[i])
                    var k = p >= 0 ? Int(prog[p]) : 0
                    if k < parts.count, s.flags[i] & 1 != 0 {
                        let st = Int(s.nameStart[i])
                        let name = UnsafeBufferPointer(rebasing: names[st..<st + Int(s.nameLen[i])])
                        if s.flags[i] & 2 != 0 { // root: absolute path, match component by component
                            var from = 0
                            for c in 0...name.count where c == name.count || name[c] == 0x2F {
                                let comp = UnsafeBufferPointer(rebasing: name[from..<c])
                                if k < parts.count, Matcher.folderMatches(comp, parts[k]) { k += 1 }
                                from = c + 1
                            }
                        } else if s.masks[i] & masks[k] == masks[k], Matcher.folderMatches(name, parts[k]) {
                            k += 1
                        }
                    }
                    prog[i] = UInt8(k)
                }
            }
            progressParts = parts
            progress = prog
            return prog
        }
    }

    /// Ranked top `limit` matches plus the total match count. `query` may contain `/`: the last part matches the
    /// name, earlier parts must appear (in order, case-insensitive) in the parent path, e.g. `fm/docs/road`.
    public static func search(_ session: Session, query: String, limit: Int = 300) -> (results: [Result], total: Int) {
        let s = session.snapshot
        var parts = query.split(separator: "/", omittingEmptySubsequences: true).map { Matcher.prepare(String($0)) }
        parts.removeAll { $0.isEmpty }
        guard let q = parts.last else { return ([], 0) }
        let dirParts = Array(parts.dropLast())
        let qmask = Matcher.mask(q)

        // Narrow from the previous matches when this query extends the last one (same folder filters or more).
        let extendsLast = session.candidates != nil && q.starts(with: session.lastQuery)
            && dirParts.starts(with: session.lastDirParts) && !session.lastQuery.isEmpty
        let source = extendsLast ? session.candidates : nil

        let total = source?.count ?? s.count
        let chunk = 8192
        let chunks = (total + chunk - 1) / chunk
        var perChunk = [[(Int32, Int32)]](repeating: [], count: chunks)
        s.names.withUnsafeBufferPointer { names in
            s.nameStart.withUnsafeBufferPointer { starts in
            s.nameLen.withUnsafeBufferPointer { lens in
            s.masks.withUnsafeBufferPointer { masks in
            s.flags.withUnsafeBufferPointer { flags in
            s.depth.withUnsafeBufferPointer { depth in
                perChunk.withUnsafeMutableBufferPointer { out in
                    let outBase = out.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: chunks) { c in
                        var found: [(Int32, Int32)] = []
                        let lo = c * chunk, hi = min(total, lo + chunk)
                        for k in lo..<hi {
                            let i = source.map { Int($0[k]) } ?? k
                            if masks[i] & qmask != qmask || flags[i] & 2 != 0 { continue }
                            let st = Int(starts[i])
                            let name = UnsafeBufferPointer(rebasing: names[st..<st + Int(lens[i])])
                            guard var score = Matcher.score(name, q) else { continue }
                            score -= Int(depth[i]) * 3
                            found.append((Int32(clamping: score), Int32(i)))
                        }
                        (outBase + c).initialize(to: found)
                    }
                }
            }}}}}
        }
        var all = perChunk.flatMap { $0 }
        if !dirParts.isEmpty {
            let progress = session.folderProgress(dirParts)
            let need = UInt8(dirParts.count)
            all = all.filter { progress[Int(s.parent[Int($0.1)])] == need }
        }
        session.lastQuery = q
        session.lastDirParts = dirParts
        session.candidates = all.map(\.1)
        let top = all.count > limit * 4 ? partialTop(all, limit) : all.sorted(by: better)
        return (top.prefix(limit).map { Result(index: Int($0.1), score: Int($0.0)) }, all.count)
    }

    private static func better(_ a: (Int32, Int32), _ b: (Int32, Int32)) -> Bool {
        a.0 != b.0 ? a.0 > b.0 : a.1 < b.1
    }

    /// Top-k without sorting everything: threshold by a k-th score estimate, then sort the survivors.
    private static func partialTop(_ a: [(Int32, Int32)], _ k: Int) -> [(Int32, Int32)] {
        var scores = a.map(\.0)
        // nth_element via select on a copy (expected O(n)).
        let kth = select(&scores, a.count - k)
        return a.filter { $0.0 >= kth }.sorted(by: better)
    }

    private static func select(_ a: inout [Int32], _ n: Int) -> Int32 {
        var lo = 0, hi = a.count - 1
        while lo < hi {
            let pivot = a[(lo + hi) / 2]
            var i = lo, j = hi
            while i <= j {
                while a[i] < pivot { i += 1 }
                while a[j] > pivot { j -= 1 }
                if i <= j { a.swapAt(i, j); i += 1; j -= 1 }
            }
            if n <= j { hi = j } else if n >= i { lo = i } else { return a[n] }
        }
        return a[n]
    }
}

/// Rider-style name matching: exact > prefix > substring (word start beats middle) > word/camel-hump initials
/// ("fbv" → FunctionBarView, "fun bar" → function_bar) > plain subsequence. Within a tier, shorter names and
/// tighter matches win. ASCII case-insensitive; other bytes compare exactly.
public enum Matcher {
    @inline(__always) static func lower(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c | 0x20 : c }

    public static func prepare(_ q: String) -> [UInt8] { q.utf8.filter { $0 != 0x20 }.map(lower) }

    @inline(__always) static func bit(_ c: UInt8) -> UInt64 {
        let l = lower(c)
        switch l {
        case 0x61...0x7A: return 1 << UInt64(l - 0x61)
        case 0x30...0x39: return 1 << UInt64(26 + l - 0x30)
        case 0x2E: return 1 << 36
        case 0x5F: return 1 << 37
        case 0x2D: return 1 << 38
        case 0x80...: return 1 << 40
        default: return 1 << 39
        }
    }

    static func mask(_ bytes: [UInt8]) -> UInt64 { bytes.reduce(0) { $0 | bit($1) } }

    @inline(__always) static func isSep(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x5F || c == 0x2D || c == 0x2E || c == 0x2F || c == 0x28 || c == 0x5B
    }

    /// Word start: first char, after a separator, a lower→Upper camel hump, or letter↔digit boundary.
    @inline(__always) static func isWordStart(_ n: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
        if i == 0 { return true }
        let p = n[i - 1], c = n[i]
        if isSep(p) { return !isSep(c) }
        let pl = p >= 0x61 && p <= 0x7A, cu = c >= 0x41 && c <= 0x5A
        if pl && cu { return true }
        let pd = p >= 0x30 && p <= 0x39, cd = c >= 0x30 && c <= 0x39
        return pd != cd && isAlnum(p) && isAlnum(c)
    }

    @inline(__always) static func isAlnum(_ c: UInt8) -> Bool {
        let l = lower(c)
        return (l >= 0x61 && l <= 0x7A) || (c >= 0x30 && c <= 0x39)
    }

    public static func score(_ n: UnsafeBufferPointer<UInt8>, _ q: [UInt8]) -> Int? {
        let len = n.count, ql = q.count
        guard ql > 0, ql <= len else { return ql == 0 ? 0 : nil }
        let lengthPenalty = min(len, 200)

        // Substring (exact/prefix/word-start/middle).
        if let at = find(n, q) {
            if at == 0 && ql == len { return 1_000_000 }
            if at == 0 {
                // "readme" on README.md ranks like exact when only the extension differs.
                let extOnly = n[ql] == 0x2E
                return (extOnly ? 950_000 : 800_000) - lengthPenalty
            }
            return (isWordStart(n, at) ? 600_000 : 450_000) - lengthPenalty - min(at, 100)
        }
        // Word / camel-hump initials.
        if let gaps = humps(n, q, positions: nil) {
            return 300_000 - lengthPenalty - gaps * 4
        }
        // Plain subsequence, scored by how clustered it is. At most 3 separate runs: letters scattered across a
        // long name ("toplama" in GetLeftOperandDisplayNamesParameter) are noise, not a match. A constant limit
        // keeps matching prefix-closed, which the incremental narrowing relies on.
        var qi = 0, first = -1, last = 0, runs = 0, prev = -2
        for i in 0..<len where lower(n[i]) == q[qi] {
            if first < 0 { first = i }
            if prev != i - 1 { runs += 1; if runs > 3 { return nil } }
            prev = i; last = i
            qi += 1
            if qi == ql { return 100_000 - lengthPenalty - (last - first) * 2 - runs * 20 }
        }
        return nil
    }

    /// Case-insensitive substring search.
    static func find(_ n: UnsafeBufferPointer<UInt8>, _ q: [UInt8]) -> Int? {
        let len = n.count, ql = q.count
        guard ql <= len else { return nil }
        let q0 = q[0]
        var i = 0
        while i <= len - ql {
            if lower(n[i]) == q0 {
                var k = 1
                while k < ql && lower(n[i + k]) == q[k] { k += 1 }
                if k == ql { return i }
            }
            i += 1
        }
        return nil
    }

    /// Each query char either continues the current run or starts at a later word start. Backtracks (bounded), so
    /// "fbarv" still finds Function|Bar|View. Returns the number of skipped word starts (lower is tighter).
    static func humps(_ n: UnsafeBufferPointer<UInt8>, _ q: [UInt8], positions: UnsafeMutablePointer<Int>?) -> Int? {
        var budget = 2000
        func go(_ qi: Int, _ from: Int, _ inRun: Bool, _ gaps: Int) -> Int? {
            if qi == q.count { return gaps }
            budget -= 1
            if budget < 0 { return nil }
            // Continue the run.
            if inRun, from < n.count, lower(n[from]) == q[qi] {
                positions?[qi] = from
                if let g = go(qi + 1, from + 1, true, gaps) { return g }
            }
            // Jump to a later word start.
            var skipped = 0
            var i = from
            while i < n.count {
                if isWordStart(n, i) {
                    if lower(n[i]) == q[qi] {
                        positions?[qi] = i
                        if let g = go(qi + 1, i + 1, true, gaps + skipped) { return g }
                    }
                    skipped += 1
                }
                i += 1
            }
            return nil
        }
        return go(0, 0, false, 0)
    }

    /// Byte offsets of the matched characters, replaying the winning tier (for highlighting the top rows).
    public static func positions(_ name: String, _ q: [UInt8]) -> [Int] {
        let bytes = Array(name.utf8)
        guard !q.isEmpty else { return [] }
        return bytes.withUnsafeBufferPointer { n -> [Int] in
            if let at = find(n, q) { return Array(at..<at + q.count) }
            var pos = [Int](repeating: 0, count: q.count)
            let ok = pos.withUnsafeMutableBufferPointer { humps(n, q, positions: $0.baseAddress) != nil }
            if ok { return pos }
            var out: [Int] = []
            var qi = 0
            for i in 0..<n.count where qi < q.count && lower(n[i]) == q[qi] { out.append(i); qi += 1 }
            return out
        }
    }

    /// A folder-filter part matches a folder name: substring or camel humps.
    static func folderMatches(_ n: UnsafeBufferPointer<UInt8>, _ q: [UInt8]) -> Bool {
        !n.isEmpty && (find(n, q) != nil || humps(n, q, positions: nil) != nil)
    }

    /// Every part appears in `path`, in order (case-insensitive).
    static func containsInOrder(_ path: [UInt8], _ parts: [[UInt8]]) -> Bool {
        path.withUnsafeBufferPointer { p in
            var from = 0
            for part in parts {
                guard from <= p.count,
                      let at = find(UnsafeBufferPointer(rebasing: p[from...]), part) else { return false }
                from += at + part.count
            }
            return true
        }
    }
}
