import Foundation
import Testing
@testable import Ghostty

struct FlashProjectRootTests {
    private func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func makeProject(in root: URL) throws {
        try directory(root.appendingPathComponent(".git/objects"))
        try directory(root.appendingPathComponent(".git/refs"))
        try write("ref: refs/heads/main\n", to: root.appendingPathComponent(".git/HEAD"))
    }

    @Test func nearestWorktreeOrDirectoryFallback() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let child = base.appendingPathComponent("nested", isDirectory: true)
        let folder = child.appendingPathComponent("with space", isDirectory: true)
        try directory(folder)
        #expect(FlashProjectRoot.resolve(folder) == nil)
        try makeProject(in: base)
        #expect(FlashProjectRoot.resolve(folder)?.path == base.resolvingSymlinksInPath().path)
        try makeProject(in: child)
        #expect(FlashProjectRoot.resolve(folder)?.path == child.resolvingSymlinksInPath().path)
        let alias = base.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        #expect(FlashProjectRoot.resolve(alias)?.path == child.resolvingSymlinksInPath().path)
        try write("not a git file", to: folder.appendingPathComponent(".git"))
        #expect(FlashProjectRoot.resolve(folder) == nil)
    }

    @Test func linkedWorktreeKeepsItsOwnRoot() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try makeProject(in: base)
        let linked = base.appendingPathComponent("topic", isDirectory: true)
        let nested = linked.appendingPathComponent("src", isDirectory: true)
        let metadata = base.appendingPathComponent(".git/worktrees/topic", isDirectory: true)
        try directory(nested)
        try directory(metadata)
        try write("gitdir: ../.git/worktrees/topic\n", to: linked.appendingPathComponent(".git"))
        try write("../..\n", to: metadata.appendingPathComponent("commondir"))
        try write(String(repeating: "f", count: 40) + "\n", to: metadata.appendingPathComponent("HEAD"))
        #expect(FlashProjectRoot.resolve(nested)?.path == linked.resolvingSymlinksInPath().path)
        #expect(FlashProjectRoot.gitDirectory(at: linked)?.path == metadata.standardizedFileURL.path)
    }
}
