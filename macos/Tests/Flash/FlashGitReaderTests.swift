import Foundation
import Testing
@testable import Ghostty

@Suite
struct FlashGitReaderTests {
    @Test
    func branchAndCountReferToTheSameWorkingTree() throws {
        let changes = try FlashGitChange.parse(Data("MM a\0AM b\0R  dst\0src\0?? new\0".utf8))
        let status = FlashGitReader.Status(head: "ref: refs/heads/feature/dev-任务\n", changes: changes)
        #expect(status.branchName == "feature/dev-任务")
        #expect(status.changedFileCount == 4)
        #expect(status.sections[.staged]?.map(\.path) == ["a", "b", "dst"])
        #expect(status.sections[.unstaged]?.map(\.path) == ["a", "b"])
        #expect(status.sections[.untracked]?.map(\.path) == ["new"])
        let detached = FlashGitReader.Status(head: String(repeating: "a", count: 40) + "\n", changes: [])
        #expect(detached.branchName == "Detached · aaaaaaaa")
        #expect(detached.changedFileCount == 0)
        #expect(FlashGitReader.Status(head: "ref: refs/heads/abc\nbad", changes: []).branchName == nil)
    }

    @Test
    func parsesBothSidesOfIndexAndRenameRecords() throws {
        let data = Data("MM both\0RM new name\0old name\0?? .hidden\nline\0 D gone\0UU conflict\0".utf8)
        let changes = try FlashGitChange.parse(data)
        #expect(changes.map(\.section) == [.staged, .unstaged, .staged, .unstaged, .untracked, .unstaged, .conflict])
        #expect(Set(changes.map(\.id)).count == changes.count)
        #expect(changes[2].displayPath == "old name → new name")
        #expect(changes[3].displayPath == "new name")
        #expect(changes[4].path == ".hidden\nline")
        #expect(changes[5].code == "D")
    }

    @Test
    func rejectsMalformedRecordsAndUnsafePaths() throws {
        for status in ["?? /outside\0", " D a/../secret\0", "R  dest\0", "R  dest\0.git/config\0"] {
            #expect(throws: FlashGitError.self) { try FlashGitChange.parse(Data(status.utf8)) }
        }
        let literal = try FlashGitChange.parse(Data("?? :(glob)*\0 M --help\0".utf8))
        #expect(literal.map(\.path) == [":(glob)*", "--help"])
    }

    @Test
    func countsHunksWithoutIncludingPathHeaders() throws {
        let patch = try FlashGitPatch("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+++new\n@@ -3 +3 @@\n+line")
        #expect(patch.added == 2)
        #expect(patch.removed == 1)
        let binary = try FlashGitPatch("Binary files a/x and b/x differ")
        #expect(binary.added == 0 && binary.removed == 0)
        #expect(throws: FlashGitError.self) { try FlashGitPatch(String(repeating: "x\n", count: 5_001)) }
    }

    private func makeStorage(at metadata: URL) throws {
        for name in ["objects", "refs"] {
            try FileManager.default.createDirectory(
                at: metadata.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: metadata.appendingPathComponent("HEAD"))
    }

    @Test
    func validatesWorktreePointersAndSubmoduleStorage() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let nested = root.appendingPathComponent("main/lib", isDirectory: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        let metadata = root.appendingPathComponent("main/.git/worktrees/linked", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        try manager.createDirectory(at: linked, withIntermediateDirectories: true)
        try manager.createDirectory(at: metadata, withIntermediateDirectories: true)
        try makeStorage(at: root.appendingPathComponent("main/.git"))
        try makeStorage(at: root.appendingPathComponent("main/.git/modules/lib"))
        try Data("gitdir: ../.git/modules/lib\n".utf8).write(to: nested.appendingPathComponent(".git"))
        #expect(try FlashGitReader(directory: nested) != nil)

        let marker = linked.appendingPathComponent(".git")
        try Data("gitdir: ../main/.git\n".utf8).write(to: marker)
        #expect(throws: FlashGitError.self) { try FlashGitReader(directory: linked) }
        try Data("gitdir: ../main/.git/worktrees/linked\n".utf8).write(to: marker)
        try Data("../..\n".utf8).write(to: metadata.appendingPathComponent("commondir"))
        try Data("ref: refs/heads/topic\n".utf8).write(to: metadata.appendingPathComponent("HEAD"))
        let backlink = metadata.appendingPathComponent("gitdir")
        try Data("wrong\n".utf8).write(to: backlink)
        #expect(throws: FlashGitError.self) { try FlashGitReader(directory: linked) }
        try Data(marker.path.utf8).write(to: backlink)
        #expect(try FlashGitReader(directory: linked) != nil)
    }

    @Test
    func previewsOnlyBoundedRegularUntrackedFiles() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try makeStorage(at: root.appendingPathComponent(".git"))
        let reader = try #require(try FlashGitReader(directory: root))
        func preview(_ path: String) throws -> String {
            try reader.diff(FlashGitChange(section: .untracked, path: path, code: "?", original: nil))
        }

        let file = root.appendingPathComponent("note")
        try Data("first\nsecond\n".utf8).write(to: file)
        func reference(_ path: String, code: Character = "?") -> URL? {
            reader.referenceURL(for: FlashGitChange(section: .untracked, path: path, code: code, original: nil))
        }
        #expect(reference("note")?.path == file.resolvingSymlinksInPath().path)
        #expect(reference("note", code: "D") == nil)
        #expect(reference(".git/HEAD") == nil)
        #expect(reference("../note") == nil)
        #expect(reference("absent") == nil)
        let patch = try FlashGitPatch(preview("note"))
        #expect(patch.lines == ["@@ -0,0 +1,2 @@", "+first", "+second"])
        #expect(patch.added == 2)
        try manager.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: file)
        try manager.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: root)
        #expect(reference("link") == nil)
        #expect(reference("alias/note") == nil)
        #expect(try preview("link").contains("symlink"))
        #expect(try preview("alias/note").contains("symlink"))
        #expect(throws: FlashGitError.self) { try preview("../note") }
        try Data([0, 1]).write(to: file)
        #expect(try preview("note").contains("Binary"))
        try Data(repeating: 1, count: 300_000).write(to: file)
        #expect(throws: FlashGitError.self) { try preview("note") }
    }
}
