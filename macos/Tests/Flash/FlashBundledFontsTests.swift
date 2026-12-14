import CoreText
import Foundation
import Testing
@testable import Ghostty

@Suite
struct FlashBundledFontsTests {
    @Test(arguments: FlashBundledFonts.postScriptNames)
    func bundledFacesAreAvailableToNativeFontDiscovery(name: String) throws {
        let url = try #require(Bundle.main.url(forResource: name, withExtension: "ttf"))
        #expect(FileManager.default.fileExists(atPath: url.path))
        FlashBundledFonts.register()
        let font = CTFontCreateWithName(name as CFString, 13, nil)
        #expect(CTFontCopyPostScriptName(font) as String == name)
        #expect(FlashBundledFonts.terminalFontAvailable)
    }

    @Test(arguments: ["Hack-LICENSE", "Roboto-LICENSE"])
    func fontLicensesShipWithApplication(name: String) throws {
        let url = try #require(Bundle.main.url(forResource: name, withExtension: "txt"))
        let license = try String(contentsOf: url, encoding: .utf8)
        #expect(license.contains("License"))
        #expect(license.count > 1_000)
    }
}
