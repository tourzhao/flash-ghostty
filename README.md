<div align="center">
  <h1>⚡ FLASH-Ghostty</h1>
  <p><strong>A session-centered macOS terminal workspace for shell, Codex, and Claude Code.</strong></p>
  <p>
    Keep parallel coding sessions visible, work with project files beside the terminal,
    return to important output, and restore the shape of your workspace after a restart.
  </p>
  <p>
    <a href="#what-flash-ghostty-adds">Features</a>
    ·
    <a href="#typical-workflow">Workflow</a>
    ·
    <a href="#build-from-source">Build from source</a>
    ·
    <a href="#configuration">Configuration</a>
    ·
    <a href="#relationship-to-ghostty">Ghostty relationship</a>
    ·
    <a href="#contributing">Contributing</a>
  </p>
  <p>
    <a href="https://github.com/tourzhao/flash-ghostty/actions/workflows/flash-branch-validate.yml"><img alt="FLASH-Ghostty branch validation" src="https://github.com/tourzhao/flash-ghostty/actions/workflows/flash-branch-validate.yml/badge.svg"></a>
    <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue.svg"></a>
  </p>
</div>

## About

FLASH-Ghostty is an independent, macOS-focused fork of
[Ghostty](https://github.com/ghostty-org/ghostty). It keeps Ghostty's fast Zig
terminal core and native SwiftUI/Metal application, then adds a workspace layer
for people who run several shells and coding agents at the same time.

The goal is not to hide the terminal behind an agent-specific client. Codex,
Claude Code, and ordinary shell programs still run as normal terminal
processes. FLASH-Ghostty organizes and observes those sessions, connects each
one to its working directory, and gives the user native tools for navigating
their files and output.

> [!IMPORTANT]
>
> This repository currently has no supported public installer or permanent
> binary download. You do not need a Developer ID certificate or App Store
> Connect credentials to clone, build, modify, or contribute to the source.
> Apple distribution credentials are only needed to run the optional
> signed-and-notarized release-candidate workflow or to distribute a notarized
> app. Automatic updates are disabled and no FLASH-Ghostty update feed is
> configured.

## Typical workflow

1. Open native tabs for a shell, Codex, or Claude Code. Each one appears as a
   named session in the left sidebar with its detected tool, activity, and
   latest detected instruction. The selected terminal's working directory is
   shown in the header above it.
2. Use the right sidebar button in the working-directory header to show or hide the
   right file browser for the selected session. It follows the focused
   terminal's working directory automatically when you run `cd`, including
   `cd ..` and `cd -` in the default zsh shell.
3. Command-click a detected local path in terminal output to open it with a
   native app or reveal it in the session's file browser.
4. When output becomes long, scroll up and add numbered pins to the parts you
   need to revisit; use the bottom control to return to live output.
5. Quit normally and, at the next launch, choose whether to rebuild the saved
   window, tab, split, name, directory, sidebar, and filter layout.

## What FLASH-Ghostty adds

### Sessions by project

Click **New session** for a terminal tab. The sidebar groups sessions by the
nearest Git working tree and uses the current folder outside Git. Each linked
worktree has its own group. Click a project name or its chevron to collapse
it. A badge shows how many hidden sessions need input. Use the pin to keep
the project available after its last tab closes, or **+** to start a session
at its root. Search also finds sessions inside collapsed groups.

Session rows show the latest detected Claude Code or Codex task, activity
status and time since the last activity. Manual names take priority. Hover
over a row for the full path and task.

Search by name, directory, tool, or last instruction. Press Return to open
the first match or Escape to clear the filter. Double-click a session to
rename it. Clear the name to resume automatic naming. The sliders button offers
**Compact**, **Expanded**, and custom card heights. Turn off **Group by
project** there to list sessions in native tab order. Tab shortcuts always
use native order.

Click **Needs input** to focus a waiting pane in that session. Press `⌘P` and
search for `waiting` or `needs input` to **Jump to Next Session Needing Input**
across windows and splits. A jump reveals the target even if another pane
is zoomed. Continue in the CLI itself. A green dot marks an unread result,
a gray bolt shows activity, and a red exclamation mark signals failure.

Click the directory above the terminal to copy its path, or right-click it
to reveal it in Finder. The header also provides search and split controls
when space permits. Press `⌘P` or `⇧⌘P` to open the command palette. Use
`sessions:` to find a session or pane and `actions:` to find an operation
by name or shortcut.

Activity indicators are deliberately observational. FLASH-Ghostty uses local
process, title, progress, and terminal-content evidence; it does not require a
Codex or Claude account integration and does not claim to control the agent.

### Compose a prompt

Open **Prompt** above the terminal or press `⇧⌘K`. Return adds a line and
the editor grows as you type. Type `@` followed by part of a filename in
the working directory. Suggestions skip hidden files and common build
folders. Click a match or use ↑ and ↓ followed by Tab to insert an editable
path.
Escape dismisses suggestions first, then hides the editor. Use the paperclip
or right-click files in the browser and choose **Add to Prompt**. Each chip
represents a path such as `@src/main.swift`. Click it to remove it. FLASH
includes paths only. The CLI decides how to interpret them.

Use **Insert** or `⇧⌘Return` to paste the draft into the detected local Claude
Code or Codex process using bracketed paste. Review it in the terminal and
press Return there to submit. Use **Copy prompt** with other programs or
unrecognized launchers. Each pane keeps a separate draft in memory when you hide the
editor or switch tabs. Drafts are excluded from saved workspaces.

### Dock reminders for agent sessions

On macOS, a red badge at the **upper-left** of the Dock icon counts sessions
that need attention from Codex or Claude Code. Each tab counts once, even when
several of its split panes need attention. The quick terminal is another session.

- A completed turn creates an unread reminder after a one-second stability
  check. Focusing that pane in the active app clears its completion reminder.
- An observed approval/input prompt is shown immediately. Viewing it does not
  clear it; the agent must resume or leave the waiting state.
- Background tabs, unfocused splits, and hidden sidebars remain monitored at
  a reduced polling rate. Closing a pane removes its reminder.
- Zero hides the badge; counts above 99 display `99+`. Existing terminal-bell
  badges and custom app icons remain independent.

These reminders reuse the observational activity signals described above, not
official agent hooks. In particular, Claude's text-based prompts can be missed
or misclassified when its interface changes or old prompt text remains visible.
Output silence, progress reaching 100%, and progress-display timeouts do not by
themselves mean a turn is complete. Counts stay in memory and reset on relaunch;
no notification permission, agent credentials, or outbound service is required.
Changed-PID discovery preserves fast first rounds while lookup is pending, but
same-PID `exec` launches or agents that exit before identification can still be
missed. See [behavior, limitations, and validation](flash/session-attention.md).

### A project file browser tied to each session

Open the file sidebar to browse the selected session's shell-reported working
directory without leaving the terminal. It follows that session as the working
directory changes. The selected file-type filters belong to the session and
are restored with it.

The **Changes** badge counts each modified file once. Open the tab to see
the current branch and review changes across the working tree. A partially
staged file appears in both **Staged** and **Unstaged** with separate diffs.

Click a filename to expand a read-only preview in place. Click again to
collapse it, or choose **Expand Diff** for a larger view. Use the paperclip
to add the current working file's path to your prompt. The preview refreshes
as files change. Use the refresh button to check again at any time.

The viewer uses the system Git without loading custom Git commands or
global ignore settings. Projects using custom filters such as Git LFS may
show different results in the CLI. Diff previews are limited to 256 KiB
and 5,000 lines.

The default list puts folders first. Click a folder arrow to descend into it.
The sidebar shows up to three levels of the current branch. Use the directory
menu to jump to an ancestor. Choose **… → Show Date and Kind Columns** to
sort by name or modification date.

Use **…** to create a file or folder, paste files, or show hidden files.
If you create a hidden file such as `.env`, the footer confirms creation
even when hidden files are filtered out.
Copy and Trash appear in the footer when items are selected.
Right-click to copy a relative or absolute path, rename, duplicate,
or reveal an item in Finder. The browser
supports multiple selection, Finder copy and paste, and live updates.
When the list has focus, use `⌘↑` for the parent, `⌘↓` to open a selection,
`⌘F` to filter by name, `⇧⌘.` for hidden files, and `⌘Delete` to trash items.

File mutations are rooted in the directory the browser originally opened and
revalidated before use. The implementation uses descriptor-anchored operations
and fails closed when a root or destination changes unexpectedly, reducing
symlink-swap and time-of-check/time-of-use risks during copy, paste, rename,
duplicate, and trash operations.

### Native actions for file paths printed in the terminal

When terminal output contains a detected local file path, FLASH-Ghostty resolves
it against the source session's working directory and presents native actions
instead of blindly launching it. Relative paths, home-relative paths, `file:`
URLs, and compiler-style `path:line:column` locations are recognized. The line
and column suffixes identify the file but are not currently passed to an editor
for cursor navigation.

Depending on the target and the available applications, the menu can offer:

- **Open in _Application_**;
- **Open With**;
- **Show in File Browser** when the file belongs to the session's browser root;
  or
- **Show in Finder** for targets outside that root.

Unsafe executable targets are reveal-only. Before an action is dispatched, the
source window, session, surface, working-directory relationship, and file
identity are checked again so a delayed menu action cannot silently act on a
different session or substituted file.

### Command blocks

In a shell with OSC 133 prompt and input markers, hover over a completed
command and click **…** to copy its command, output, or both. Choose
**Pin Command** to bookmark its start. These pins share the five slots on
the right edge. Use `⌘↑` and `⌘↓` to jump between prompts. The command
palette also offers **Copy Last Command** and **Copy Last Output**.
Both skip empty prompts. The bundled zsh integration also skips input
canceled with `Ctrl+C` before execution.
Copying a multiline command preserves blank lines in a here-document.

Actions require a following prompt. Draft input, alternate screens and apps
with mouse reporting are excluded. The hover scan is limited to 2,048 rows.
When the source has scrolled away or the output is empty, copying that
output leaves the clipboard unchanged.

### Scrollback pins for long-running work

Move the pointer to the top-right corner of a terminal pane to reveal
**Add Pin**, or choose **Pin Current Position** in the command palette.
The button stays visible with VoiceOver, Switch Control or Full Keyboard Access.

- Pin up to five positions per pane, including the newest output.
- Click a numbered pin to jump back. Right-click it to remove it.
- Scroll up to reveal **Scroll to Bottom** in the bottom-right corner.
  The arrow disappears when you reach the newest output.

Pins follow their terminal rows through new output and window resizing. A pin
expires when its row is removed from terminal history. Switching to another
terminal screen temporarily disables its pins; returning to their screen makes
them available again. Pins live with their terminal surface and are not part
of saved-session restoration.

For new sessions, FLASH-Ghostty sets
`CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1` by default so Claude Code output remains
in terminal-owned scrollback where pins can address it. This can be cleared in
the user configuration if alternate-screen behavior is preferred.

### Feedback when copying terminal text

Select terminal text, then right-click in that terminal to copy it directly.
A **Copied to Clipboard** notice appears in that terminal for three seconds after the
clipboard write succeeds. The notice leaves terminal input and scrolling
available, and each split shows feedback for its own selection.

Right-clicking in the file browser still opens its normal context menu.
Set `right-click-action = context-menu` to restore the terminal context menu.

### Honest workspace restoration

On launch, FLASH-Ghostty can offer to restore the previous workspace or start
fresh. Restoration reconstructs the durable structure of the workspace:

- windows, native tab groups, session order, and selected session;
- custom session names and working directories;
- split trees and the focused split;
- session-sidebar and file-sidebar visibility; and
- the selected file-type filters for each session.

It does **not** pretend that a terminal process survived. Running commands,
terminal output, Codex processes, and Claude Code processes cannot be resumed by
this feature. Instead, restored terminals start new processes in their recorded
working directories. The launch prompt states that limitation before the user
chooses to restore.

## What remains Ghostty

FLASH-Ghostty continues to use Ghostty's shared terminal engine and native macOS
application foundation. That includes standards-oriented terminal emulation,
GPU-accelerated Metal rendering, shell integration, windows, tabs, splits,
themes, key bindings, and the broader Ghostty configuration model.

The FLASH workspace features described above are currently macOS-specific. The
repository still contains Ghostty's shared Zig core and other platform code,
but this fork's product work and validation are centered on the macOS app.

## Build from source

FLASH-Ghostty currently targets macOS 13 or later. Building the macOS app from
the current `main` branch requires:

- Zig 0.16.0;
- Xcode 26 with the macOS 26 SDK and Metal Toolchain; and
- [Nushell](https://www.nushell.sh/) for the macOS build driver.

Clone the fork:

```shell
git clone https://github.com/tourzhao/flash-ghostty.git
cd flash-ghostty
```

Build the shared core, then the debug macOS app with the FLASH product overlay:

```shell
zig build -Demit-macos-app=false

macos/build.nu \
  --configuration Debug \
  --xcconfig "$PWD/macos/Configurations/FlashGhostty.Debug.xcconfig" \
  --locked-packages \
  --action build
```

The app bundle is written to
`macos/build/Debug/FLASH-Ghostty.app`. This local development build does not
require release-signing or notarization credentials.

Useful development checks include:

```shell
# Shared Zig tests
zig build test

# A targeted Zig test
zig build test -Dtest-filter="test name"

# macOS unit tests
macos/build.nu --configuration Debug --locked-packages --action test

# Swift lint and formatting
swiftlint lint --strict --fix
```

See [HACKING.md](HACKING.md) for the inherited Ghostty development notes and
[flash/README.md](flash/README.md) for the fork overlay and maintainer release
architecture. Some inherited documents still use the upstream Ghostty name
where they describe the shared core.

## Configuration

Open **FLASH-Ghostty → Settings…** (`⌘,`) and use `⌘F` to find a setting.
Preview a font or hover over a theme before applying it. Adjust stroke
weight, minimum contrast, inactive pane opacity, terminal colors,
transparency, cursor and clipboard behavior, window layout, and session
restoration. The Workspace category adjusts session-label size, both sidebar
widths, session card height, and hidden files. Click **Apply** to save and reload.
Click **Revert** to discard unapplied changes. Window layout changes apply to
newly opened windows.

Appearance → **Interface theme** offers **Light**, **Dark**, and **Follow system**
for the session sidebar, file browser, settings, and window controls. Terminal
color themes remain a separate choice. Use the sliders button beside the session
search field to adjust text size and card height (48–200 pt). Click **Done** to
apply both choices across sessions. Taller cards show more of the last
instruction. Sessions without a previous instruction show the working directory
when available.

The sidebar defaults to 12 pt Roboto titles, 11 pt subtitles and 48 pt rows.
Use `⌘+` and `⌘−` to zoom the focused terminal, session list and file browser
together. `⌘0` restores the configured terminal size and the corresponding
sidebar sizes. Each point above or below 13 pt shifts both sidebars by one
point, within 9–24 pt. Zoom leaves the saved base size and card height intact.

The bundled dark theme uses a warm charcoal background, 13 pt Hack,
16 pt line height, and 16 pt padding on all sides. To adjust terminal
spacing, set `adjust-cell-height`,
`window-padding-x`, or `window-padding-y` in your configuration. Choosing another
terminal theme replaces these theme defaults. FLASH-Ghostty registers its
bundled fonts only inside the app.

In **Settings → Terminal → Shell**, **Two-line prompt** places the current
directory and the last nonzero exit status above the input. This applies
to new sessions with the standard macOS zsh prompt. Custom prompts keep
their own appearance. **Start at the bottom** positions the first prompt
near the bottom. Zsh still controls editing and scrolling, so clearing the
screen can return the prompt to the top. To disable these options manually,
set `macos-context-prompt = false` or `macos-prompt-at-bottom = false`.

**Command dividers** toggles the thin line
between commands. It follows primary prompt markers (OSC 133) from shell
integration. Wrapped lines, continuation prompts, and alternate-screen apps
get no extra rules. Dividers leave copied text, line numbers, and scrollback
unchanged. To disable them in your configuration, set
`macos-command-dividers = false`.

Terminal choices made in this window are saved separately in
`~/Library/Application Support/com.flashghostty.app/gui-config.ghostty`.
They override manual configuration files, included files, and command-line
values. Each setting's reset button removes that GUI override and restores
configuration inheritance. Manual files and their comments remain untouched.
With `GHOSTTY_CONFIG_PATH`, the GUI instead uses `<config-path>.gui.ghostty`.
Launching with `--config-default-files=false` also disables default GUI settings.
Workspace preferences retain their existing application defaults storage.
The Advanced menu provides access to both configuration files in a text editor.

FLASH-Ghostty keeps its runtime state separate from the official Ghostty app.
On macOS, the primary user configuration is:

```text
~/Library/Application Support/com.flashghostty.app/config.ghostty
```

The product-scoped fallback is:

```text
$XDG_CONFIG_HOME/flash-ghostty/config.ghostty
```

When `XDG_CONFIG_HOME` is unset, its usual fallback is
`~/.config/flash-ghostty/config.ghostty`. Caches, themes, crash state, and SSH
state also use the `flash-ghostty` filesystem namespace rather than Ghostty's.

Product defaults are loaded before the user configuration, so user settings
win. The current FLASH defaults enable window state saving, select the session
sidebar titlebar, and keep Claude Code on terminal-owned scrollback. To restore
Claude Code's alternate screen, add this to the user configuration:

```text
env = CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=
```

The general [Ghostty configuration
documentation](https://ghostty.org/docs/config) remains useful for settings
inherited from the shared core; use the FLASH-specific paths above when editing
this fork's configuration.

## Validation

The `FLASH-Ghostty Branch Validation` workflow checks the product overlay and
runs the shared Zig and `libghostty-vt` tests, strict Swift lint, macOS unit
tests, and seven critical end-to-end UI suites:

- session sidebar;
- file browser;
- project changes and prompt editing;
- terminal clipboard;
- surface navigation;
- window lifecycle; and
- session restoration.

CI runs the AppleScript focus regression inside the isolated test app. It
checks real windows, native tabs, and the public scripting dictionary without
requiring cross-process Automation consent. Local UI tests retain the external
AppleScript check and may prompt for permission. Neither path approves prompts.

To exercise installed CLIs, set `FLASH_TEST_CLAUDE_PATH` or
`FLASH_TEST_CODEX_PATH` to an absolute executable path in the UI test
runner environment. Run `GhosttyPromptUITests/testRealClaude` or
`GhosttyPromptUITests/testRealCodex`. These opt-in tests use a temporary
repository and test credentials. They insert a multiline draft, verify the
file reference and continue editing without submitting the prompt.

CI also builds a universal Release-configuration app for `arm64` and `x86_64`
and verifies the FLASH-Ghostty bundle identity. Developer ID signing and
notarization are intentionally outside normal branch validation. CI currently
pins Xcode 26.6, Nushell 0.115.1, and SwiftLint 0.65.1 in addition to the Zig
version declared by the repository.

## Relationship to Ghostty

FLASH-Ghostty is not an official Ghostty release and is not maintained by the
Ghostty project. It is a downstream fork that aims to keep the product-specific
workspace layer isolated enough to continue incorporating upstream Ghostty
work.

- Upstream project: [ghostty-org/ghostty](https://github.com/ghostty-org/ghostty)
- Upstream documentation: [ghostty.org/docs](https://ghostty.org/docs)

FLASH-specific session, file-browser, navigation, restoration, and product
identity behavior belongs to this fork rather than to the upstream Ghostty
project.

## Contributing

Use this repository's pull requests for FLASH-specific contributions, and use
[AGENTS.md](AGENTS.md) for the expected development commands. Changes to
FLASH-owned macOS features generally live under
`macos/Sources/Flash/` or the session workspace views, while reusable terminal
behavior remains in the shared Zig core.

[CONTRIBUTING.md](CONTRIBUTING.md) and [HACKING.md](HACKING.md) are inherited
from Ghostty and remain useful references for shared-core conventions. Their
upstream issue links, vouching process, and maintainer policies describe the
Ghostty project, not the contribution process for this fork.

## License

FLASH-Ghostty is distributed under the [MIT License](LICENSE). The repository
retains Ghostty's copyright notices and upstream attribution.
