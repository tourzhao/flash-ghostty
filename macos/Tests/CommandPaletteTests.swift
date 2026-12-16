//
//  CommandPaletteTests.swift
//  GhosttyTests
//
//  Tests for command palette query filtering and match ranking.
//

import Testing
import SwiftUI
@testable import Ghostty

struct CommandPaletteFilterTests {
    @MainActor
    @Test func waitingPaneActionMatchesStatusAndTaskLanguage() {
        var submitted = false
        let jump = TerminalWaitingPaneNavigation.command { submitted = true }
        for query in ["actions:waiting", "needs input", "Jump to Next Session", "Needing Input"] {
            #expect(PaletteSearch(query).results(in: [jump]) == [jump])
        }
        #expect(PaletteSearch("sessions:waiting").results(in: [jump]).isEmpty)
        #expect(!submitted)
        jump.action()
        #expect(submitted)
    }

    @MainActor
    @Test func exactWaitingAliasesBeatIncidentalSessionMatches() {
        let busy = CommandOption(title: "Focus: api", kind: .session, description: "Waiting · Codex") {}
        let project = CommandOption(title: "Focus: Waiting", kind: .session) {}
        let approval = CommandOption(title: "Focus: web", kind: .session, subtitle: "Pane 2 · Needs input") {}
        let jump = TerminalWaitingPaneNavigation.command {}
        let options = sortedTerminalPaletteOptions([busy, project, approval, jump])
        for query in ["waiting", "  WaItInG ", "needs input", "actions:waiting"] {
            #expect(PaletteSearch(query).results(in: options).first == jump)
        }
        #expect(PaletteSearch("sessions:waiting").results(in: options) == [project, busy])
        #expect(PaletteSearch("sessions:needs input").results(in: options) == [approval])
        #expect(PaletteSearch("wait").results(in: options).first == project)
    }

    @Test func jumpOptionsUseEachPanesOwnProjectAndTool() {
        func pane(_ index: Int, _ path: String?, _ tool: TerminalSessionTool, name: String? = nil) -> TerminalPalettePane {
            TerminalPalettePane(
                titleOverride: name, terminalTitle: "Working", pwd: path, paneNumber: index, usesSidebar: true, tool: tool
            )
        }
        let panes = [
            pane(1, "/work/api", .codex), pane(2, "/work/web", .claudeCode),
            pane(1, "/other/api", .terminal), pane(2, "/other/web", .terminal, name: "  My Shell  "),
            pane(3, nil, .claudeCode)
        ]
        let titles = TerminalSessionSidebarLabel.projectTitles(for: panes.compactMap(\.sidebarLabel))
        let options = panes.map { $0.option(projectTitles: titles) {} }
        #expect(options.map(\.title) == ["Focus: work/api", "Focus: web", "Focus: other/api", "Focus: My Shell", "Focus: Claude Code"])
        #expect(options[1].subtitle == "Pane 2 · /work/web")
        #expect(options[4].subtitle == "Pane 3")
        #expect(PaletteSearch("sessions:codex").results(in: options) == [options[0]])
        #expect(PaletteSearch("sessions:claude").results(in: options) == [options[4], options[1]])
    }

    @Test func blockedWaitingPanesDoNotPreventForwardOrWrappedJumps() {
        let current = NSObject()
        let blocked = NSObject()
        let waiting = NSObject()
        func jump(_ panes: [NSObject]) -> NSObject? {
            TerminalWaitingPaneNavigation.next(
                after: current, in: panes, canPresent: { $0 !== blocked }, needsInput: { $0 !== current }
            )
        }
        #expect(jump([current, blocked, waiting]) === waiting)
        #expect(jump([waiting, current, blocked]) === waiting)
        #expect(jump([current, blocked]) == nil)
    }

    @Test func waitingPaneNavigationFollowsSplitOrderThenWraps() {
        let shell = NSObject()
        let first = NSObject()
        let second = NSObject()
        let otherTab = NSObject()
        let panes = [first, shell, second, otherTab]
        func next(_ current: NSObject?) -> NSObject? {
            TerminalWaitingPaneNavigation.next(after: current, in: panes) { $0 !== shell }
        }
        #expect(next(first) === second)
        #expect(next(shell) === second)
        #expect(next(second) === otherTab)
        #expect(next(otherTab) === first)
        #expect(next(nil) === first)
        #expect(next(NSObject()) === first)
    }

    @Test func waitingPaneNavigationNeverSelectsAResumedOrUnrelatedPane() {
        let current = NSObject()
        let sibling = NSObject()
        var waiting = [current, sibling]
        func next(in panes: [NSObject]) -> NSObject? {
            TerminalWaitingPaneNavigation.next(after: current, in: panes) { waiting.contains($0) }
        }
        #expect(next(in: []) == nil)
        #expect(next(in: [current, sibling]) === sibling)
        waiting = [current]
        #expect(next(in: [current, sibling]) === current)
        #expect(next(in: [sibling]) == nil)
        waiting = []
        #expect(next(in: [current, sibling]) == nil)
    }

    @Test func scopeOnlyFiltersKeepOriginalOrder() {
        let first = CommandOption(title: "Focus: B", kind: .session) {}
        let action = option(title: "Focus: Next Pane")
        let last = CommandOption(title: "Focus: A", kind: .session) {}
        let options = [first, action, last]
        #expect(PaletteSearch("   ").results(in: options) == options)
        #expect(PaletteSearch("  SeSsIoNs:  ").results(in: options) == [first, last])
        #expect(PaletteSearch("", scope: .sessions).results(in: options) == [first, last])
        #expect(PaletteSearch("actions:").results(in: options) == [action])
    }

    @Test func typedScopeOverridesButtonAndRanksOnlyThatKind() {
        let labelMatch = CommandOption(title: "Focus: Project", kind: .session) {}
        let pathMatch = CommandOption(title: "Focus: Shell", kind: .session, subtitle: "~/project") {}
        let action = option(title: "Open Project")
        let options = [action, pathMatch, labelMatch]
        let sessions = PaletteSearch("sessions:   project ", scope: .actions)
        #expect(sessions.scope == .sessions)
        #expect(sessions.query == "project")
        #expect(sessions.results(in: options) == [labelMatch, pathMatch])
        #expect(PaletteSearch("actions:project", scope: .sessions).results(in: options) == [action])
        #expect(PaletteSearch("project", scope: .actions).results(in: options) == [action])
        #expect(PaletteSearch("sessions:unknown").results(in: options).isEmpty)
    }

    @Test func colonsInNamesAndShortcutsRemainSearchable() {
        let session = CommandOption(title: "Focus: Host", kind: .session, subtitle: "~/sessions:archive") {}
        let split = CommandOption(title: "Split Right", symbols: ["⌘", "D"]) {}
        let options = [session, split]
        #expect(PaletteSearch("Focus:").results(in: options) == [session])
        #expect(PaletteSearch("~/sessions:archive").results(in: options) == [session])
        #expect(PaletteSearch("actions: ⌘d").results(in: options) == [split])
        #expect(PaletteSearch("sessions: ⌘D").results(in: options).isEmpty)
    }

    @Test func arrowsWrapAndRecoverFromEmptyOrShorterLists() {
        #expect(PaletteSearch.nextIndex(from: nil, count: 0, backwards: true) == nil)
        #expect(PaletteSearch.nextIndex(from: nil, count: 3, backwards: true) == 2)
        #expect(PaletteSearch.nextIndex(from: nil, count: 3, backwards: false) == 0)
        #expect(PaletteSearch.nextIndex(from: 0, count: 3, backwards: true) == 2)
        #expect(PaletteSearch.nextIndex(from: 2, count: 3, backwards: false) == 0)
        #expect(PaletteSearch.nextIndex(from: 8, count: 2, backwards: true) == 1)
        #expect(PaletteSearch.nextIndex(from: 8, count: 2, backwards: false) == 0)
    }

    private func option(
        title: String,
        subtitle: String? = nil,
        description: String? = nil,
        leadingColor: Color? = nil,
        sortKey: ObjectIdentifier? = nil
    ) -> CommandOption {
        CommandOption(
            title: title,
            subtitle: subtitle,
            description: description,
            leadingColor: leadingColor,
            sortKey: sortKey
        ) {}
    }

    /// Title matches outrank subtitle matches, which outrank description
    /// matches. Options that don't match at all are dropped.
    @Test func textMatchTiers() {
        let byDescription = option(title: "Alpha", description: "make it fast")
        let bySubtitle = option(title: "Beta", subtitle: "fast scrolling")
        let byTitle = option(title: "Fast Redraw")
        let noMatch = option(title: "Quit")

        let results = [noMatch, byDescription, bySubtitle, byTitle]
            .filteredAndSorted(query: "fast")

        #expect(results == [byTitle, bySubtitle, byDescription])
    }

    /// Options with equal scores keep their original relative order.
    @Test func tiesPreserveOriginalOrder() {
        let first = option(title: "New Window")
        let second = option(title: "New Tab")

        #expect([first, second].filteredAndSorted(query: "new") == [first, second])
        #expect([second, first].filteredAndSorted(query: "new") == [second, first])
    }

    @Test func initialsKeepUnicodeBoundariesAndFieldRanking() throws {
        let title = "  Éditeur\tde   项目\n📂 Files"
        let byTitle = option(title: title)
        let bySubtitle = option(title: "Other", subtitle: title)
        let byDescription = option(title: "Shell", description: title)
        let options = [byDescription, bySubtitle, byTitle]
        let query = "é项📂"
        #expect(PaletteSearch(query).results(in: options) == [byTitle, bySubtitle, byDescription])
        #expect(PaletteSearch("é项📂📂").results(in: options).isEmpty)
        let indices = try #require(title.matchedIndices(for: query))
        #expect(String(indices.map { title[$0] }) == "É项📂")
    }

    @Test func colorMatchesOutrankTextWithoutChangingTieOrder() throws {
        let name = try #require(NSColor.colorNames.first(where: { NSColor(named: $0) != nil }))
        let color = Color(nsColor: try #require(NSColor(named: name)))
        let first = option(title: "One", leadingColor: color)
        let second = option(title: "Two", leadingColor: color)
        let text = option(title: name)
        let options = [text, first, second]
        #expect(PaletteSearch(name).results(in: options) == [first, second, text])
        #expect(PaletteSearch("One").results(in: options) == [first])
    }

    @Test func colonPrefixesSortBeforeLongerCommandsWithoutChangingTitles() {
        let longer = option(title: "Focus Next: pane")
        let shorter = option(title: "Focus: shell")
        let options = sortedTerminalPaletteOptions([longer, shorter])
        #expect(options.map(\.title) == ["Focus: shell", "Focus Next: pane"])
    }

    /// Equal titles use their sort keys independent of input order.
    @Test func equalTitlesUseSortKey() {
        let firstKey = NSObject()
        let secondKey = NSObject()
        let first = option(
            title: "Focus: Shell",
            subtitle: "/tmp",
            sortKey: ObjectIdentifier(firstKey)
        )
        let second = option(
            title: "Focus: Shell",
            subtitle: "/tmp",
            sortKey: ObjectIdentifier(secondKey)
        )

        let forward = sortedTerminalPaletteOptions([first, second])
        let reverse = sortedTerminalPaletteOptions([second, first])
        #expect(forward == reverse)
    }
}
