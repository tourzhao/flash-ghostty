import Darwin
import Foundation

/// Filesystem-only worktree discovery. Run off the main thread. A linked
/// worktree and a submodule each have their own working directory, even when
/// they share storage with another checkout.
enum FlashProjectRoot {
    static func resolve(_ directory: URL) -> URL? {
        guard directory.isFileURL, directory.host.map({ $0.isEmpty || $0 == "localhost" }) ?? true else {
            return nil
        }
        var current = directory.resolvingSymlinksInPath().standardizedFileURL
        var info = stat()
        guard stat(current.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        let device = info.st_dev
        while !Task.isCancelled {
            let marker = current.appendingPathComponent(".git", isDirectory: false)
            if lstat(marker.path, &info) == 0 {
                // Never jump past a broken nested repo into a different project.
                return gitDirectory(at: current) == nil ? nil : current
            }
            guard errno == ENOENT, current.path != "/" else { break }
            current.deleteLastPathComponent()
            guard stat(current.path, &info) == 0, info.st_dev == device else { break }
        }
        return nil
    }

    static func gitDirectory(at root: URL) -> URL? {
        let marker = root.appendingPathComponent(".git", isDirectory: false)
        var info = stat()
        guard lstat(marker.path, &info) == 0 else { return nil }
        let metadata: URL
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            metadata = root.appendingPathComponent(".git", isDirectory: true)
        case S_IFREG:
            guard let gitfile = readLine(marker), gitfile.hasPrefix("gitdir: ") else { return nil }
            let path = String(gitfile.dropFirst("gitdir: ".count))
            guard !path.isEmpty else { return nil }
            let base = URL(fileURLWithPath: root.path, isDirectory: true)
            metadata = URL(fileURLWithPath: path, isDirectory: true, relativeTo: base)
                .absoluteURL.standardizedFileURL
        default: return nil
        }

        let headURL = metadata.appendingPathComponent("HEAD", isDirectory: false)
        guard let head = readLine(headURL),
              head.hasPrefix("ref: refs/") || ([40, 64].contains(head.utf8.count) && head.allSatisfy(\.isHexDigit)) else {
            return nil
        }
        let common: URL
        if let path = readLine(metadata.appendingPathComponent("commondir", isDirectory: false)), !path.isEmpty {
            common = URL(fileURLWithPath: path, isDirectory: true, relativeTo: metadata)
        } else {
            common = metadata
        }
        for name in ["objects", "refs"] {
            let child = common.appendingPathComponent(name, isDirectory: true)
            guard stat(child.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        }
        return metadata
    }

    // Avoid following a symlink, blocking on a FIFO or loading unbounded data
    // from a marker supplied by a directory we just entered.
    private static func readLine(_ url: URL) -> String? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= 4096 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        guard read(fd, &bytes, bytes.count) == bytes.count,
              !bytes.contains(0), let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .newlines)
        return line.rangeOfCharacter(from: .newlines) == nil ? line : nil
    }
}
