import Darwin
import Foundation

/// Resolves and structurally validates the enclosing host `.app` bundle for a
/// bundled `.appex` extension before IPC dispatch.
///
/// Structural and `Info.plist` validation prevents accidental dispatch to a
/// foreign or symlink-substituted bundle layout, though it is not a substitute
/// for code-signature verification.
public enum EnclosingHost {
    private static let maxInfoPlistByteCount = 1_048_576

    public static func hostAppURL(
        forExtensionBundleAt bundleURL: URL,
        expectedBundleIdentifier: String = KontextConstants.appBundleIdentifier
    ) -> URL? {
        guard bundleURL.isFileURL else {
            return nil
        }

        let rawComponents = bundleURL.pathComponents
        guard bundleURL.path.hasPrefix("/"),
              !rawComponents.contains(".."),
              !rawComponents.contains(".") else {
            return nil
        }

        let extensionURL = URL(
            fileURLWithPath: normalizedPathWithoutTrailingSlashes(bundleURL.path),
            isDirectory: true
        )
        let plugInsURL = extensionURL.deletingLastPathComponent()
        let contentsURL = plugInsURL.deletingLastPathComponent()
        let hostAppURL = contentsURL.deletingLastPathComponent()

        guard extensionURL.pathExtension == "appex",
              extensionURL.lastPathComponent.count > ".appex".count,
              plugInsURL.lastPathComponent == "PlugIns",
              contentsURL.lastPathComponent == "Contents",
              hostAppURL.pathExtension == "app",
              hostAppURL.lastPathComponent.count > ".app".count else {
            return nil
        }

        let hostAppPath = normalizedPathWithoutTrailingSlashes(hostAppURL.path)
        let contentsPath = normalizedPathWithoutTrailingSlashes(contentsURL.path)
        let plugInsPath = normalizedPathWithoutTrailingSlashes(plugInsURL.path)
        let extensionPath = normalizedPathWithoutTrailingSlashes(extensionURL.path)

        guard isRealDirectory(atPath: hostAppPath),
              isRealDirectory(atPath: contentsPath),
              isRealDirectory(atPath: plugInsPath),
              isRealDirectory(atPath: extensionPath) else {
            return nil
        }

        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        guard let infoPlistData = readRegularFileNoFollow(atPath: infoPlistURL.path),
              let plist = try? PropertyListSerialization.propertyList(
                from: infoPlistData,
                options: [],
                format: nil
              ) as? [String: Any],
              let bundleIdentifier = plist["CFBundleIdentifier"] as? String,
              bundleIdentifier == expectedBundleIdentifier else {
            return nil
        }

        return URL(fileURLWithPath: hostAppPath, isDirectory: true)
    }

    private static func normalizedPathWithoutTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func isRealDirectory(atPath path: String) -> Bool {
        var fileStat = stat()
        guard lstat(path, &fileStat) == 0 else {
            return false
        }
        return (fileStat.st_mode & S_IFMT) == S_IFDIR
    }

    private static func readRegularFileNoFollow(atPath path: String) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            return nil
        }
        defer {
            close(descriptor)
        }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_size > 0,
              fileStat.st_size <= Int64(maxInfoPlistByteCount) else {
            return nil
        }

        var data = Data()
        data.reserveCapacity(Int(fileStat.st_size))
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = read(descriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                if data.count + bytesRead > maxInfoPlistByteCount {
                    return nil
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return data
    }
}
