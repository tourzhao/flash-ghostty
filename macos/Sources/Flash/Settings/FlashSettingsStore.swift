import Darwin
import Foundation

/// Persists the GUI's overrides without rewriting the user's configuration files.
struct FlashSettingsStore {
    struct Snapshot {
        let fileURL: URL
        let resolvedURL: URL
        let originalData: Data?
        let values: [String: String]
        fileprivate let identity: FileIdentity?
        fileprivate let permissions: NSNumber?
    }

    enum StoreError: LocalizedError {
        case invalidEncoding
        case invalidValue(String)
        case unsupportedKey(String)
        case notRegularFile
        case changedOnDisk

        var errorDescription: String? {
            switch self {
            case .invalidEncoding:
                return "The GUI settings file is not valid UTF-8. Open it in a text editor before saving."
            case .invalidValue(let key):
                return "The value for \(key) contains a line break, a null character, or is too long."
            case .unsupportedKey(let key):
                return "The GUI cannot save the configuration key \(key)."
            case .notRegularFile:
                return "The GUI settings path must point to a regular file."
            case .changedOnDisk:
                return "The GUI settings file changed on disk. Reload the settings before saving again."
            }
        }
    }

    fileprivate struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64

        init(metadata: stat) {
            device = UInt64(truncatingIfNeeded: metadata.st_dev)
            inode = UInt64(metadata.st_ino)
        }
    }

    let fileURL: URL
    let allowedKeys: Set<String>

    init(fileURL: URL, allowedKeys: Set<String>) {
        self.fileURL = fileURL.standardizedFileURL
        self.allowedKeys = allowedKeys
    }

    static func location(configPath: String?) -> URL {
        if let configPath {
            return URL(fileURLWithPath: configPath + ".gui.ghostty").standardizedFileURL
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(FlashGhosttyProductProfile.releaseBundleIdentifier, isDirectory: true)
            .appendingPathComponent("gui-config.ghostty")
    }

    /// Reading a missing override file never creates directories or an empty file.
    func read() throws -> Snapshot {
        let resolvedURL = fileURL.resolvingSymlinksInPath()
        // Nonblocking open plus fstat also rejects a FIFO that appears between
        // resolving the path and opening it, without hanging the settings window.
        let descriptor = Darwin.open(resolvedURL.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard descriptor >= 0 else {
            if errno == ENOENT {
                return Snapshot(
                    fileURL: fileURL, resolvedURL: resolvedURL, originalData: nil,
                    values: [:], identity: nil, permissions: nil
                )
            }
            if errno == ELOOP { throw StoreError.notRegularFile }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(descriptor) }
        var metadata = stat()
        guard Darwin.fstat(descriptor, &metadata) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard metadata.st_mode & S_IFMT == S_IFREG else {
            throw StoreError.notRegularFile
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let data = try handle.readToEnd() ?? Data()
        guard let text = String(data: data, encoding: .utf8) else {
            throw StoreError.invalidEncoding
        }
        return Snapshot(
            fileURL: fileURL, resolvedURL: resolvedURL, originalData: data,
            values: parsedValues(text), identity: FileIdentity(metadata: metadata),
            permissions: NSNumber(value: metadata.st_mode & 0o7777)
        )
    }

    /// Validates a sibling candidate before replacing the resolved target atomically.
    /// A symlink remains a symlink; its target receives the new configuration.
    func save(
        values: [String: String],
        expected: Snapshot,
        validate: (URL) throws -> Void
    ) throws -> Snapshot {
        try validateValues(values)
        try assertUnchanged(expected)
        let changedKeys = Set(values.keys).union(expected.values.keys).filter {
            values[$0] != expected.values[$0]
        }
        guard !changedKeys.isEmpty else { return expected }

        try withCandidate(values: values, expected: expected) { candidateURL in
            try validate(candidateURL)

            // Validation may take time, so check both the link destination and
            // original bytes immediately before the atomic replacement.
            try assertUnchanged(expected)
            try FileManager.default.setAttributes(
                [.posixPermissions: expected.permissions ?? NSNumber(value: 0o600)],
                ofItemAtPath: candidateURL.path
            )
            let result = candidateURL.withUnsafeFileSystemRepresentation { source in
                expected.resolvedURL.withUnsafeFileSystemRepresentation { destination in
                    guard let source, let destination else {
                        errno = EINVAL
                        return Int32(-1)
                    }
                    return Darwin.rename(source, destination)
                }
            }
            guard result == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return try read()
    }

    /// Evaluates a draft with its original relative-path base, leaving the saved
    /// file unchanged. Candidates remain private until an actual save commits.
    func withCandidate<Result>(
        values: [String: String],
        expected: Snapshot,
        _ body: (URL) throws -> Result
    ) throws -> Result {
        try validateValues(values)
        try assertUnchanged(expected)
        let changedKeys = Set(values.keys).union(expected.values.keys).filter {
            values[$0] != expected.values[$0]
        }
        let candidateData = render(values, replacing: changedKeys, in: expected.originalData)
        let directory = expected.resolvedURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let candidateURL = directory.appendingPathComponent(".gui-settings-\(UUID().uuidString).ghostty")
        let descriptor = Darwin.open(
            candidateURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600
        )
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer {
            Darwin.close(descriptor)
            try? FileManager.default.removeItem(at: candidateURL)
        }
        try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: candidateData)
        return try body(candidateURL)
    }

    private func assertUnchanged(_ expected: Snapshot) throws {
        let actual = try read()
        guard expected.fileURL == fileURL,
              expected.resolvedURL == actual.resolvedURL,
              expected.identity == actual.identity,
              expected.permissions == actual.permissions,
              expected.originalData == actual.originalData else {
            throw StoreError.changedOnDisk
        }
    }

    private func validateValues(_ values: [String: String]) throws {
        for (key, value) in values {
            guard allowedKeys.contains(key) else { throw StoreError.unsupportedKey(key) }
            // Swift treats CRLF as one Character. Ghostty reads byte-delimited lines.
            guard !value.utf8.contains(where: { $0 == 10 || $0 == 13 || $0 == 0 }),
                  key.utf8.count + value.utf8.count + 7 < 4096 else {
                throw StoreError.invalidValue(key)
            }
        }
    }

    private func parsedValues(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in documentLines(text) {
            guard let (key, value) = assignment(line.text), allowedKeys.contains(key) else { continue }
            // A font list uses the first family as its primary face. Preserve
            // additional fallback lines unless the user changes that primary face.
            if key == "font-family" {
                if value.isEmpty || values[key] == nil || values[key] == "" {
                    values[key] = value
                }
            } else {
                values[key] = value
            }
        }
        return values
    }

    private func render(
        _ values: [String: String],
        replacing changedKeys: Set<String>,
        in originalData: Data?
    ) -> Data {
        let original = originalData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let lines = documentLines(original)
        let newline = lines.first { !$0.ending.isEmpty }?.ending ?? "\n"
        // Foundation's UTF-8 decoder can consume the BOM. Inspect the original
        // bytes so editing an otherwise unchanged document preserves it.
        var result = originalData?.starts(with: [0xEF, 0xBB, 0xBF]) == true ? "\u{FEFF}" : ""
        for line in lines {
            if let (key, _) = assignment(line.text), changedKeys.contains(key) { continue }
            result += line.text + line.ending
        }
        for key in changedKeys.sorted() {
            guard let value = values[key] else { continue }
            if !result.isEmpty, result.utf8.last != 10, result != "\u{FEFF}" { result += newline }
            if key == "font-family", !value.isEmpty { result += "font-family = \"\"" + newline }
            // Ghostty removes only the outermost quotes. Backslashes and embedded
            // quotes are literal, so JSON or shell escaping would corrupt values.
            result += "\(key) = \"\(value)\"" + newline
        }
        return Data(result.utf8)
    }

    private struct Line {
        let text: String
        let ending: String
    }

    private func documentLines(_ text: String) -> [Line] {
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let pieces = body.components(separatedBy: "\n")
        return pieces.enumerated().map { index, piece in
            guard index < pieces.count - 1 else { return Line(text: piece, ending: "") }
            return piece.hasSuffix("\r")
                ? Line(text: String(piece.dropLast()), ending: "\r\n")
                : Line(text: piece, ending: "\n")
        }
    }

    private func assignment(_ line: String) -> (String, String)? {
        let line = line.trimmingCharacters(in: .init(charactersIn: " \t\r"))
        guard !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else { return nil }
        let key = line[..<separator].trimmingCharacters(in: .init(charactersIn: " \t"))
        var value = line[line.index(after: separator)...].trimmingCharacters(in: .init(charactersIn: " \t"))
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }
        return (key, value)
    }
}
