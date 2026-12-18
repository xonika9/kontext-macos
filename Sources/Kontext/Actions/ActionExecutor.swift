import AppKit
import Darwin
import Foundation
import KontextCore

enum ActionExecutorError: Error, Equatable, Sendable {
    case noTargets
    case targetNotFound(String)
    case vsCodeNotInstalled
    case destinationNotFound(String)
    case destinationNotDirectory(String)
    case templateNotFound(String)
    case creationFailed(String)
    case launchFailed(String)
}

enum ActionExecutionFailure: Equatable, Sendable {
    case vsCodeNotInstalled
    case vsCodeLaunchFailed
    case targetUnavailable
    case destinationUnavailable
    case templateNotFound
    case fileCreationFailed
}

enum ActionExecutionOutcome: Equatable, Sendable {
    case ignored
    case succeeded
    case failed(ActionExecutionFailure)
}

protocol ExternalAppLaunching: Sendable {
    func launchVSCode(
        bundleIdentifier: String,
        applicationURL: URL,
        targetURLs: [URL]
    ) async throws
}

struct SystemExternalAppLauncher: ExternalAppLaunching {
    func launchVSCode(
        bundleIdentifier: String,
        applicationURL: URL,
        targetURLs: [URL]
    ) async throws {
        if await runOpenCommand(bundleIdentifier: bundleIdentifier, targetURLs: targetURLs) {
            return
        }
        try await openViaWorkspace(applicationURL: applicationURL, targetURLs: targetURLs)
    }

    private func runOpenCommand(bundleIdentifier: String, targetURLs: [URL]) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-b", bundleIdentifier] + targetURLs.map(\.path)
        var environment = ProcessInfo.processInfo.environment
        // Electron apps (including VS Code) exit immediately as plain Node if
        // launched with ELECTRON_RUN_AS_NODE inherited from a developer host.
        environment.removeValue(forKey: "ELECTRON_RUN_AS_NODE")
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { continuation in
            process.terminationHandler = { terminated in
                continuation.resume(returning: terminated.terminationStatus == 0)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    private func openViaWorkspace(applicationURL: URL, targetURLs: [URL]) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "ELECTRON_RUN_AS_NODE")
        configuration.environment = environment
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open(
                targetURLs,
                withApplicationAt: applicationURL,
                configuration: configuration
            ) { _, error in
                if let error {
                    continuation.resume(throwing: ActionExecutorError.launchFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

protocol FileRevealing: Sendable {
    func reveal(_ urls: [URL])
}

struct SystemFileRevealer: FileRevealing {
    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

protocol TemplateCatalogProviding: Sendable {
    func templates(in directory: URL) -> [FileTemplate]
}

struct SystemTemplateCatalog: TemplateCatalogProviding, @unchecked Sendable {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func templates(in directory: URL) -> [FileTemplate] {
        FileTemplateCatalog.loadTemplates(
            templatesDirectory: directory,
            fileManager: fileManager
        )
    }
}

final class ActionExecutor: @unchecked Sendable {
    private let vsCodeLocator: any VSCodeLocating
    private let launcher: any ExternalAppLaunching
    private let fileRevealer: any FileRevealing
    private let fileManager: FileManager
    private let templateCatalog: any TemplateCatalogProviding
    private let templatesDirectoryURL: URL

    init(
        vsCodeLocator: any VSCodeLocating = VSCodeLocator(),
        launcher: any ExternalAppLaunching = SystemExternalAppLauncher(),
        fileRevealer: any FileRevealing = SystemFileRevealer(),
        fileManager: FileManager = .default,
        templateCatalog: (any TemplateCatalogProviding)? = nil,
        templatesDirectoryURL: URL = KontextConstants.templatesDirectoryURL()
    ) {
        self.vsCodeLocator = vsCodeLocator
        self.launcher = launcher
        self.fileRevealer = fileRevealer
        self.fileManager = fileManager
        self.templateCatalog = templateCatalog ?? SystemTemplateCatalog(fileManager: fileManager)
        self.templatesDirectoryURL = templatesDirectoryURL
    }

    func openInVSCode(targets: [URL]) async throws {
        guard !targets.isEmpty else {
            throw ActionExecutorError.noTargets
        }

        let standardizedTargets = targets.map(\.standardizedFileURL)
        for target in standardizedTargets {
            guard target.isFileURL, fileManager.fileExists(atPath: target.path) else {
                throw ActionExecutorError.targetNotFound(target.path)
            }
        }

        guard let applicationURL = vsCodeLocator.locateVSCode() else {
            throw ActionExecutorError.vsCodeNotInstalled
        }

        try await launcher.launchVSCode(
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier,
            applicationURL: applicationURL,
            targetURLs: standardizedTargets
        )
    }

    @discardableResult
    func createFile(destination: URL, templateID: String) throws -> URL {
        let directory = destination.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
            throw ActionExecutorError.destinationNotFound(directory.path)
        }
        guard isDirectory.boolValue else {
            throw ActionExecutorError.destinationNotDirectory(directory.path)
        }

        let resolvedTemplate = Self.resolveTemplate(
            templateID: templateID,
            in: FileTemplateCatalog.builtInTemplates
        ) ?? Self.resolveTemplate(
            templateID: templateID,
            in: templateCatalog.templates(in: templatesDirectoryURL)
        )
        guard let template = resolvedTemplate else {
            throw ActionExecutorError.templateNotFound(templateID)
        }

        let createdURL = try createUniqueFile(for: template, in: directory)
        fileRevealer.reveal([createdURL])
        return createdURL
    }

    private static let maximumCreationAttempts = 100

    private func createUniqueFile(for template: FileTemplate, in directory: URL) throws -> URL {
        let customSourceURL: URL?
        if template.isBuiltIn {
            customSourceURL = nil
        } else if let sourceURL = template.sourceURL {
            customSourceURL = sourceURL
        } else {
            throw ActionExecutorError.creationFailed(directory.path)
        }

        var lastCandidate = directory
        for index in 1...Self.maximumCreationAttempts {
            let candidate = FileTemplateCatalog.candidateURL(
                in: directory,
                baseName: template.baseName,
                fileExtension: template.fileExtension,
                index: index
            )
            lastCandidate = candidate
            do {
                if let customSourceURL {
                    try fileManager.copyItem(at: customSourceURL, to: candidate)
                } else {
                    try Data().write(to: candidate, options: .withoutOverwriting)
                }
                return candidate
            } catch {
                guard Self.isFileExistsError(error) else {
                    throw ActionExecutorError.creationFailed(candidate.path)
                }
            }
        }
        throw ActionExecutorError.creationFailed(lastCandidate.path)
    }

    private static func isFileExistsError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == CocoaError.Code.fileWriteFileExists.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain,
           nsError.code == Int(EEXIST) {
            return true
        }
        return false
    }

    @discardableResult
    func execute(_ command: KontextCommand) async -> ActionExecutionOutcome {
        switch command.action {
        case .copyPath:
            // Copy Path executes directly inside the Finder extension on explicit user action.
            return .ignored
        case .openInVSCode:
            do {
                try await openInVSCode(targets: command.targets)
                return .succeeded
            } catch let error as ActionExecutorError {
                return .failed(Self.failure(for: error))
            } catch {
                return .failed(.vsCodeLaunchFailed)
            }
        case .createFile:
            guard command.targets.count == 1, let destination = command.targets.first else {
                return .ignored
            }
            let templateID = command.templateID
                ?? FileTemplateCatalog.builtInTemplates.first?.id
                ?? "txt"
            do {
                _ = try createFile(destination: destination, templateID: templateID)
                return .succeeded
            } catch let error as ActionExecutorError {
                return .failed(Self.failure(for: error))
            } catch {
                return .failed(.fileCreationFailed)
            }
        }
    }

    private static func failure(for error: ActionExecutorError) -> ActionExecutionFailure {
        switch error {
        case .vsCodeNotInstalled:
            return .vsCodeNotInstalled
        case .launchFailed:
            return .vsCodeLaunchFailed
        case .noTargets, .targetNotFound:
            return .targetUnavailable
        case .destinationNotFound, .destinationNotDirectory:
            return .destinationUnavailable
        case .templateNotFound:
            return .templateNotFound
        case .creationFailed:
            return .fileCreationFailed
        }
    }

    private static func resolveTemplate(templateID: String, in templates: [FileTemplate]) -> FileTemplate? {
        if let match = FileTemplateCatalog.template(withID: templateID, in: templates) {
            return match
        }
        let normalized = templateID.hasPrefix(".") ? String(templateID.dropFirst()) : templateID
        if normalized != templateID,
           let match = FileTemplateCatalog.template(withID: normalized, in: templates) {
            return match
        }
        return templates.first { $0.fileName == templateID || $0.fileName == normalized }
    }
}
