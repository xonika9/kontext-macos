import Foundation

public struct FinderMenuActionContext: Equatable, Sendable {
    public let menuKind: MenuKind
    public let action: ActionID
    public let templateID: String?

    public init(menuKind: MenuKind, action: ActionID, templateID: String? = nil) {
        self.menuKind = menuKind
        self.action = action
        self.templateID = templateID
    }
}

public struct FinderMenuTemplateItem: Equatable, Sendable {
    public let templateID: String
    public let tag: Int

    public init(templateID: String, tag: Int) {
        self.templateID = templateID
        self.tag = tag
    }
}

public struct FinderMenuRegistration: Equatable, Sendable {
    public let menuKind: MenuKind
    public let copyPathTag: Int
    public let openInVSCodeTag: Int
    public let templateItems: [FinderMenuTemplateItem]

    public init(
        menuKind: MenuKind,
        copyPathTag: Int,
        openInVSCodeTag: Int,
        templateItems: [FinderMenuTemplateItem]
    ) {
        self.menuKind = menuKind
        self.copyPathTag = copyPathTag
        self.openInVSCodeTag = openInVSCodeTag
        self.templateItems = templateItems
    }

    public func tag(forTemplateID templateID: String) -> Int? {
        templateItems.first { $0.templateID == templateID }?.tag
    }
}

/// Lock-safe bounded registry mapping XPC-safe `NSMenuItem.tag` integers back to
/// the originating Finder menu kind, action, and template ID.
public final class FinderMenuContextStore: @unchecked Sendable {
    public static let defaultMaxSnapshots = 32

    private let maxSnapshots: Int
    private let lock = NSLock()
    private var nextTag = 1
    private var snapshots: [[Int]] = []
    private var contextsByTag: [Int: FinderMenuActionContext] = [:]

    public init(maxSnapshots: Int = defaultMaxSnapshots) {
        self.maxSnapshots = max(1, maxSnapshots)
    }

    public var snapshotCount: Int {
        lock.withLock { snapshots.count }
    }

    public var trackedTagCount: Int {
        lock.withLock { contextsByTag.count }
    }

    /// Registers a menu snapshot and allocates unique positive tags for its actions.
    /// Returns `nil` for `.sidebar`, which Kontext intentionally does not populate.
    public func registerMenu(
        menuKind: MenuKind,
        templateIDs: [String]
    ) -> FinderMenuRegistration? {
        guard menuKind != .sidebar else {
            return nil
        }

        return lock.withLock {
            var allocatedTags: [Int] = []
            allocatedTags.reserveCapacity(2 + templateIDs.count)

            let copyPathTag = allocateTagLocked()
            contextsByTag[copyPathTag] = FinderMenuActionContext(
                menuKind: menuKind,
                action: .copyPath,
                templateID: nil
            )
            allocatedTags.append(copyPathTag)

            let openInVSCodeTag = allocateTagLocked()
            contextsByTag[openInVSCodeTag] = FinderMenuActionContext(
                menuKind: menuKind,
                action: .openInVSCode,
                templateID: nil
            )
            allocatedTags.append(openInVSCodeTag)

            var templateItems: [FinderMenuTemplateItem] = []
            templateItems.reserveCapacity(templateIDs.count)
            for templateID in templateIDs {
                let tag = allocateTagLocked()
                contextsByTag[tag] = FinderMenuActionContext(
                    menuKind: menuKind,
                    action: .createFile,
                    templateID: templateID
                )
                allocatedTags.append(tag)
                templateItems.append(FinderMenuTemplateItem(templateID: templateID, tag: tag))
            }

            snapshots.append(allocatedTags)
            while snapshots.count > maxSnapshots {
                let evictedTags = snapshots.removeFirst()
                for tag in evictedTags {
                    contextsByTag.removeValue(forKey: tag)
                }
            }

            return FinderMenuRegistration(
                menuKind: menuKind,
                copyPathTag: copyPathTag,
                openInVSCodeTag: openInVSCodeTag,
                templateItems: templateItems
            )
        }
    }

    public func resolve(tag: Int) -> FinderMenuActionContext? {
        guard tag > 0 else {
            return nil
        }
        return lock.withLock {
            contextsByTag[tag]
        }
    }

    public func resolve(tag: Int, expectedAction: ActionID) -> FinderMenuActionContext? {
        guard let context = resolve(tag: tag), context.action == expectedAction else {
            return nil
        }
        return context
    }

    private func allocateTagLocked() -> Int {
        while true {
            let candidate = nextTag
            nextTag = nextTag == Int.max ? 1 : nextTag + 1
            if contextsByTag[candidate] == nil {
                return candidate
            }
        }
    }
}
