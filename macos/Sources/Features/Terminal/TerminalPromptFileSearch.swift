import Darwin
import Foundation

/// NSTextView reports UTF-16 ranges. A mention ends at a collapsed caret and
/// must start a word, so editing an email address or moving inside an existing
/// path never replaces trailing text.
struct TerminalPromptMention: Equatable, Sendable {
    let range: NSRange
    let query: String
    let needsSpace: Bool

    init?(text: String, selection: NSRange) {
        let value = text as NSString
        let end = selection.location
        guard selection.length == 0, end > 0, end <= value.length else { return nil }
        if end < value.length {
            guard let next = UnicodeScalar(value.character(at: end)),
                  CharacterSet.whitespacesAndNewlines.contains(next) else { return nil }
        }
        let start = max(0, end - Int(MAXPATHLEN))
        let token = value.range(
            of: "@", options: .backwards, range: NSRange(location: start, length: end - start)
        )
        guard token.location != NSNotFound else { return nil }
        if token.location > 0 {
            guard let previous = UnicodeScalar(value.character(at: token.location - 1)),
                  Self.boundaries.contains(previous) else { return nil }
        }
        let range = NSRange(location: token.location, length: end - token.location)
        let word = value.substring(with: range)
        guard word.rangeOfCharacter(from: Self.disallowed) == nil else { return nil }
        self.range = range
        self.query = String(word.dropFirst(word.hasPrefix("@./") ? 3 : 1))
        self.needsSpace = end == value.length
    }

    private static let boundaries = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "([（【:：,，"))
    private static let disallowed = CharacterSet.whitespacesAndNewlines
        .union(.controlCharacters).union(CharacterSet(charactersIn: "\"\\"))
}

/// One bounded index per active mention. The actor owns all disk work and
/// ranking, and is released when the mention is dismissed or the pane changes.
actor TerminalPromptFileSearch {
    private let directory: URL
    private var paths: [String]?
    private static let limit = 20_000
    private static let ignored = Set([
        ".git", "node_modules", "DerivedData", "Pods", "build", "dist",
        "target", "zig-out", "venv", "__pycache__"
    ])

    init(directory: URL) {
        self.directory = directory
    }

    func matches(_ query: String) throws -> [String] {
        try Task.checkCancellation()
        if paths == nil { paths = try Self.index(in: directory) }
        guard let paths else { return [] }
        return try Self.rank(paths, query: query)
    }

    static func rank(_ paths: [String], query: String) throws -> [String] {
        let key = query.lowercased()
        var results: [(path: String, rank: Int)] = []
        for (index, path) in paths.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let lower = path.lowercased()
            guard key.isEmpty || lower.contains(key) else { continue }
            let name = lower.split(separator: "/").last ?? ""
            let rank: Int
            if key.isEmpty {
                rank = lower.contains("/") ? 1 : 0
            } else if name == key {
                rank = 0
            } else if name.hasPrefix(key) {
                rank = 1
            } else if name.contains(key) {
                rank = 2
            } else {
                rank = 3
            }
            let position = results.firstIndex {
                rank < $0.rank || (rank == $0.rank && path < $0.path)
            } ?? results.count
            guard position < 5 else { continue }
            results.insert((path, rank), at: position)
            if results.count > 5 { results.removeLast() }
        }
        return results.map(\.path)
    }

    private typealias IO = FlashFileBrowserDescriptorIO

    private static func visible(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !ignored.contains(name) &&
            name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    static func index(in directory: URL) throws -> [String] {
        guard directory.isFileURL, directory.host?.isEmpty != false || directory.host == "localhost" else { return [] }
        let root = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw IO.currentPOSIXError() }
        defer { Darwin.close(root) }
        if let gitFiles = try FlashGitReader.files(in: directory) {
            // Git can include deleted files, symlinks and submodules. Walk
            // only candidate paths beneath the original directory descriptor.
            var seen = Set<String>()
            var files: [String] = []
            for path in gitFiles.prefix(limit) {
                try Task.checkCancellation()
                guard path.utf8.count < MAXPATHLEN,
                      path.components(separatedBy: "/").allSatisfy(visible),
                      seen.insert(path).inserted, isFile(path, beneath: root) else { continue }
                files.append(path)
            }
            return files
        }

        // Opening @ in a fresh shell must not recursively scan a user's home
        // directory, other users' folders or mounted volumes.
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let rootPath = IO.canonicalPath(for: root)
        let shallow = ["/", "/Users", "/Volumes", home].contains(rootPath ?? "/")
        var remaining = limit
        var result: [String] = []
        try walk(root, prefix: "", depth: shallow ? 0 : 12, remaining: &remaining, files: &result)
        return result
    }

    private static func isFile(_ path: String, beneath root: Int32) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        let fd = parent.isEmpty ? root : Darwin.openat(
            root, parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_RESOLVE_BENEATH | O_CLOEXEC
        )
        guard fd >= 0 else { return false }
        defer { if fd != root { Darwin.close(fd) } }
        guard let info = IO.entryMetadata(named: (path as NSString).lastPathComponent, in: fd) else { return false }
        return info.st_mode & S_IFMT == S_IFREG && info.st_flags & UInt32(UF_HIDDEN) == 0
    }

    private enum Scan: Error { case full }

    private static func walk(
        _ fd: Int32, prefix: String, depth: Int, remaining: inout Int, files: inout [String]
    ) throws {
        var children: [String] = []
        do {
            try IO.forEachDirectoryEntry(in: fd) { name in
                try Task.checkCancellation()
                guard remaining > 0 else { throw Scan.full }
                remaining -= 1
                guard visible(name), let info = IO.entryMetadata(named: name, in: fd),
                      info.st_flags & UInt32(UF_HIDDEN) == 0 else { return }
                switch info.st_mode & S_IFMT {
                case S_IFREG: files.append(prefix + name)
                case S_IFDIR where depth > 0: children.append(name)
                default: break
                }
            }
        } catch Scan.full { return }
        for name in children.sorted() {
            guard remaining > 0 else { break }
            try Task.checkCancellation()
            let child = Darwin.openat(
                fd, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_RESOLVE_BENEATH | O_CLOEXEC
            )
            guard child >= 0 else { continue }
            defer { Darwin.close(child) }
            do {
                try walk(child, prefix: prefix + name + "/", depth: depth - 1, remaining: &remaining, files: &files)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // An unreadable child should not hide accessible siblings.
                continue
            }
        }
    }
}
