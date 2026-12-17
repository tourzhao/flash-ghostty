import Darwin
import Foundation

enum FlashGitError: Error, LocalizedError {
    case unavailable, unsafeRepository, tooLarge, timedOut, failed, unsupportedPath

    var errorDescription: String? {
        switch self {
        case .unavailable: "Git is unavailable. Install the macOS command line tools."
        case .unsafeRepository: "This repository uses unsupported Git storage."
        case .tooLarge: "This result is too large to preview."
        case .timedOut: "Git took too long. Try refreshing."
        case .failed: "Git could not read this working tree. Try refreshing."
        case .unsupportedPath: "A path cannot be safely displayed."
        }
    }
}

struct FlashGitChange: Identifiable, Hashable, Sendable {
    enum Section: String, CaseIterable, Sendable {
        case conflict = "Conflicts"
        case staged = "Staged"
        case unstaged = "Unstaged"
        case untracked = "Untracked"
    }

    struct ID: Hashable, Sendable {
        let section: Section
        let path: String
    }

    let section: Section
    let path: String
    let code: Character
    let original: String?

    var id: ID { ID(section: section, path: path) }
    var displayPath: String { original.map { $0 + " → " + path } ?? path }

    /// v1 -z returns raw names, with destination before source for renames.
    /// A partially staged file has distinct index and worktree patches.
    static func parse(_ data: Data) throws -> [Self] {
        var records = data.split(separator: 0).makeIterator()
        var changes: [Self] = []
        while let record = records.next() {
            guard changes.count < 20_000 else { throw FlashGitError.tooLarge }
            guard record.count > 3, record[record.startIndex + 2] == 32,
                  let xy = String(data: record.prefix(2), encoding: .ascii),
                  let x = xy.first, let y = xy.last else { throw FlashGitError.failed }
            let path = try FlashGitReader.path(record.dropFirst(3))
            var original: String?
            if xy.contains("R") || xy.contains("C") {
                guard let name = records.next() else { throw FlashGitError.failed }
                original = try FlashGitReader.path(name)
            }
            if xy == "??" {
                changes.append(Self(section: .untracked, path: path, code: "?", original: nil))
            } else if xy.contains("U") || xy == "AA" || xy == "DD" {
                changes.append(Self(section: .conflict, path: path, code: "U", original: nil))
            } else {
                if x != " " {
                    changes.append(Self(section: .staged, path: path, code: x, original: original))
                }
                if y != " " {
                    changes.append(Self(section: .unstaged, path: path, code: y, original: x == " " ? original : nil))
                }
            }
        }
        return changes
    }
}

/// Background-only queries. The user selects files, never Git flags or commands.
struct FlashGitReader: Sendable {
    struct Status: Sendable {
        let branchName: String?
        let sections: [FlashGitChange.Section: [FlashGitChange]]
        let changedFileCount: Int

        init(head: String, changes: [FlashGitChange]) {
            let value = head.trimmingCharacters(in: .newlines)
            let prefix = "ref: refs/heads/"
            let name = String(value.dropFirst(prefix.count))
            if value.hasPrefix(prefix), !name.isEmpty,
               name.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil {
                branchName = name
            } else if [40, 64].contains(value.utf8.count), value.allSatisfy(\.isHexDigit) {
                branchName = "Detached · " + value.prefix(8)
            } else {
                branchName = nil
            }
            // Group once on the reader queue, not on every SwiftUI update.
            sections = Dictionary(grouping: changes, by: \.section)
            // A partially staged path has two patches, but is still one file.
            changedFileCount = Set(changes.map(\.path)).count
        }
    }

    let root: URL
    let metadata: URL
    private let common: URL
    private static let listLimit = 2 * 1024 * 1024
    private static let patchLimit = 256 * 1024

    init?(directory: URL) throws {
        guard let root = FlashProjectRoot.resolve(directory),
              let metadata = FlashProjectRoot.gitDirectory(at: root) else { return nil }
        self.root = root
        self.metadata = metadata
        let link = metadata.appendingPathComponent("commondir", isDirectory: false)
        if try Self.hasType(link, S_IFREG) {
            let path = try Self.smallFile(link).trimmingCharacters(in: .newlines)
            guard !path.isEmpty else { throw FlashGitError.unsafeRepository }
            common = URL(fileURLWithPath: path, isDirectory: true, relativeTo: metadata).absoluteURL.standardizedFileURL
        } else {
            common = metadata
        }
        guard metadata.resolvingSymlinksInPath().path == metadata.path,
              common.resolvingSymlinksInPath().path == common.path else {
            throw FlashGitError.unsafeRepository
        }
        try validateStorage()
    }

    /// A plain gitfile must not point the viewer at an unrelated checkout.
    /// Linked worktrees have a reciprocal pointer. Submodules store their
    /// metadata under an enclosing project's .git/modules directory.
    private func validateStorage() throws {
        let marker = root.appendingPathComponent(".git", isDirectory: false)
        if common.path != metadata.path {
            guard metadata.deletingLastPathComponent().path == common.appendingPathComponent("worktrees").path else {
                throw FlashGitError.unsafeRepository
            }
            let backlink = try Self.smallFile(metadata.appendingPathComponent("gitdir", isDirectory: false))
                .trimmingCharacters(in: .newlines)
            let target = URL(fileURLWithPath: backlink, isDirectory: false, relativeTo: metadata)
            guard target.standardizedFileURL.path == marker.standardizedFileURL.path else {
                throw FlashGitError.unsafeRepository
            }
        } else if metadata.path != marker.path {
            var parent = root.deletingLastPathComponent()
            while parent.path != "/" {
                if metadata.path.hasPrefix(parent.path + "/.git/modules/") { return }
                parent.deleteLastPathComponent()
            }
            throw FlashGitError.unsafeRepository
        }
    }

    static func files(in directory: URL) throws -> [String]? {
        guard let reader = try Self(directory: directory) else { return nil }
        let result = try reader.query(
            ["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", "."],
            from: directory.resolvingSymlinksInPath().standardizedFileURL
        )
        return try result.split(separator: 0).map { try path($0) }
    }

    func status() throws -> Status {
        let head = try Self.smallFile(metadata.appendingPathComponent("HEAD", isDirectory: false))
        let data = try query([
            "status", "--porcelain=v1", "-z", "--untracked-files=all",
            "--ignore-submodules=all", "--find-renames"
        ], head: head)
        return Status(head: head, changes: try FlashGitChange.parse(data))
    }

    /// References always name a current worktree file, never a blob from
    /// the index. Check the path again when the user selects the paperclip.
    func referenceURL(for change: FlashGitChange) -> URL? {
        guard change.code != "D",
              change.path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              (try? Self.path(Data(change.path.utf8))) != nil else { return nil }
        let fd = openFile(change.path)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return root.appendingPathComponent(change.path, isDirectory: false)
    }

    func diff(_ change: FlashGitChange) throws -> String {
        _ = try Self.path(Data(change.path.utf8))
        if let original = change.original { _ = try Self.path(Data(original.utf8)) }
        if change.section == .untracked { return try newFile(change.path) }
        var args = [
            "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--ignore-submodules=all",
            "--find-renames", "--unified=3"
        ]
        if change.section == .staged { args.append("--cached") }
        args.append("--")
        if let original = change.original { args.append(original) }
        args.append(change.path)
        let data = try query(args, limit: Self.patchLimit)
        if data.isEmpty { return "No textual changes." }
        guard let text = String(data: data, encoding: .utf8) else { return "Binary or non-UTF-8 file." }
        return text
    }

    fileprivate static func path(_ record: Data) throws -> String {
        guard let path = String(data: record, encoding: .utf8), !path.isEmpty,
              !path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." || $0.lowercased() == ".git" })
        else {
            throw FlashGitError.unsupportedPath
        }
        return path
    }

    /// Never follow an untracked symlink, including a replaced parent folder.
    /// The descriptor also prevents a rename from swapping out a validated file.
    private func openFile(_ path: String) -> Int32 {
        let base = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard base >= 0 else { return -1 }
        defer { close(base) }
        return openat(base, path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_RESOLVE_BENEATH | O_NOFOLLOW_ANY)
    }

    private func newFile(_ path: String) throws -> String {
        let fd = openFile(path)
        guard fd >= 0 else { return "Cannot preview a symlink or an unavailable file." }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return "Only regular files can be previewed."
        }
        guard info.st_size <= Self.patchLimit else { throw FlashGitError.tooLarge }
        let bytes = try handle.read(upToCount: Self.patchLimit + 1) ?? Data()
        guard bytes.count <= Self.patchLimit else { throw FlashGitError.tooLarge }
        guard !bytes.contains(0), let contents = String(data: bytes, encoding: .utf8) else {
            return "Binary or non-UTF-8 file."
        }
        let text = contents.replacingOccurrences(of: "\r\n", with: "\n")
        if text.isEmpty { return "Empty file." }
        let lines = text.components(separatedBy: "\n").dropLast(text.hasSuffix("\n") ? 1 : 0)
        guard lines.count <= 5_000 else { throw FlashGitError.tooLarge }
        return "@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+" + $0 }.joined(separator: "\n")
    }

    /// Using GIT_DIR pointing directly at the checkout would let Git execute
    /// local filter drivers even with --no-ext-diff, --no-textconv and disabled
    /// hooks. Present just the index, object database and refs in a private,
    /// config-free directory. Never write a lockfile or refs in the checkout.
    private func query(
        _ arguments: [String], from directory: URL? = nil, limit: Int = listLimit, head: String? = nil
    ) throws -> Data {
        try Task.checkCancellation()
        let manager = FileManager.default
        let view = manager.temporaryDirectory.appendingPathComponent("flash-git-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: view, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: view) }
        let head = try head ?? Self.smallFile(metadata.appendingPathComponent("HEAD", isDirectory: false))
        try Data(head.utf8).write(to: view.appendingPathComponent("HEAD"))
        _ = try Self.hasType(common.appendingPathComponent("info", isDirectory: true), S_IFDIR)
        for name in ["refs", "objects", "packed-refs", "info/exclude"] {
            let isDirectory = name == "refs" || name == "objects"
            let origin = common.appendingPathComponent(name, isDirectory: isDirectory)
            guard try Self.hasType(origin, isDirectory ? S_IFDIR : S_IFREG) else {
                if isDirectory { throw FlashGitError.unsafeRepository }
                continue
            }
            if name == "info/exclude" {
                try manager.createDirectory(at: view.appendingPathComponent("info"), withIntermediateDirectories: false)
            }
            try manager.createSymbolicLink(at: view.appendingPathComponent(name), withDestinationURL: origin)
        }

        let index = metadata.appendingPathComponent("index", isDirectory: false)
        _ = try Self.hasType(index, S_IFREG)
        _ = try Self.hasType(common.appendingPathComponent("objects/info", isDirectory: true), S_IFDIR)
        let alternates = common.appendingPathComponent("objects/info/alternates", isDirectory: false)
        if try Self.hasType(alternates, S_IFREG) { throw FlashGitError.unsafeRepository }

        let caseSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames ?? true
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = directory ?? root
        process.environment = [
            "PATH": "/usr/bin:/bin", "LC_ALL": "C", "HOME": view.path,
            "GIT_DIR": view.path, "GIT_WORK_TREE": root.path, "GIT_INDEX_FILE": index.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1",
            "GIT_ALLOW_PROTOCOL": "", "GIT_LITERAL_PATHSPECS": "1", "GIT_NO_REPLACE_OBJECTS": "1"
        ]
        process.arguments = [
            "--no-pager", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
            "-c", "core.precomposeUnicode=true", "-c", "core.bigFileThreshold=2m",
            "-c", "core.ignoreCase=\(!caseSensitive)"
        ] + arguments
        return try Self.run(process, limit: limit)
    }

    private static func hasType(_ url: URL, _ type: mode_t) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw FlashGitError.failed
        }
        guard info.st_mode & S_IFMT == type else { throw FlashGitError.unsafeRepository }
        return true
    }

    private static func smallFile(_ url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw FlashGitError.failed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= 4096 else { throw FlashGitError.unsafeRepository }
        var buffer = [UInt8](repeating: 0, count: Int(info.st_size))
        guard read(fd, &buffer, buffer.count) == buffer.count,
              let value = String(bytes: buffer, encoding: .utf8) else { throw FlashGitError.failed }
        return value
    }

    private static func run(_ process: Process, limit: Int) throws -> Data {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw FlashGitError.unavailable }
        let deadline = DispatchTime.now() + .seconds(8)
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline, execute: timeout)
        defer {
            timeout.cancel()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var output = Data()
        while let bytes = try pipe.fileHandleForReading.read(upToCount: 64 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            guard output.count + bytes.count <= limit else { throw FlashGitError.tooLarge }
            output.append(bytes)
        }
        process.waitUntilExit()
        if DispatchTime.now() >= deadline { throw FlashGitError.timedOut }
        guard process.terminationStatus == 0 else { throw FlashGitError.failed }
        return output
    }
}
