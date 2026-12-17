import Combine
import Foundation

/// Store project preferences by absolute path so a pin can outlive its last
/// session. Never save tab IDs, search text, or task contents here.
struct SessionProjectPreferences: Codable, Equatable {
    private(set) var pinned: [String] = []
    private(set) var collapsed: Set<String> = []

    init(data: Data = Data()) {
        guard !data.isEmpty, let stored = try? JSONDecoder().decode(Self.self, from: data) else { return }
        var seen = Set<String>()
        pinned = stored.pinned.filter { $0.hasPrefix("/") && seen.insert($0).inserted }
        collapsed = stored.collapsed.filter { $0.hasPrefix("/") }
    }

    var data: Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }

    mutating func togglePin(_ path: String) {
        if let index = pinned.firstIndex(of: path) {
            pinned.remove(at: index)
        } else {
            pinned.append(path)
        }
    }

    mutating func toggleCollapsed(_ path: String) {
        if !collapsed.insert(path).inserted { collapsed.remove(path) }
    }

    mutating func expand(_ path: String) {
        collapsed.remove(path)
    }
}

/// One cache per workspace. Native tab selection remounts the sidebar, so
/// keeping this on the view would repeat disk access on every selection.
@MainActor
final class SessionProjectRoots: ObservableObject {
    @Published private(set) var paths: [String: String] = [:]
    private var checked: [String: TimeInterval] = [:]
    private let resolve: @Sendable (URL) -> URL?

    init(resolve: @escaping @Sendable (URL) -> URL? = { FlashProjectRoot.resolve($0) }) {
        self.resolve = resolve
    }

    /// Only the mounted sidebar runs this task. Recheck even negative results
    /// so a git init or worktree removal takes effect without changing tabs.
    func observe(_ directories: Set<String>) async {
        guard !directories.isEmpty else { return }
        while !Task.isCancelled {
            await refresh(directories)
            try? await Task.sleep(nanoseconds: 30_000_000_000)
        }
    }

    func refresh(_ directories: Set<String>, now: TimeInterval = ProcessInfo.processInfo.systemUptime) async {
        let pending = directories.filter { path in
            guard let timestamp = checked[path] else { return true }
            return now - timestamp >= 30
        }
        var roots = paths.filter { directories.contains($0.key) }
        if !pending.isEmpty {
            let task = Task.detached(priority: .utility) { [resolve] in
                var resolved: [String: String] = [:]
                for path in pending {
                    guard !Task.isCancelled else { break }
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    resolved[path] = resolve(directory)?.path ?? path
                }
                return resolved
            }
            let resolved = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled else { return }
            roots.merge(resolved) { _, new in new }
        }
        guard !Task.isCancelled else { return }
        checked = checked.filter { directories.contains($0.key) }
        for path in pending { checked[path] = now }
        if roots != paths { paths = roots }
    }
}
