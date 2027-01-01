import Darwin
import Foundation
import KontextCore
import ServiceManagement

@MainActor
protocol LoginItemServicing: AnyObject {
    var status: LoginItemController.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

@MainActor
final class LoginItemController {
    enum Status: Equatable {
        case disabled
        case enabled
        case requiresApproval
        case unavailable
    }

    private let service: any LoginItemServicing

    init(service: any LoginItemServicing = MainAppLoginItemService()) {
        self.service = service
    }

    var status: Status {
        service.status
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard status != .enabled else { return }
            try service.register()
        } else {
            guard status != .disabled else { return }
            try service.unregister()
        }
    }

    func openSystemSettings() {
        service.openSystemSettings()
    }
}

@MainActor
protocol SystemLoginItemServicing: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

@MainActor
private final class SystemLoginItemService: SystemLoginItemServicing {
    private let service = SMAppService.mainApp

    var status: SMAppService.Status {
        service.status
    }

    func register() throws {
        try service.register()
    }

    func unregister() throws {
        try service.unregister()
    }
}

@MainActor
final class MainAppLoginItemService: LoginItemServicing {
    private let service: any SystemLoginItemServicing
    private let fallback: LaunchAgentLoginItemService?

    convenience init(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) {
        self.init(
            service: SystemLoginItemService(),
            bundleURL: bundle.bundleURL,
            executableURL: bundle.executableURL,
            bundleIdentifier: bundle.bundleIdentifier ?? KontextConstants.appBundleIdentifier,
            homeDirectoryURL: fileManager.homeDirectoryForCurrentUser,
            fileManager: fileManager
        )
    }

    convenience init(
        service: any SystemLoginItemServicing,
        bundleURL: URL,
        executableURL: URL?,
        bundleIdentifier: String,
        homeDirectoryURL: URL,
        fileManager: FileManager = .default
    ) {
        let fallback: LaunchAgentLoginItemService?
        if let executableURL,
           Self.isInstalledInApplicationsFolder(
               bundleURL: bundleURL,
               homeDirectoryURL: homeDirectoryURL
           ) {
            let plistURL = homeDirectoryURL
                .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
                .appendingPathComponent("\(bundleIdentifier).plist")
            fallback = LaunchAgentLoginItemService(
                plistURL: plistURL,
                executableURL: executableURL,
                bundleIdentifier: bundleIdentifier,
                fileManager: fileManager
            )
        } else {
            fallback = nil
        }
        self.init(service: service, fallback: fallback)
    }

    static func isInstalledInApplicationsFolder(
        bundleURL: URL,
        homeDirectoryURL: URL
    ) -> Bool {
        let bundlePath = bundleURL.standardizedFileURL.path
        if bundlePath.hasPrefix("/Applications/") {
            return true
        }
        let userApplicationsPath = homeDirectoryURL
            .appendingPathComponent("Applications", isDirectory: true)
            .standardizedFileURL
            .path
        let userApplicationsPrefix = userApplicationsPath.hasSuffix("/")
            ? userApplicationsPath
            : userApplicationsPath + "/"
        return bundlePath.hasPrefix(userApplicationsPrefix)
    }

    init(
        service: any SystemLoginItemServicing,
        fallback: LaunchAgentLoginItemService?
    ) {
        self.service = service
        self.fallback = fallback
    }

    var status: LoginItemController.Status {
        switch service.status {
        case .notRegistered:
            return fallback?.status == .enabled ? .enabled : .disabled
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return fallback?.status ?? .unavailable
        @unknown default:
            return .unavailable
        }
    }

    func register() throws {
        if service.status == .notFound {
            guard let fallback else {
                throw LoginItemError.applicationMustBeInstalled
            }
            try fallback.register()
        } else {
            try service.register()
            try? fallback?.unregister()
        }
    }

    func unregister() throws {
        let shouldUnregisterSystem: Bool
        switch service.status {
        case .notFound, .notRegistered:
            shouldUnregisterSystem = false
        case .enabled, .requiresApproval:
            shouldUnregisterSystem = true
        @unknown default:
            shouldUnregisterSystem = true
        }

        var fallbackError: Error?
        do {
            try fallback?.unregister()
        } catch {
            fallbackError = error
        }
        if shouldUnregisterSystem {
            try service.unregister()
        }
        if let fallbackError {
            throw fallbackError
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
final class LaunchAgentLoginItemService: LoginItemServicing {
    private static let maxPlistByteCount = 65_536
    private static let expectedPlistKeys: Set<String> = [
        "Label",
        "ProgramArguments",
        "RunAtLoad",
        "LimitLoadToSessionType"
    ]

    private enum ExistingPlistState {
        case missing
        case owned(Int32, stat)
        case foreign
    }

    enum ExclusivePublishResult: Equatable {
        case published
        case alreadyExists
        case failed(Int32)
    }

    private let plistURL: URL
    private let executableURL: URL
    private let bundleIdentifier: String
    private let fileManager: FileManager
    private let beforePublish: (() throws -> Void)?
    private let beforeUnlinkVerification: (() throws -> Void)?

    init(
        plistURL: URL,
        executableURL: URL,
        bundleIdentifier: String,
        fileManager: FileManager = .default,
        beforePublish: (() throws -> Void)? = nil,
        beforeUnlinkVerification: (() throws -> Void)? = nil
    ) {
        self.plistURL = plistURL
        self.executableURL = executableURL
        self.bundleIdentifier = bundleIdentifier
        self.fileManager = fileManager
        self.beforePublish = beforePublish
        self.beforeUnlinkVerification = beforeUnlinkVerification
    }

    var status: LoginItemController.Status {
        let directoryPath = Self.normalizedDirectoryPath(for: plistURL.deletingLastPathComponent())
        let directoryDescriptor = open(directoryPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directoryDescriptor >= 0 else {
            return .disabled
        }
        defer {
            close(directoryDescriptor)
        }
        guard case let .owned(descriptor, _) = inspectExistingPlist(
            in: directoryDescriptor,
            name: plistURL.lastPathComponent
        ) else {
            return .disabled
        }
        close(descriptor)
        return .enabled
    }

    private static func normalizedDirectoryPath(for directory: URL) -> String {
        var path = directory.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private func inspectExistingPlist(in directoryDescriptor: Int32, name: String) -> ExistingPlistState {
        let descriptor = name.withCString { entryName in
            openat(directoryDescriptor, entryName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            return errno == ENOENT ? .missing : .foreign
        }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == getuid(),
              fileStat.st_size > 0,
              fileStat.st_size <= Self.maxPlistByteCount else {
            close(descriptor)
            return .foreign
        }

        guard let data = KontextConstants.readAll(from: descriptor, maxBytes: Self.maxPlistByteCount) else {
            close(descriptor)
            return .foreign
        }

        guard isOwnedPlistData(data) else {
            close(descriptor)
            return .foreign
        }
        return .owned(descriptor, fileStat)
    }

    private func isOwnedPlistData(_ data: Data) -> Bool {
        guard let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  format: nil
              ) as? [String: Any],
              Set(plist.keys) == Self.expectedPlistKeys,
              plist["Label"] as? String == bundleIdentifier,
              plist["ProgramArguments"] as? [String] == [executableURL.path],
              Self.isBooleanTrue(plist["RunAtLoad"]),
              plist["LimitLoadToSessionType"] as? String == "Aqua" else {
            return false
        }
        return true
    }

    private static func isBooleanTrue(_ value: Any?) -> Bool {
        guard let value else { return false }
        let cfValue = value as CFTypeRef
        return CFGetTypeID(cfValue) == CFBooleanGetTypeID() && (value as? Bool) == true
    }

    static func publishExclusively(from tempURL: URL, to destinationURL: URL) -> ExclusivePublishResult {
        let fromDirectoryDescriptor = open(
            normalizedDirectoryPath(for: tempURL.deletingLastPathComponent()),
            O_RDONLY | O_DIRECTORY | O_CLOEXEC
        )
        guard fromDirectoryDescriptor >= 0 else {
            return .failed(errno)
        }
        defer {
            close(fromDirectoryDescriptor)
        }

        let toDirectoryDescriptor = open(
            normalizedDirectoryPath(for: destinationURL.deletingLastPathComponent()),
            O_RDONLY | O_DIRECTORY | O_CLOEXEC
        )
        guard toDirectoryDescriptor >= 0 else {
            return .failed(errno)
        }
        defer {
            close(toDirectoryDescriptor)
        }

        return publishExclusively(
            fromDirectory: fromDirectoryDescriptor,
            tempName: tempURL.lastPathComponent,
            toDirectory: toDirectoryDescriptor,
            destinationName: destinationURL.lastPathComponent
        )
    }

    static func publishExclusively(
        in directoryDescriptor: Int32,
        from tempName: String,
        to destinationName: String,
        renameExclusive: (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, UInt32) -> Int32 = {
            fromDirectory, fromName, toDirectory, toName, flags in
            renameatx_np(fromDirectory, fromName, toDirectory, toName, flags) == 0 ? 0 : errno
        },
        linkExclusive: (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, Int32) -> Int32 = {
            fromDirectory, fromName, toDirectory, toName, flags in
            linkat(fromDirectory, fromName, toDirectory, toName, flags) == 0 ? 0 : errno
        }
    ) -> ExclusivePublishResult {
        publishExclusively(
            fromDirectory: directoryDescriptor,
            tempName: tempName,
            toDirectory: directoryDescriptor,
            destinationName: destinationName,
            renameExclusive: renameExclusive,
            linkExclusive: linkExclusive
        )
    }

    private static func publishExclusively(
        fromDirectory: Int32,
        tempName: String,
        toDirectory: Int32,
        destinationName: String,
        renameExclusive: (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, UInt32) -> Int32 = {
            fromDirectory, fromName, toDirectory, toName, flags in
            renameatx_np(fromDirectory, fromName, toDirectory, toName, flags) == 0 ? 0 : errno
        },
        linkExclusive: (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, Int32) -> Int32 = {
            fromDirectory, fromName, toDirectory, toName, flags in
            linkat(fromDirectory, fromName, toDirectory, toName, flags) == 0 ? 0 : errno
        }
    ) -> ExclusivePublishResult {
        tempName.withCString { fromName in
            destinationName.withCString { toName in
                while true {
                    let code = renameExclusive(
                        fromDirectory,
                        fromName,
                        toDirectory,
                        toName,
                        UInt32(RENAME_EXCL)
                    )
                    if code == 0 {
                        return .published
                    }
                    if code == EINTR {
                        continue
                    }
                    if code == EEXIST {
                        return .alreadyExists
                    }
                    if code == ENOTSUP {
                        return linkExclusively(
                            fromDirectory: fromDirectory,
                            fromName: fromName,
                            toDirectory: toDirectory,
                            toName: toName,
                            linkExclusive: linkExclusive
                        )
                    }
                    return .failed(code)
                }
            }
        }
    }

    private static func linkExclusively(
        fromDirectory: Int32,
        fromName: UnsafePointer<CChar>,
        toDirectory: Int32,
        toName: UnsafePointer<CChar>,
        linkExclusive: (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, Int32) -> Int32
    ) -> ExclusivePublishResult {
        while true {
            let code = linkExclusive(fromDirectory, fromName, toDirectory, toName, 0)
            if code == 0 {
                return .published
            }
            if code == EINTR {
                continue
            }
            if code == EEXIST {
                return .alreadyExists
            }
            return .failed(code)
        }
    }

    private func openOrCreateLaunchAgentsDirectory(at directory: URL) throws -> Int32 {
        let path = Self.normalizedDirectoryPath(for: directory)
        guard !path.isEmpty, path != "/" else {
            throw POSIXError(.EINVAL)
        }

        if mkdir(path, 0o700) != 0 {
            let createError = errno
            if createError == ENOENT {
                let parentURL = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
                try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
                if mkdir(path, 0o700) != 0 {
                    let retryError = errno
                    if retryError != EEXIST {
                        throw POSIXError(POSIXErrorCode(rawValue: retryError) ?? .EIO)
                    }
                }
            } else if createError != EEXIST {
                throw POSIXError(POSIXErrorCode(rawValue: createError) ?? .EIO)
            }
        }

        // Do not pass O_NOFOLLOW here: symlinked ~/Library/LaunchAgents support is parked as an owner decision.
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        do {
            try validateAndSecureDirectoryDescriptor(descriptor)
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private func validateAndSecureDirectoryDescriptor(_ descriptor: Int32) throws {
        var directoryStat = stat()
        guard fstat(descriptor, &directoryStat) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (directoryStat.st_mode & S_IFMT) == S_IFDIR else {
            throw POSIXError(.ENOTDIR)
        }
        guard directoryStat.st_uid == getuid() else {
            throw POSIXError(.EPERM)
        }
        if (directoryStat.st_mode & 0o7777) != 0o700 {
            guard fchmod(descriptor, 0o700) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    func register() throws {
        let directory = plistURL.deletingLastPathComponent()
        let entryName = plistURL.lastPathComponent
        let directoryPath = Self.normalizedDirectoryPath(for: directory)

        // Do not pass O_NOFOLLOW here: symlinked ~/Library/LaunchAgents support is parked as an owner decision.
        var directoryDescriptor = open(directoryPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if directoryDescriptor >= 0 {
            switch inspectExistingPlist(in: directoryDescriptor, name: entryName) {
            case .foreign:
                close(directoryDescriptor)
                throw LoginItemError.foreignLaunchAgent
            case let .owned(descriptor, _):
                defer {
                    close(directoryDescriptor)
                    close(descriptor)
                }
                var fileStat = stat()
                guard fstat(descriptor, &fileStat) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if (fileStat.st_mode & 0o7777) != 0o600 {
                    guard fchmod(descriptor, 0o600) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
                return
            case .missing:
                do {
                    try validateAndSecureDirectoryDescriptor(directoryDescriptor)
                } catch {
                    close(directoryDescriptor)
                    throw error
                }
            }
        } else {
            let openError = errno
            if openError == ENOENT {
                directoryDescriptor = try openOrCreateLaunchAgentsDirectory(at: directory)
            } else {
                throw POSIXError(POSIXErrorCode(rawValue: openError) ?? .EIO)
            }
        }
        defer {
            close(directoryDescriptor)
        }

        let definition: [String: Any] = [
            "Label": bundleIdentifier,
            "ProgramArguments": [executableURL.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: definition,
            format: .xml,
            options: 0
        )

        let tempName = ".\(entryName).\(UUID().uuidString).tmp"
        do {
            _ = try KontextConstants.writePrivateFile(
                in: directoryDescriptor,
                tempName: tempName,
                data: data
            )
        } catch let error {
            throw POSIXError(POSIXErrorCode(rawValue: error.errorNumber) ?? .EIO)
        }

        defer {
            unlinkat(directoryDescriptor, tempName, 0)
        }
        try beforePublish?()
        try publishExclusivelyOrThrow(in: directoryDescriptor, from: tempName, to: entryName)
    }

    private func publishExclusivelyOrThrow(
        in directoryDescriptor: Int32,
        from tempName: String,
        to destinationName: String
    ) throws {
        switch Self.publishExclusively(in: directoryDescriptor, from: tempName, to: destinationName) {
        case .published:
            return
        case .alreadyExists:
            throw LoginItemError.foreignLaunchAgent
        case let .failed(code):
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    func unregister() throws {
        let directoryPath = Self.normalizedDirectoryPath(for: plistURL.deletingLastPathComponent())
        let entryName = plistURL.lastPathComponent
        // Do not pass O_NOFOLLOW here: symlinked ~/Library/LaunchAgents support is parked as an owner decision.
        let directoryDescriptor = open(directoryPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directoryDescriptor >= 0 else {
            return
        }
        defer {
            close(directoryDescriptor)
        }

        guard case let .owned(descriptor, inspectedStat) = inspectExistingPlist(
            in: directoryDescriptor,
            name: entryName
        ) else {
            return
        }
        // Keep the inspected fd open until after unlinkat so the kernel cannot reuse (st_dev, st_ino).
        defer {
            close(descriptor)
        }

        try beforeUnlinkVerification?()

        var currentStat = stat()
        let statResult = entryName.withCString { name in
            fstatat(directoryDescriptor, name, &currentStat, AT_SYMLINK_NOFOLLOW)
        }
        guard statResult == 0 else {
            let code = errno
            if code == ENOENT {
                return
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }

        guard currentStat.st_dev == inspectedStat.st_dev,
              currentStat.st_ino == inspectedStat.st_ino,
              (currentStat.st_mode & S_IFMT) == S_IFREG else {
            return
        }

        let unlinkResult = entryName.withCString { name in
            unlinkat(directoryDescriptor, name, 0)
        }
        if unlinkResult != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

enum LoginItemError: Error, Equatable, Sendable {
    case applicationMustBeInstalled
    case foreignLaunchAgent
}
