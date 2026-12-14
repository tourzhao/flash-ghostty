import Foundation
import UniformTypeIdentifiers

/// Pure, cached presentation metadata for file-browser rows.
///
/// `UTType.localizedDescription` can consult LaunchServices. Caching by the
/// normalized extension keeps that lookup out of SwiftUI's visible-cell path.
@MainActor
enum FlashFileBrowserItemPresentation {
    private static let kindCache = NSCache<NSString, NSString>()

    static func systemImageName(for item: FlashFileBrowserItem) -> String {
        if item.isNavigableFolder { return "folder.fill" }
        if item.isPackage { return "shippingbox.fill" }

        switch item.url.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "heic", "tiff", "webp", "svg":
            return "photo"
        case "swift":
            return "swift"
        case "sh", "bash", "zsh", "fish", "nu":
            return "terminal"
        case "json", "yaml", "yml", "toml", "plist", "ghostty", "ini":
            return "curlybraces"
        case "zip", "tar", "gz", "xz", "7z":
            return "doc.zipper"
        case "zig", "c", "cpp", "h", "hpp", "m", "mm", "js", "jsx", "ts", "tsx", "py", "rs", "go", "html", "css":
            return "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "rtf":
            return "doc.text"
        default:
            return "doc"
        }
    }

    static func modificationDateText(for item: FlashFileBrowserItem) -> String {
        guard let date = item.modificationDate else { return "—" }
        return date.formatted(date: .numeric, time: .shortened)
    }

    static func kindText(for item: FlashFileBrowserItem) -> String {
        if item.isNavigableFolder { return "Folder" }
        if item.isPackage {
            return item.url.pathExtension.lowercased() == "app"
                ? "Application"
                : "Package"
        }

        let pathExtension = item.url.pathExtension.lowercased()
        guard !pathExtension.isEmpty else { return "Document" }
        let key = pathExtension as NSString
        if let cached = kindCache.object(forKey: key) {
            return cached as String
        }

        let result = UTType(filenameExtension: pathExtension)?.localizedDescription
            ?? "\(pathExtension.uppercased()) File"
        kindCache.setObject(result as NSString, forKey: key)
        return result
    }

    static func accessibilityDetail(for item: FlashFileBrowserItem) -> String {
        [
            kindText(for: item),
            modificationDateText(for: item),
        ].joined(separator: ", ")
    }
}
