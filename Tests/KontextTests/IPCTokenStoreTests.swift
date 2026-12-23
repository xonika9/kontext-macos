import Darwin
import Foundation
import XCTest
@testable import KontextCore

final class IPCTokenStoreTests: XCTestCase {
    func testEnsureTokenCreatesValid0600TokenAndReusesIt() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        let store = IPCTokenStore(fileURL: tokenURL)

        XCTAssertNil(store.readToken())

        let token = try store.ensureToken()
        XCTAssertTrue(IPCTokenStore.isValidToken(token))
        XCTAssertEqual(token.utf8.count, 64)
        XCTAssertNotNil(token.range(of: "^[0-9a-f]{64}$", options: .regularExpression))

        XCTAssertEqual(try posixPermissions(at: tokenURL), 0o600)

        XCTAssertEqual(store.readToken(), token)
        XCTAssertEqual(try store.ensureToken(), token)

        let secondStore = IPCTokenStore(fileURL: tokenURL)
        XCTAssertEqual(secondStore.readToken(), token)
        XCTAssertEqual(try secondStore.ensureToken(), token)
    }

    func testEnsureTokenReplacesInvalidTokenFileAtomicallyWith0600Permissions() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        try FileManager.default.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-a-valid-token".utf8).write(to: tokenURL)
        // Without 0600 the permission check rejects the file before its content is validated.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)

        let store = IPCTokenStore(fileURL: tokenURL)
        XCTAssertNil(store.readToken())

        let token = try store.ensureToken()
        XCTAssertTrue(IPCTokenStore.isValidToken(token))
        XCTAssertEqual(store.readToken(), token)

        XCTAssertEqual(try posixPermissions(at: tokenURL), 0o600)

        let entries = try FileManager.default.contentsOfDirectory(atPath: tokenURL.deletingLastPathComponent().path)
        XCTAssertEqual(entries, ["ipc.token"])
    }

    func testReadTokenRejectsWiderPermissionsAndEnsureTokenReplacesWith0600() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        try FileManager.default.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let exposedToken = IPCTokenStore.generateToken()
        try Data(exposedToken.utf8).write(to: tokenURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tokenURL.path)

        let store = IPCTokenStore(fileURL: tokenURL)
        XCTAssertNil(store.readToken(), "Token file with 0644 permissions must be rejected")

        let rotatedToken = try store.ensureToken()
        XCTAssertTrue(IPCTokenStore.isValidToken(rotatedToken))
        XCTAssertNotEqual(rotatedToken, exposedToken, "Insecure token must be rotated to a fresh secret")
        XCTAssertEqual(store.readToken(), rotatedToken)

        XCTAssertEqual(try posixPermissions(at: tokenURL), 0o600)
    }

    func testReadTokenRejectsSymlinkToValidToken() throws {
        let directory = try makeTempDirectory()
        let realTokenURL = directory.appendingPathComponent("real.token")
        let realStore = IPCTokenStore(fileURL: realTokenURL)
        _ = try realStore.ensureToken()

        let symlinkURL = directory.appendingPathComponent("ipc.token")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realTokenURL)

        let symlinkStore = IPCTokenStore(fileURL: symlinkURL)
        XCTAssertNil(symlinkStore.readToken(), "Symlinked ipc.token must be rejected")
    }

    func testReadTokenDoesNotCreateFile() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        let store = IPCTokenStore(fileURL: tokenURL)

        XCTAssertNil(store.readToken())
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenURL.deletingLastPathComponent().path))
    }

    func testGeneratedTokensAreUniqueHexStrings() {
        let first = IPCTokenStore.generateToken()
        let second = IPCTokenStore.generateToken()

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(IPCTokenStore.isValidToken(first))
        XCTAssertTrue(IPCTokenStore.isValidToken(second))
        XCTAssertFalse(IPCTokenStore.isValidToken(String(first.dropLast())))
        XCTAssertFalse(IPCTokenStore.isValidToken(String(repeating: "z", count: 64)))
        XCTAssertFalse(IPCTokenStore.isValidToken(""))
    }

    func testConstantTimeEquals() {
        XCTAssertTrue(IPCTokenStore.constantTimeEquals("", ""))
        XCTAssertTrue(IPCTokenStore.constantTimeEquals("secret-token", "secret-token"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("secret-token", "secret-tokeN"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("secret-token", "secret-token-extra"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("secret-token", "short"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("short", "secret-token"))
    }

    func testEnsureTokenErrorsExcludePrivatePathsAndPreserveErrorCodes() throws {
        let directory = try makeTempDirectory()
        let writeMarker = "secret-token-write-dir"
        let parent = directory.appendingPathComponent(writeMarker, isDirectory: true)
        let maxLengthTokenFileName = "ipc.token" + String(repeating: "x", count: Int(NAME_MAX) - "ipc.token".utf8.count)
        let storeWithOverlongTemporaryName = IPCTokenStore(fileURL: parent.appendingPathComponent(maxLengthTokenFileName))
        XCTAssertThrowsError(try storeWithOverlongTemporaryName.ensureToken()) { error in
            guard case .writeFailed(let code) = error as? IPCTokenStoreError else {
                return XCTFail("Expected IPCTokenStoreError.writeFailed, got \(error)")
            }
            XCTAssertEqual(code, ENAMETOOLONG)
            assertErrorExcludesMarker(error, marker: writeMarker)
            assertErrorExcludesMarker(error, marker: "ipc.token")
        }

        let replaceMarker = "secret-token-replace-dir"
        let replaceParent = directory.appendingPathComponent(replaceMarker, isDirectory: true)
        let directoryAtTokenPath = replaceParent.appendingPathComponent("ipc.token", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryAtTokenPath, withIntermediateDirectories: true)

        let replaceStore = IPCTokenStore(fileURL: directoryAtTokenPath)
        XCTAssertThrowsError(try replaceStore.ensureToken()) { error in
            guard case .atomicReplaceFailed(let code) = error as? IPCTokenStoreError else {
                return XCTFail("Expected IPCTokenStoreError.atomicReplaceFailed, got \(error)")
            }
            XCTAssertEqual(code, EISDIR)
            assertErrorExcludesMarker(error, marker: replaceMarker)
            assertErrorExcludesMarker(error, marker: "ipc.token")
        }
    }

    func testEnsureTokenCreatesLeafSupportDirectoryWith0700AndRejectsSymlink() throws {
        let root = try makeTempDirectory()
        let parent = root.appendingPathComponent("Parent", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)

        let supportDir = parent.appendingPathComponent("Kontext", isDirectory: true)
        let tokenURL = supportDir.appendingPathComponent("ipc.token", isDirectory: false)
        let store = IPCTokenStore(fileURL: tokenURL)

        let previousMask = umask(0o000)
        defer { umask(previousMask) }

        let token = try store.ensureToken()
        XCTAssertTrue(IPCTokenStore.isValidToken(token))

        let parentMode = try posixPermissions(at: parent)
        let supportMode = try posixPermissions(at: supportDir)
        let tokenMode = try posixPermissions(at: tokenURL)
        XCTAssertEqual(parentMode, 0o755)
        XCTAssertEqual(supportMode, 0o700)
        XCTAssertEqual(tokenMode, 0o600)

        let victimDir = root.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victimDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: victimDir.path)
        let symlinkDir = root.appendingPathComponent("symlink-support", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: victimDir)

        let symlinkStore = IPCTokenStore(fileURL: symlinkDir.appendingPathComponent("ipc.token"))
        XCTAssertThrowsError(try symlinkStore.ensureToken()) { error in
            XCTAssertEqual(error as? KontextPrivateDirectoryError, .invalidDirectory)
        }
        let victimMode = try posixPermissions(at: victimDir)
        XCTAssertEqual(victimMode, 0o755)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: victimDir.path).isEmpty)
    }
}
