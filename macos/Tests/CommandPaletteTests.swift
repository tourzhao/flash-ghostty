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
