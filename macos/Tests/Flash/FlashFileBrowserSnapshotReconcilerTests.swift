import Foundation
import Testing
@testable import Ghostty

@Suite
struct FlashFileBrowserSnapshotReconcilerTests {
    @Test
    func unchangedSnapshotDoesNotPublish() async {
        let items = (0..<1_000).map { index in
            makeItem("file\(index).swift", inode: UInt64(index + 1))
        }

        let result = await FlashFileBrowserSnapshotWorker()
            .reconcile(
                loadedItems: items,
                currentItems: items,
                showingHiddenFiles: false,
                transientTarget: nil
            )

        #expect(!result.shouldPublish)
        #expect(result.presentedItems == items)
    }

    @Test
    func changeInLastItemPublishesTheCompleteSnapshot() async {
        let currentItems = (0..<1_000).map { index in
            makeItem("file\(index).swift", inode: UInt64(index + 1))
        }
        var loadedItems = currentItems
        loadedItems[loadedItems.index(before: loadedItems.endIndex)] = makeItem(
            "updated.swift",
            inode: 1_001
        )

        let result = await FlashFileBrowserSnapshotWorker()
            .reconcile(
                loadedItems: loadedItems,
                currentItems: currentItems,
                showingHiddenFiles: false,
                transientTarget: nil
            )

        #expect(result.shouldPublish)
        #expect(result.presentedItems == loadedItems)
    }

    @Test
    func hiddenTargetChecksLiteralNameAndFullPath() {
        let parent = URL(fileURLWithPath: "/tmp/Project", isDirectory: true)
        let name = ".报告 #1%.swift"
        let targetURL = parent.appendingPathComponent(name)
        let target = FlashFileBrowserItem(
            url: targetURL, identity: .init(device: 1, inode: 1),
            name: name, displayName: "Localized Report", isDirectory: false,
            isPackage: false, isSymbolicLink: true, isHidden: true, modificationDate: nil
        )
        let unrelated = FlashFileBrowserItem(
            url: parent.appendingPathComponent("other").appendingPathComponent(name),
            identity: .init(device: 1, inode: 2), name: name, isDirectory: false,
            isPackage: false, isSymbolicLink: false, isHidden: true, modificationDate: nil
        )
        let result = FlashFileBrowserSnapshotReconciler.reconcile(
            loadedItems: [unrelated, target], currentItems: [],
            showingHiddenFiles: false, transientTarget: targetURL
        )
        #expect(result.presentedItems == [target])
        #expect(result.containsTransientTarget)

        let missing = FlashFileBrowserSnapshotReconciler.reconcile(
            loadedItems: [unrelated], currentItems: [target],
            showingHiddenFiles: false, transientTarget: targetURL
        )
        #expect(missing.presentedItems.isEmpty)
        #expect(!missing.containsTransientTarget)
    }

    @Test
    func visibleTargetRemainsPresentAcrossHiddenFilePreferences() {
        let visible = makeItem("unhidden", inode: 1)
        for showingHiddenFiles in [false, true] {
            let result = FlashFileBrowserSnapshotReconciler.reconcile(
                loadedItems: [visible], currentItems: [visible],
                showingHiddenFiles: showingHiddenFiles, transientTarget: visible.url
            )
            #expect(result.containsTransientTarget)
            #expect(!result.shouldPublish)
        }
    }

    @Test
    func identityChangeAtTheSamePathPublishes() async {
        let current = makeItem("stable.swift", inode: 1)
        let replacement = makeItem("stable.swift", inode: 2)

        let result = await FlashFileBrowserSnapshotWorker()
            .reconcile(
                loadedItems: [replacement],
                currentItems: [current],
                showingHiddenFiles: false,
                transientTarget: nil
            )

        #expect(result.shouldPublish)
        #expect(result.presentedItems == [replacement])
        #expect(result.presentedItems.first?.url == current.url)
        #expect(result.presentedItems.first?.identity != current.identity)
    }

    private func makeItem(
        _ name: String,
        inode: UInt64
    ) -> FlashFileBrowserItem {
        FlashFileBrowserItem(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            identity: .init(device: 1, inode: inode),
            name: name,
            isDirectory: false,
            isPackage: false,
            isSymbolicLink: false,
            isHidden: false,
            modificationDate: nil
        )
    }
}
