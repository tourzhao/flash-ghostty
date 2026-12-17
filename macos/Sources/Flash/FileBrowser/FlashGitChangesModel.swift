import Combine
import Foundation

@MainActor
final class FlashGitChangesModel: ObservableObject {
    private let treeMonitor = FlashFileBrowserDirectoryMonitor(
        debounceNanoseconds: 1_250_000_000, recursive: true
    )
    private let indexMonitor = FlashFileBrowserDirectoryMonitor()
    private var directory: URL?
    private var reader: FlashGitReader?
    private var scanTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var pendingRefresh = false
    private var showsChanges = false
    private var delayedScan: Task<Void, Never>?

    @Published private(set) var root: URL?
    @Published private(set) var branchName: String?
    @Published private(set) var changedFileCount: Int?
    @Published private(set) var referenceURL: URL?
    @Published private(set) var sections: [FlashGitChange.Section: [FlashGitChange]] = [:]
    @Published private(set) var selection: FlashGitChange?
    @Published private(set) var patch: FlashGitPatch?
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?

    func stop() {
        delayedScan?.cancel()
        delayedScan = nil
        scanTask?.cancel()
        scanTask = nil
        diffTask?.cancel()
        diffTask = nil
        treeMonitor.stop()
        indexMonitor.stop()
        pendingRefresh = false
        directory = nil
        reader = nil
        isLoading = false
        message = nil
        root = nil
        branchName = nil
        changedFileCount = nil
        sections = [:]
        select(nil)
    }

    func observe(_ directory: URL?, showsChanges: Bool) {
        let changed = self.directory != directory
        if changed { stop() }
        self.showsChanges = showsChanges
        guard let directory else {
            message = "Waiting for the terminal’s working directory."
            return
        }
        self.directory = directory
        if showsChanges {
            delayedScan?.cancel()
            delayedScan = nil
            if scanTask != nil {
                isLoading = true
            } else {
                refresh()
            }
        } else {
            if selection != nil { select(nil) }
            if changed { scheduleRefresh() }
        }
    }

    /// Brief tab visits should not start Git. During sustained edits, sample
    /// the Files badge less frequently than a visible diff.
    private func scheduleRefresh() {
        if showsChanges { refresh(); return }
        guard delayedScan == nil else { return }
        let delay = changedFileCount == nil ? 450 : 3_000
        delayedScan = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            self?.delayedScan = nil
            self?.refresh()
        }
    }

    /// One in-flight scan and one coalesced follow-up. Start the recursive
    /// stream before sampling status so edits during the first scan are seen.
    func refresh() {
        guard let directory else { return }
        if scanTask != nil {
            pendingRefresh = true
            return
        }
        if showsChanges { isLoading = true }
        scanTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.finishScan() } }
            do {
                let reader = try await Self.background { try FlashGitReader(directory: directory) }
                guard !Task.isCancelled, let self else { return }
                guard let reader else {
                    clear("This folder isn’t in a Git working tree.")
                    return
                }
                treeMonitor.watch(reader.root) { [weak self] _ in self?.scheduleRefresh() }
                // Linked worktrees store the index outside the working tree.
                if !reader.metadata.path.hasPrefix(reader.root.path + "/") {
                    indexMonitor.watch(reader.metadata) { [weak self] _ in self?.scheduleRefresh() }
                } else {
                    indexMonitor.stop()
                }
                let result = try await Self.background { try reader.status() }
                guard !Task.isCancelled else { return }
                let previous = root == reader.root && showsChanges ? selection : nil
                self.reader = reader
                if root != reader.root { root = reader.root }
                if branchName != result.branchName { branchName = result.branchName }
                if changedFileCount != result.changedFileCount { changedFileCount = result.changedFileCount }
                if message != nil { message = nil }
                if sections != result.sections { sections = result.sections }
                if let previous, let current = sections[previous.section]?.first(where: { $0.id == previous.id }) {
                    select(current)
                } else if selection != nil {
                    select(nil)
                }
            } catch {
                if !Task.isCancelled { self?.clear(error.localizedDescription) }
            }
        }
    }

    private func finishScan() {
        scanTask = nil
        if isLoading { isLoading = false }
        if pendingRefresh {
            pendingRefresh = false
            refresh()
        }
    }

    private func clear(_ message: String) {
        treeMonitor.stop()
        indexMonitor.stop()
        reader = nil
        root = nil
        branchName = nil
        changedFileCount = nil
        sections = [:]
        select(nil)
        self.message = message
    }

    func select(_ change: FlashGitChange?) {
        diffTask?.cancel()
        diffTask = nil
        if change != selection {
            patch = nil
            referenceURL = nil
        }
        selection = change
        message = nil
        guard let change, let reader else { return }
        diffTask = Task { [weak self] in
            do {
                let (result, url) = try await Self.background {
                    (try FlashGitPatch(reader.diff(change)), reader.referenceURL(for: change))
                }
                guard !Task.isCancelled, let self else { return }
                if referenceURL != url { referenceURL = url }
                if patch != result { patch = result }
            } catch {
                guard !Task.isCancelled else { return }
                self?.patch = nil
                self?.referenceURL = nil
                self?.message = error.localizedDescription
            }
        }
    }

    func validateReference(_ url: URL, in directory: URL) async -> Bool {
        guard showsChanges, directory == self.directory, let reader, let selection,
              url == referenceURL else { return false }
        let valid = try? await Self.background { reader.referenceURL(for: selection) == url }
        guard !Task.isCancelled, showsChanges, directory == self.directory,
              self.selection == selection, referenceURL == url else { return false }
        if valid != true { refresh(); return false }
        return true
    }

    private static func background<Result: Sendable>(
        _ work: @Sendable @escaping () throws -> Result
    ) async throws -> Result {
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try work()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
