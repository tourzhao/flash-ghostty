import Foundation
import GhosttyKit

/// Loads the fork's product defaults without changing Ghostty's shared
/// configuration defaults.
///
/// The overlay is deliberately loaded before the user's configuration so the
/// user remains authoritative for every setting in the overlay.
enum FlashGhosttyDefaultConfig {
    static let resourceName = "FlashGhosttyDefaults"
    static let resourceExtension = "ghostty"
    static let themeResourceName = "FlashGhosttyDark"

    @discardableResult
    static func load(
        into config: ghostty_config_t,
        bundle: Bundle = .main
    ) -> Bool {
        guard let url = bundle.url(
            forResource: resourceName,
            withExtension: resourceExtension
        ) else {
            Ghostty.logger.critical(
                "FLASH-Ghostty default configuration overlay is missing"
            )
            return false
        }

        guard let themeURL = bundle.url(
            forResource: themeResourceName,
            withExtension: resourceExtension
        ) else {
            Ghostty.logger.critical("FLASH-Ghostty default terminal theme is missing")
            return false
        }

        // Select a theme rather than loading its colors as ordinary config.
        // Ghostty replays all configuration over the selected theme; loading
        // default colors directly would overwrite a user's chosen theme.
        guard ghostty_config_load_theme(config, themeURL.path) else {
            Ghostty.logger.critical("Could not select FLASH-Ghostty's default terminal theme")
            return false
        }

        ghostty_config_load_file(config, url.path)
        return true
    }
}
