import Darwin
import Foundation
import Testing
@testable import Ghostty

@Suite
struct FlashSettingsStoreTests {
    @Test
    func readingMissingSettingsDoesNotCreateAFileOrDirectory() throws {
        let fixture = try Fixture()
        let url = fixture.root.appendingPathComponent("missing/gui-config.ghostty")
        let snapshot = try fixture.store(at: url).read()
        #expect(snapshot.originalData == nil)
        #expect(snapshot.values.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test
    func firstSaveValidatesCandidateBeforeCreatingTheSettingsFile() throws {
        let fixture = try Fixture()
        let store = fixture.store(at: fixture.root.appendingPathComponent("new/gui-config.ghostty"))
        let original = try store.read()
        var candidate: URL?
        let saved = try store.save(values: ["font-size": "18"], expected: original) { url in
            candidate = url
            #expect(url != store.fileURL)
            #expect(url.deletingLastPathComponent() == store.fileURL.deletingLastPathComponent())
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
            let contents = try String(contentsOf: url, encoding: .utf8)
            #expect(contents == "font-size = \"18\"\n")
        }
        #expect(saved.values == ["font-size": "18"])
        #expect(!FileManager.default.fileExists(atPath: try #require(candidate).path))
        #expect(try fixture.permissions(at: store.fileURL) == 0o600)
    }

    @Test
    func editsPreserveCommentsUnknownValuesBOMAndLineEndings() throws {
        let fixture = try Fixture()
        let original = "\u{FEFF}# Personal comment\r\nunknown-key = a#b\r\n font-size=12\r\n" +
            "theme = \"light:One,dark:Two\"\r\n# Last comment"
        try fixture.write(original)
        let store = fixture.store()
        let snapshot = try store.read()
        let saved = try store.save(values: ["font-size": "16", "theme": "light:One,dark:Two"], expected: snapshot) { _ in }
        let expected = "\u{FEFF}# Personal comment\r\nunknown-key = a#b\r\n" +
            "theme = \"light:One,dark:Two\"\r\n# Last comment\r\nfont-size = \"16\"\r\n"
        #expect(saved.originalData == Data(expected.utf8))
    }

    @Test
    func unchangedValuesDoNotRewriteDuplicateAssignmentsOrValidate() throws {
        let fixture = try Fixture()
        let text = "# keep formatting\nfont-size=12\nfont-size = 18\nfont-family = First\nfont-family=Fallback"
        try fixture.write(text)
        let store = fixture.store()
        let snapshot = try store.read()
        #expect(snapshot.values == ["font-size": "18", "font-family": "First"])
        let saved = try store.save(values: snapshot.values, expected: snapshot) { _ in
            Issue.record("A save without changes should not validate or rewrite the file.")
        }
        #expect(saved.originalData == Data(text.utf8))
    }

    @Test
    func fontChangeClearsPreviousFallbackListAndResetRemovesOnlyThatOverride() throws {
        let fixture = try Fixture()
        try fixture.write("# Fonts\nfont-family = First\nfont-family = Fallback\nfont-size = 14\ncustom = retained\n")
        let store = fixture.store()
        let saved = try store.save(
            values: ["font-family": "New Font", "font-size": "14"], expected: store.read()
        ) { _ in }
        #expect(saved.originalData == Data((
            "# Fonts\nfont-size = 14\ncustom = retained\nfont-family = \"\"\nfont-family = \"New Font\"\n"
        ).utf8))
        let reset = try store.save(values: ["font-size": "14"], expected: saved) { _ in }
        #expect(reset.originalData == Data("# Fonts\nfont-size = 14\ncustom = retained\n".utf8))
    }

    @Test
    func fontResetWithinExistingFileStartsANewPrimaryFamily() throws {
        let fixture = try Fixture()
        try fixture.write("font-family=Old\nfont-family=\"\"\nfont-family=New\nfont-family=Fallback\n")
        #expect(try fixture.store().read().values["font-family"] == "New")
    }

    @Test
    func multipleAssignmentsPreserveCRLFWithoutInsertingBlankLines() throws {
        let fixture = try Fixture()
        try fixture.write("\u{FEFF}# keep\r\nfont-size=12\r\n")
        let store = fixture.store()
        let saved = try store.save(values: ["font-size": "16", "theme": "Paper"], expected: store.read()) { _ in }
        #expect(saved.originalData == Data("\u{FEFF}# keep\r\nfont-size = \"16\"\r\ntheme = \"Paper\"\r\n".utf8))
    }

    @Test(arguments: ["value\nfont-size=99", "value\r\nfont-size=99", "value\rhidden", "value\0hidden", String(repeating: "a", count: 4096)])
    func invalidTextCannotWriteAdditionalConfiguration(value: String) throws {
        let fixture = try Fixture()
        try fixture.write("font-size=12\n")
        let store = fixture.store()
        let original = try store.read()
        #expect(throws: FlashSettingsStore.StoreError.self) {
            try store.save(values: ["theme": value], expected: original) { _ in
                Issue.record("Invalid input must fail before configuration validation.")
            }
        }
        #expect(try store.read().originalData == original.originalData)
    }

    @Test
    func quotesBackslashesAndHashCharactersRemainLiteral() throws {
        let fixture = try Fixture()
        let store = fixture.store()
        let value = " Font \"Quoted\" \\ Name #1 "
        let saved = try store.save(values: ["font-family": value], expected: store.read()) { _ in }
        #expect(saved.values["font-family"] == value)
        #expect(saved.originalData == Data("font-family = \"\"\nfont-family = \"\(value)\"\n".utf8))
    }

    @Test
    func validationFailurePreservesExistingBytesAndRemovesCandidate() throws {
        let fixture = try Fixture()
        try fixture.write("font-size=12\n")
        let store = fixture.store()
        let original = try store.read()
        var candidate: URL?
        #expect(throws: ValidationFailure.self) {
            try store.save(values: ["font-size": "20"], expected: original) { url in
                candidate = url
                throw ValidationFailure()
            }
        }
        #expect(try store.read().originalData == original.originalData)
        #expect(!FileManager.default.fileExists(atPath: try #require(candidate).path))
    }

    @Test
    func evaluatingADraftUsesAPrivateSiblingAndLeavesTheOriginalUntouched() throws {
        let fixture = try Fixture()
        let originalText = "# Keep this note\nfont-size = 12\nunknown = retained\n"
        try fixture.write(originalText)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.fileURL.path)
        let store = fixture.store()
        let original = try store.read()
        var candidate: URL?
        let preview = try store.withCandidate(values: ["font-size": "18"], expected: original) { url in
            candidate = url
            #expect(url.deletingLastPathComponent() == fixture.fileURL.deletingLastPathComponent())
            let permissions = try fixture.permissions(at: url)
            #expect(permissions == 0o600)
            let saved = try String(contentsOf: fixture.fileURL, encoding: .utf8)
            #expect(saved == originalText)
            return try String(contentsOf: url, encoding: .utf8)
        }
        #expect(preview == "# Keep this note\nunknown = retained\nfont-size = \"18\"\n")
        #expect(try store.read().originalData == original.originalData)
        #expect(try fixture.permissions(at: fixture.fileURL) == 0o644)
        #expect(!FileManager.default.fileExists(atPath: try #require(candidate).path))
    }

    @Test
    func externalEditBeforeSavingAndDuringValidationCannotBeOverwritten() throws {
        let fixture = try Fixture()
        try fixture.write("font-size=12\n")
        let store = fixture.store()
        let original = try store.read()
        try fixture.write("font-size=14\n")
        #expect(throws: FlashSettingsStore.StoreError.self) {
            try store.save(values: ["font-size": "20"], expected: original) { _ in }
        }
        let refreshed = try store.read()
        #expect(throws: FlashSettingsStore.StoreError.self) {
            try store.save(values: ["font-size": "20"], expected: refreshed) { _ in
                try fixture.write("font-size=16\n")
            }
        }
        #expect(try store.read().values["font-size"] == "16")
    }

    @Test
    func replacementWithIdenticalBytesStillConflicts() throws {
        let fixture = try Fixture()
        try fixture.write("font-size=12\n")
        let store = fixture.store()
        let original = try store.read()
        let replacement = fixture.root.appendingPathComponent("replacement")
        try Data("font-size=12\n".utf8).write(to: replacement)
        #expect(Darwin.rename(replacement.path, fixture.fileURL.path) == 0)
        #expect(throws: FlashSettingsStore.StoreError.self) {
            try store.save(values: ["font-size": "20"], expected: original) { _ in }
        }
    }

    @Test
    func symlinkSavePreservesLinkAndTargetPermissions() throws {
        let fixture = try Fixture()
        let target = fixture.root.appendingPathComponent("target.ghostty")
        try Data("font-size=12\n".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: fixture.fileURL, withDestinationURL: target)
        let store = fixture.store()
        let saved = try store.save(values: ["font-size": "20"], expected: store.read()) { _ in }
        #expect(saved.resolvedURL == target)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.fileURL.path) == target.path)
        #expect(try fixture.permissions(at: target) == 0o640)
        #expect(try String(contentsOf: target, encoding: .utf8) == "font-size = \"20\"\n")
    }

    @Test
    func symlinkRetargetDuringValidationCannotWriteEitherTarget() throws {
        let fixture = try Fixture()
        let first = fixture.root.appendingPathComponent("first.ghostty")
        let second = fixture.root.appendingPathComponent("second.ghostty")
        let data = Data("font-size=12\n".utf8)
        try data.write(to: first)
        try data.write(to: second)
        try FileManager.default.createSymbolicLink(at: fixture.fileURL, withDestinationURL: first)
        let store = fixture.store()
        let snapshot = try store.read()
        #expect(throws: FlashSettingsStore.StoreError.self) {
            try store.save(values: ["font-size": "20"], expected: snapshot) { _ in
                try FileManager.default.removeItem(at: fixture.fileURL)
                try FileManager.default.createSymbolicLink(at: fixture.fileURL, withDestinationURL: second)
            }
        }
        #expect(try Data(contentsOf: first) == data)
        #expect(try Data(contentsOf: second) == data)
    }

    @Test
    func nonRegularFilesAndInvalidUTF8AreRejected() throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.fileURL, withIntermediateDirectories: false)
        #expect(throws: FlashSettingsStore.StoreError.self) { try fixture.store().read() }
        try FileManager.default.removeItem(at: fixture.fileURL)
        #expect(Darwin.mkfifo(fixture.fileURL.path, 0o600) == 0)
        #expect(throws: FlashSettingsStore.StoreError.self) { try fixture.store().read() }
        try FileManager.default.removeItem(at: fixture.fileURL)
        try Data([0xff, 0xfe]).write(to: fixture.fileURL)
        #expect(throws: FlashSettingsStore.StoreError.self) { try fixture.store().read() }
    }

    @Test
    func unsupportedKeysDoNotCreateASettingsFile() throws {
        let fixture = try Fixture()
        let store = fixture.store()
        #expect(throws: FlashSettingsStore.StoreError.self) {
            try store.save(values: ["command": "unexpected"], expected: store.read()) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.fileURL.path))
    }

    @Test
    func explicitConfigurationUsesAnAdjacentSidecar() {
        #expect(
            FlashSettingsStore.location(configPath: "/tmp/profile/config.ghostty").path ==
                "/tmp/profile/config.ghostty.gui.ghostty"
        )
        #expect(FlashSettingsStore.location(configPath: nil).path.hasSuffix(
            "/Library/Application Support/\(FlashGhosttyProductProfile.releaseBundleIdentifier)/gui-config.ghostty"
        ))
    }

    private struct ValidationFailure: Error {}

    private final class Fixture {
        let root: URL
        var fileURL: URL { root.appendingPathComponent("gui-config.ghostty") }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func store(at url: URL? = nil) -> FlashSettingsStore {
            FlashSettingsStore(fileURL: url ?? fileURL, allowedKeys: ["font-size", "font-family", "theme"])
        }

        func write(_ text: String) throws {
            try Data(text.utf8).write(to: fileURL)
        }

        func permissions(at url: URL) throws -> UInt16 {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return try #require(attributes[.posixPermissions] as? NSNumber).uint16Value
        }
    }
}
