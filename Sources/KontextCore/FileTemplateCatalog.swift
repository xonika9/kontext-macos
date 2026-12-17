import Foundation

public struct FileTemplate: Equatable, Sendable {
    public let id: String
    public let fileName: String
    public let localizationKey: String?
    public let content: Data
    public let isBuiltIn: Bool

    public init(
        id: String,
        fileName: String,
        localizationKey: String?,
        content: Data,
        isBuiltIn: Bool
    ) {
        self.id = id
        self.fileName = fileName
        self.localizationKey = localizationKey
        self.content = content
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
    public static let builtInTemplates: [FileTemplate] = [
        FileTemplate(
            id: "txt",
            fileName: "Untitled.txt",
            localizationKey: "template.txt",
            content: Data(),
            isBuiltIn: true
        ),
        FileTemplate(
            id: "md",
            fileName: "Untitled.md",
            localizationKey: "template.md",
            content: Data(),
            isBuiltIn: true
        )
    ]

    public static func loadTemplates(
        templatesDirectory: URL,
        fileManager: FileManager = .default
    ) -> [FileTemplate] {
        var templates = builtInTemplates
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]

        guard let entries = try? fileManager.contentsOfDirectory(
            at: templatesDirectory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return templates
        }

        var customTemplates: [FileTemplate] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard !name.hasPrefix(".") else {
                continue
            }
            guard let values = try? entry.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let content = try? Data(contentsOf: entry) else {
                continue
            }
            customTemplates.append(
                FileTemplate(
                    id: name,
                    fileName: name,
                    localizationKey: nil,
                    content: content,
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
        return templates
    }

    public static func template(withID id: String, in templates: [FileTemplate]) -> FileTemplate? {
        templates.first { $0.id == id }
    }

    public static func nextAvailableURL(
        in directory: URL,
        baseName: String,
        fileExtension: String,
        fileManager: FileManager = .default
    ) -> URL {
        var index = 1
        while true {
            let stem = index == 1 ? baseName : "\(baseName) \(index)"
            let candidateName = fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}
