import Testing
@testable import Ghostty

struct FlashGitPatchPreviewTests {
    @Test func inlinePatchOmitsFileHeadersAndPreservesOriginalLineIndices() throws {
        let patch = try FlashGitPatch("--- a/x\r\n+++ b/x\r\n@@ -1 +1 @@\r\n-before\r\n+after\r\n")
        let preview = patch.preview
        #expect(preview.lines == ["-before", "+after"])
        #expect(preview.lines.startIndex == patch.firstHunk + 1)
        #expect(!preview.hasMore)
    }

    @Test func onlyReportsMoreForActualLinesIncludingUntrackedFilesWithoutFinalNewlines() throws {
        let header = "@@ -0,0 +1,8 @@\n"
        let eightLines = header + String(repeating: "+a\n", count: 8)
        let complete = try FlashGitPatch(eightLines)
        #expect(complete.preview.lines.count == 8)
        #expect(!complete.preview.hasMore)
        let longer = try FlashGitPatch(eightLines + "+last")
        #expect(longer.preview.lines.count == 8)
        #expect(longer.preview.hasMore)
        #expect(longer.lines.last == "+last")
        #expect(longer.added == 9)
    }

    @Test func nonTextualNoticesStayVisible() throws {
        let patch = try FlashGitPatch("Binary or non-UTF-8 file.")
        #expect(patch.preview.lines == ["Binary or non-UTF-8 file."])
        #expect(!patch.preview.hasMore)
        let empty = try FlashGitPatch("")
        #expect(empty.preview.lines.isEmpty)
        #expect(!empty.preview.hasMore)
    }
}
