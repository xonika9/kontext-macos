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
        let fallback: LaunchAgentLoginItemService?
        if let executableURL = bundle.executableURL,
           bundle.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/") {
            let identifier = bundle.bundleIdentifier ?? KontextConstants.appBundleIdentifier
            let plistURL = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
                .appendingPathComponent("\(identifier).plist")
            fallback = LaunchAgentLoginItemService(
                plistURL: plistURL,
                executableURL: executableURL,
                bundleIdentifier: identifier,
                fileManager: fileManager
            )
        } else {
            fallback = nil
        }
        self.init(service: SystemLoginItemService(), fallback: fallback)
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
        case owned(Int32)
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

    init(
        plistURL: URL,
        executableURL: URL,
        bundleIdentifier: String,
        fileManager: FileManager = .default
    ) {
        self.plistURL = plistURL
        self.executableURL = executableURL
        self.bundleIdentifier = bundleIdentifier
        self.fileManager = fileManager
    }

    var status: LoginItemController.Status {
        guard case let .owned(descriptor) = inspectExistingPlist() else {
            return .disabled
        }
        close(descriptor)
        return .enabled
    }

    private func inspectExistingPlist() -> ExistingPlistState {
        let descriptor = open(plistURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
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
        return .owned(descriptor)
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
        tempURL.path.withCString { fromPath in
            destinationURL.path.withCString { toPath in
                while true {
                    if renamex_np(fromPath, toPath, UInt32(RENAME_EXCL)) == 0 {
                        return .published
                    }
                    let code = errno
                    if code == EINTR {
                        continue
                    }
                    if code == EEXIST {
                        return .alreadyExists
                    }
                    if code == ENOTSUP {
                        return linkExclusively(fromPath: fromPath, toPath: toPath)
                    }
                    return .failed(code)
                }
            }
        }
    }

    private static func linkExclusively(
        fromPath: UnsafePointer<CChar>,
        toPath: UnsafePointer<CChar>
    ) -> ExclusivePublishResult {
        while true {
            if link(fromPath, toPath) == 0 {
                return .published
            }
            let code = errno
            if code == EINTR {
                continue
            }
            if code == EEXIST {
                return .alreadyExists
            }
            return .failed(code)
        }
    }

    func register() throws {
        switch inspectExistingPlist() {
        case .foreign:
            throw LoginItemError.foreignLaunchAgent
        case let .owned(descriptor):
            defer {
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
            break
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
        let directory = plistURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let tempName = ".\(plistURL.lastPathComponent).\(UUID().uuidString).tmp"
        let directoryDescriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directoryDescriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer {
            close(directoryDescriptor)
        }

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
        let tempURL = directory.appendingPathComponent(tempName, isDirectory: false)
        try publishExclusivelyOrThrow(from: tempURL)
    }

    private func publishExclusivelyOrThrow(from tempURL: URL) throws {
        switch Self.publishExclusively(from: tempURL, to: plistURL) {
        case .published:
            return
        case .alreadyExists:
            throw LoginItemError.foreignLaunchAgent
        case let .failed(code):
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    func unregister() throws {
        guard case let .owned(descriptor) = inspectExistingPlist() else {
            return
        }
        close(descriptor)
        if unlink(plistURL.path) != 0 && errno != ENOENT {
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
