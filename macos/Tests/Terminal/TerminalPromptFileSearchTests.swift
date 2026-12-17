import Foundation
import Testing
@testable import Ghostty

struct TerminalPromptFileSearchTests {
    private func mention(_ text: String) -> TerminalPromptMention? {
        TerminalPromptMention(text: text, selection: NSRange(location: text.utf16.count, length: 0))
    }

    @Test func replacesOnlyTheTokenAtTheCaret() throws {
        let prefix = "🔍 检查：@./代码"
        let text = prefix + " 后面的文本"
        let caret = NSRange(location: prefix.utf16.count, length: 0)
        let token = try #require(TerminalPromptMention(text: text, selection: caret))
        #expect(token.query == "代码")
        #expect(!token.needsSpace)
        #expect((text as NSString).replacingCharacters(in: token.range, with: "@file") == "🔍 检查：@file 后面的文本")
        #expect(mention("line two\n@")?.query == "")
        #expect(mention("see @src/file")?.needsSpace == true)
    }

    @Test func skipsEmailsQuotedPathsSelectionsAndPartialTokens() {
        for text in ["", "user@example.com", "see @file ", "@\"a b\"", "@src\nnew", "🧑‍💻@file"] {
            #expect(mention(text) == nil)
        }
        for range in [NSRange(location: 1, length: 2), NSRange(location: 2, length: 0),
                      NSRange(location: NSNotFound, length: 0)] {
            #expect(TerminalPromptMention(text: "@src", selection: range) == nil)
        }
    }

    @Test func ranksBasenamesBeforeParentMatchesAndLimitsSuggestions() throws {
        let paths = ["main/b", "main/a", "a/subMain", "main", "src/Main.swift", "main/c"]
        let result = try TerminalPromptFileSearch.rank(paths, query: "MAIN")
        #expect(result == ["main", "src/Main.swift", "a/subMain", "main/a", "main/b"])
        #expect(try TerminalPromptFileSearch.rank(paths, query: "src/m") == ["src/Main.swift"])
        #expect(try TerminalPromptFileSearch.rank(paths, query: "").first == "main")
    }

    @Test func ordinaryDirectorySkipsLinksHiddenFilesGeneratedFilesAndControlCharacters() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let work = root.appendingPathComponent("work", isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        for path in ["secret", "work/link\nbreak", "work/.env", "work/.hidden/file",
                     "work/node_modules/pkg", "work/src/My File.swift", "work/README"] {
            let file = root.appendingPathComponent(path, isDirectory: false)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        try manager.createSymbolicLink(at: work.appendingPathComponent("outside"), withDestinationURL: root)
        try manager.createSymbolicLink(
            at: work.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("secret")
        )
        let search = TerminalPromptFileSearch(directory: work)
        let files = try await search.matches("")
        #expect(files == ["README", "src/My File.swift"])
        let filtered = try await search.matches("file")
        #expect(filtered == ["src/My File.swift"])
    }
}
