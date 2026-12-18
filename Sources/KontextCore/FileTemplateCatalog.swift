import Darwin
import Foundation

public struct TemplateLoadResult: Equatable, Sendable {
    public let templates: [FileTemplate]
    public let isComplete: Bool

    public init(templates: [FileTemplate], isComplete: Bool) {
        self.templates = templates
        self.isComplete = isComplete
    }
}

public struct FileTemplate: Equatable, Sendable {
    public let id: String
    public let fileName: String
    public let localizationKey: String?
    public let sourceURL: URL?
    public let isBuiltIn: Bool

    public init(
        id: String,
        fileName: String,
        localizationKey: String?,
        sourceURL: URL?,
        isBuiltIn: Bool
    ) {
        self.id = id
        self.fileName = fileName
        self.localizationKey = localizationKey
        self.sourceURL = sourceURL
        self.isBuiltIn = isBuiltIn
    }

    public var baseName: String {
        let path = fileName as NSString
        let fileExtension = path.pathExtension
        guard !fileExtension.isEmpty else {
            return fileName
        }
        return path.deletingPathExtension
    }

    public var fileExtension: String {
        (fileName as NSString).pathExtension
    }
}

public enum FileTemplateCatalog {
    public static let customIDPrefix = "custom:"

    public static let builtInTemplates: [FileTemplate] = [
        FileTemplate(
            id: "txt",
            fileName: "Untitled.txt",
            localizationKey: "template.txt",
            sourceURL: nil,
            isBuiltIn: true
        ),
        FileTemplate(
            id: "md",
            fileName: "Untitled.md",
            localizationKey: "template.md",
            sourceURL: nil,
            isBuiltIn: true
        )
    ]

    public static func loadTemplates(
        templatesDirectory: URL,
        fileManager: FileManager = .default
    ) -> [FileTemplate] {
        loadTemplatesResult(
            templatesDirectory: templatesDirectory,
            fileManager: fileManager
        ).templates
    }

    public static func loadTemplatesResult(
        templatesDirectory: URL,
        fileManager: FileManager = .default
    ) -> TemplateLoadResult {
        var templates = builtInTemplates
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]

        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: templatesDirectory,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )
        } catch {
            return TemplateLoadResult(
                templates: templates,
                isComplete: isMissingDirectoryError(error)
            )
        }

        var customTemplates: [FileTemplate] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard !name.hasPrefix(".") else {
                continue
            }
            guard let values = try? entry.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                continue
            }
            customTemplates.append(
                FileTemplate(
                    id: "\(customIDPrefix)\(name)",
                    fileName: name,
                    localizationKey: nil,
                    sourceURL: entry,
                    isBuiltIn: false
                )
            )
        }

        customTemplates.sort { lhs, rhs in
            let leftKey = lhs.fileName.lowercased()
            let rightKey = rhs.fileName.lowercased()
            if leftKey != rightKey {
                return leftKey < rightKey
            }
            return lhs.fileName < rhs.fileName
        }

        templates.append(contentsOf: customTemplates)
        return TemplateLoadResult(templates: templates, isComplete: true)
    }

    static func isMissingDirectoryError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isMissingDirectoryError(underlying)
        }
        return false
    }

    public static func template(withID id: String, in templates: [FileTemplate]) -> FileTemplate? {
        templates.first { $0.id == id }
    }

    public static func candidateName(
        baseName: String,
        fileExtension: String,
        index: Int
    ) -> String {
        let stem = index <= 1 ? baseName : "\(baseName) \(index)"
        return fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)"
    }

    public static func candidateURL(
        in directory: URL,
        baseName: String,
        fileExtension: String,
        index: Int
    ) -> URL {
        directory.appendingPathComponent(
            candidateName(baseName: baseName, fileExtension: fileExtension, index: index),
            isDirectory: false
        )
    }

    public static func nextAvailableIndex(
        baseName: String,
        fileExtension: String,
        startingAt startIndex: Int = 1,
        existingNames: Set<String>,
        caseSensitive: Bool = true
    ) -> Int {
        var index = max(1, startIndex)
        while true {
            let name = candidateName(
                baseName: baseName,
                fileExtension: fileExtension,
                index: index
            )
            let lookupKey = caseSensitive ? name : name.lowercased()
            if !existingNames.contains(lookupKey) {
                return index
            }
            index += 1
        }
    }

    public static func nextAvailableURL(
        in directory: URL,
        baseName: String,
        fileExtension: String,
        fileManager: FileManager = .default
    ) -> URL {
        var index = 1
        while true {
            let candidate = candidateURL(
                in: directory,
                baseName: baseName,
                fileExtension: fileExtension,
                index: index
            )
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}
