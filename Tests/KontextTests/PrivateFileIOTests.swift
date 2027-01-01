import Darwin
import Foundation
import XCTest
@testable import KontextCore

final class PrivateFileIOTests: XCTestCase {
    // MARK: - openOrCreatePrivateDirectory

    func testOpenOrCreatePrivateDirectoryRejectsEmptyPathAndRoot() throws {
        let emptyURL = try XCTUnwrap(URL(string: "file://"))
        XCTAssertEqual(emptyURL.standardizedFileURL.path, "")

        let invalidURLs = [
            emptyURL,
            URL(fileURLWithPath: "/", isDirectory: true),
            URL(fileURLWithPath: "///", isDirectory: true)
        ]

        for url in invalidURLs {
            let hookCalled = LockedTestState(false)
            XCTAssertThrowsError(
                try KontextConstants.openOrCreatePrivateDirectory(
                    at: url,
                    onDirectoryOpened: { hookCalled.withLock { $0 = true } }
                )
            ) { error in
                XCTAssertEqual(error as? KontextPrivateDirectoryError, .invalidDirectory)
            }
            XCTAssertFalse(hookCalled.value, "Hook must not run for invalid directory path \(url.path)")
        }
    }

    func testOpenOrCreatePrivateDirectoryCreatesParentsWithDefaultPermissionsAndLeaf0700() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let referenceDir = root.appendingPathComponent("reference", isDirectory: true)
        try FileManager.default.createDirectory(at: referenceDir, withIntermediateDirectories: false)
        let defaultDirectoryMode = try posixPermissions(at: referenceDir)

        let parentDir = root.appendingPathComponent("parent", isDirectory: true)
        let nestedDir = parentDir.appendingPathComponent("nested", isDirectory: true)
        let leafDir = nestedDir.appendingPathComponent("leaf", isDirectory: true)

        let descriptor = try KontextConstants.openOrCreatePrivateDirectory(at: leafDir)
        defer { close(descriptor) }

        var fdStat = stat()
        XCTAssertEqual(fstat(descriptor, &fdStat), 0)
        XCTAssertEqual(fdStat.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(fdStat.st_uid, getuid())
        XCTAssertEqual(fdStat.st_mode & 0o7777, 0o700)

        let leafStat = try lstatItem(at: leafDir)
        XCTAssertEqual(leafStat.st_dev, fdStat.st_dev)
        XCTAssertEqual(leafStat.st_ino, fdStat.st_ino)
        XCTAssertEqual(leafStat.st_mode & 0o7777, 0o700)

        XCTAssertEqual(try posixPermissions(at: parentDir), defaultDirectoryMode)
        XCTAssertEqual(try posixPermissions(at: nestedDir), defaultDirectoryMode)
    }

    func testOpenOrCreatePrivateDirectoryTightensExisting0755LeafTo0700() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let leafDir = root.appendingPathComponent("leaf", isDirectory: true)
        XCTAssertEqual(mkdir(leafDir.path, 0o755), 0)
        XCTAssertEqual(chmod(leafDir.path, 0o755), 0)
        XCTAssertEqual(try posixPermissions(at: leafDir), 0o755)
        let originalStat = try lstatItem(at: leafDir)

        let descriptor = try KontextConstants.openOrCreatePrivateDirectory(at: leafDir)
        defer { close(descriptor) }

        var fdStat = stat()
        XCTAssertEqual(fstat(descriptor, &fdStat), 0)
        XCTAssertEqual(fdStat.st_dev, originalStat.st_dev)
        XCTAssertEqual(fdStat.st_ino, originalStat.st_ino)
        XCTAssertEqual(fdStat.st_mode & 0o7777, 0o700)
        XCTAssertEqual(try posixPermissions(at: leafDir), 0o700)
    }

    func testOpenOrCreatePrivateDirectoryRejectsSymlinkWithoutMutatingTarget() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let targetDir = root.appendingPathComponent("target", isDirectory: true)
        XCTAssertEqual(mkdir(targetDir.path, 0o755), 0)
        XCTAssertEqual(chmod(targetDir.path, 0o755), 0)

        let symlinkURL = root.appendingPathComponent("leaf-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetDir)

        let hookCalled = LockedTestState(false)
        XCTAssertThrowsError(
            try KontextConstants.openOrCreatePrivateDirectory(
                at: symlinkURL,
                onDirectoryOpened: { hookCalled.withLock { $0 = true } }
            )
        ) { error in
            XCTAssertEqual(error as? KontextPrivateDirectoryError, .invalidDirectory)
        }

        XCTAssertFalse(hookCalled.value)
        XCTAssertEqual(try lstatItem(at: symlinkURL).st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try posixPermissions(at: targetDir), 0o755)
    }

    func testOpenOrCreatePrivateDirectoryRejectsRegularFileWithoutDeletingOrMutating() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let fileURL = root.appendingPathComponent("regular-file")
        let originalData = Data("do-not-touch".utf8)
        try originalData.write(to: fileURL)
        XCTAssertEqual(chmod(fileURL.path, 0o644), 0)
        let originalStat = try lstatItem(at: fileURL)

        let hookCalled = LockedTestState(false)
        XCTAssertThrowsError(
            try KontextConstants.openOrCreatePrivateDirectory(
                at: fileURL,
                onDirectoryOpened: { hookCalled.withLock { $0 = true } }
            )
        ) { error in
            XCTAssertEqual(error as? KontextPrivateDirectoryError, .invalidDirectory)
        }

        XCTAssertFalse(hookCalled.value)
        let afterStat = try lstatItem(at: fileURL)
        XCTAssertEqual(afterStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(afterStat.st_ino, originalStat.st_ino)
        XCTAssertEqual(afterStat.st_mode & 0o7777, 0o644)
        XCTAssertEqual(try Data(contentsOf: fileURL), originalData)
    }

    func testOpenOrCreatePrivateDirectoryInvokesHookBeforeFchmodOnPinnedDescriptor() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let leafDir = root.appendingPathComponent("leaf", isDirectory: true)
        let swappedOriginal = root.appendingPathComponent("swapped-original", isDirectory: true)
        let replacementDir = root.appendingPathComponent("replacement", isDirectory: true)

        XCTAssertEqual(mkdir(leafDir.path, 0o755), 0)
        XCTAssertEqual(chmod(leafDir.path, 0o755), 0)
        XCTAssertEqual(mkdir(replacementDir.path, 0o755), 0)
        XCTAssertEqual(chmod(replacementDir.path, 0o755), 0)

        let originalStat = try lstatItem(at: leafDir)
        let replacementStat = try lstatItem(at: replacementDir)

        let leafPath = leafDir.path
        let swappedOriginalPath = swappedOriginal.path
        let replacementPath = replacementDir.path
        let hookState = LockedTestState<(calls: Int, modeDuringHook: mode_t?, swapSucceeded: Bool)>(
            (calls: 0, modeDuringHook: nil, swapSucceeded: false)
        )

        let descriptor = try KontextConstants.openOrCreatePrivateDirectory(
            at: leafDir,
            onDirectoryOpened: {
                var currentStat = stat()
                let mode: mode_t? = lstat(leafPath, &currentStat) == 0 ? (currentStat.st_mode & 0o7777) : nil
                let movedOut = rename(leafPath, swappedOriginalPath) == 0
                let movedIn = movedOut && rename(replacementPath, leafPath) == 0
                hookState.withLock {
                    $0.calls += 1
                    $0.modeDuringHook = mode
                    $0.swapSucceeded = movedIn
                }
            }
        )
        defer { close(descriptor) }

        let observed = hookState.value
        XCTAssertEqual(observed.calls, 1)
        XCTAssertEqual(observed.modeDuringHook, 0o755, "Hook must run before fchmod tightens the directory")
        XCTAssertTrue(observed.swapSucceeded)

        var fdStat = stat()
        XCTAssertEqual(fstat(descriptor, &fdStat), 0)
        XCTAssertEqual(fdStat.st_ino, originalStat.st_ino)
        XCTAssertEqual(fdStat.st_mode & 0o7777, 0o700)

        let originalAfterStat = try lstatItem(at: swappedOriginal)
        XCTAssertEqual(originalAfterStat.st_ino, originalStat.st_ino)
        XCTAssertEqual(originalAfterStat.st_mode & 0o7777, 0o700)

        let replacementAfterStat = try lstatItem(at: leafDir)
        XCTAssertEqual(replacementAfterStat.st_ino, replacementStat.st_ino)
        XCTAssertEqual(replacementAfterStat.st_mode & 0o7777, 0o755)
    }

    func testOpenOrCreatePrivateDirectoryThrowsCreationFailedWhenParentIsRegularFile() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let blockerURL = root.appendingPathComponent("blocker")
        let blockerData = Data("not-a-directory".utf8)
        try blockerData.write(to: blockerURL)
        let blockerStat = try lstatItem(at: blockerURL)

        let leafURL = blockerURL
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("leaf", isDirectory: true)
        let hookCalled = LockedTestState(false)

        XCTAssertThrowsError(
            try KontextConstants.openOrCreatePrivateDirectory(
                at: leafURL,
                onDirectoryOpened: { hookCalled.withLock { $0 = true } }
            )
        ) { error in
            XCTAssertEqual(error as? KontextPrivateDirectoryError, .creationFailed(ENOTDIR))
        }

        XCTAssertFalse(hookCalled.value)
        let afterStat = try lstatItem(at: blockerURL)
        XCTAssertEqual(afterStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(afterStat.st_ino, blockerStat.st_ino)
        XCTAssertEqual(try Data(contentsOf: blockerURL), blockerData)
    }

    // MARK: - writeAll

    func testWriteAllEmptyDataFastPathSucceeds() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let fileURL = root.appendingPathComponent("empty")
        let fd = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        XCTAssertTrue(KontextConstants.writeAll(Data(), to: fd))
        XCTAssertEqual(try lstatItem(at: fileURL).st_size, 0)

        // Empty payload returns immediately without attempting write(2).
        XCTAssertTrue(KontextConstants.writeAll(Data(), to: -1))
    }

    func testWriteAllMultiChunkPayloadWritesAllBytesIntact() {
        var pipeFDs: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&pipeFDs), 0)
        let readFD = pipeFDs[0]
        let writeFD = pipeFDs[1]
        var writeClosed = false
        defer {
            if !writeClosed {
                close(writeFD)
            }
            close(readFD)
        }

        let payload = makePatternData(count: 256 * 1024 + 137)
        let collected = LockedTestState<(data: Data, error: Int32?)>((Data(), nil))
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var result = Data()
            while true {
                let bytesRead = read(readFD, &buffer, buffer.count)
                if bytesRead > 0 {
                    result.append(contentsOf: buffer[0..<bytesRead])
                } else if bytesRead == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    let readError = errno
                    collected.withLock { $0.error = readError }
                    return
                }
            }
            collected.withLock { $0.data = result }
        }

        XCTAssertTrue(KontextConstants.writeAll(payload, to: writeFD))
        close(writeFD)
        writeClosed = true

        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertNil(collected.value.error)
        XCTAssertEqual(collected.value.data, payload)
    }

    func testWriteAllInvalidAndReadOnlyDescriptorsReturnFalse() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let fileURL = root.appendingPathComponent("readonly")
        try Data("seed".utf8).write(to: fileURL)

        errno = 0
        let wroteInvalid = KontextConstants.writeAll(Data("payload".utf8), to: -1)
        let invalidError = errno
        XCTAssertFalse(wroteInvalid)
        XCTAssertEqual(invalidError, EBADF)

        let readOnlyFD = open(fileURL.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(readOnlyFD, 0)
        defer { close(readOnlyFD) }
        errno = 0
        let wroteReadOnly = KontextConstants.writeAll(Data("payload".utf8), to: readOnlyFD)
        let readOnlyError = errno
        XCTAssertFalse(wroteReadOnly)
        XCTAssertEqual(readOnlyError, EBADF)
    }

    // MARK: - readAll

    func testReadAllExactMaxBytesBoundarySucceeds() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")

        let emptyURL = root.appendingPathComponent("empty")
        try Data().write(to: emptyURL)
        let emptyFD = open(emptyURL.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(emptyFD, 0)
        defer { close(emptyFD) }
        XCTAssertEqual(KontextConstants.readAll(from: emptyFD, maxBytes: 0), Data())

        let exactPayload = makePatternData(count: 4096)
        let exactURL = root.appendingPathComponent("exact")
        try exactPayload.write(to: exactURL)
        let exactFD = open(exactURL.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(exactFD, 0)
        defer { close(exactFD) }
        XCTAssertEqual(KontextConstants.readAll(from: exactFD, maxBytes: exactPayload.count), exactPayload)
    }

    func testReadAllExceedingMaxBytesReturnsNil() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")

        let smallPayload = makePatternData(count: 17)
        let smallURL = root.appendingPathComponent("small")
        try smallPayload.write(to: smallURL)
        let smallFD = open(smallURL.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(smallFD, 0)
        defer { close(smallFD) }
        XCTAssertNil(KontextConstants.readAll(from: smallFD, maxBytes: smallPayload.count - 1))

        let chunkBoundaryPayload = makePatternData(count: 4097)
        let chunkURL = root.appendingPathComponent("chunk-over")
        try chunkBoundaryPayload.write(to: chunkURL)
        let chunkFD = open(chunkURL.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(chunkFD, 0)
        defer { close(chunkFD) }
        XCTAssertNil(KontextConstants.readAll(from: chunkFD, maxBytes: 4096))
    }

    func testReadAllMultiChunkPayloadSucceeds() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let payload = makePatternData(count: 4096 * 3 + 257)
        let fileURL = root.appendingPathComponent("multi-chunk")
        try payload.write(to: fileURL)

        let fd = open(fileURL.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        XCTAssertEqual(KontextConstants.readAll(from: fd, maxBytes: payload.count), payload)
    }

    func testReadAllDescriptorErrorsReturnNil() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")

        XCTAssertNil(KontextConstants.readAll(from: -1, maxBytes: 16))

        let writeOnlyURL = root.appendingPathComponent("write-only")
        try Data("seed".utf8).write(to: writeOnlyURL)
        let writeOnlyFD = open(writeOnlyURL.path, O_WRONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(writeOnlyFD, 0)
        defer { close(writeOnlyFD) }
        XCTAssertNil(KontextConstants.readAll(from: writeOnlyFD, maxBytes: 16))

        let dirFD = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(dirFD, 0)
        defer { close(dirFD) }
        XCTAssertNil(KontextConstants.readAll(from: dirFD, maxBytes: 16))
    }

    // MARK: - writePrivateFile

    func testWritePrivateFileWithoutFinalNameLeaves0600TempFileAndMatchingStat() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let targetDir = root.appendingPathComponent("store", isDirectory: true)
        let dirFD = try KontextConstants.openOrCreatePrivateDirectory(at: targetDir)
        defer { close(dirFD) }

        let payload = makePatternData(count: 512)
        let returnedStat = try KontextConstants.writePrivateFile(
            in: dirFD,
            tempName: "item.tmp",
            finalName: nil,
            data: payload
        )

        let tempURL = targetDir.appendingPathComponent("item.tmp")
        let diskStat = try lstatItem(at: tempURL)
        XCTAssertEqual(returnedStat.st_dev, diskStat.st_dev)
        XCTAssertEqual(returnedStat.st_ino, diskStat.st_ino)
        XCTAssertEqual(returnedStat.st_size, Int64(payload.count))
        XCTAssertEqual(returnedStat.st_mode & 0o7777, 0o600)
        XCTAssertEqual(diskStat.st_mode & 0o7777, 0o600)
        XCTAssertEqual(try Data(contentsOf: tempURL), payload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: targetDir.path), ["item.tmp"])
    }

    func testWritePrivateFileWithFinalNamePublishesAtomicallyAndLeavesNoTempFile() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let targetDir = root.appendingPathComponent("store", isDirectory: true)
        let dirFD = try KontextConstants.openOrCreatePrivateDirectory(at: targetDir)
        defer { close(dirFD) }

        let payload = makePatternData(count: 1024)
        let returnedStat = try KontextConstants.writePrivateFile(
            in: dirFD,
            tempName: "target.tmp",
            finalName: "target",
            data: payload
        )

        let targetURL = targetDir.appendingPathComponent("target")
        let diskStat = try lstatItem(at: targetURL)
        XCTAssertEqual(returnedStat.st_dev, diskStat.st_dev)
        XCTAssertEqual(returnedStat.st_ino, diskStat.st_ino)
        XCTAssertEqual(returnedStat.st_size, Int64(payload.count))
        XCTAssertEqual(returnedStat.st_mode & 0o7777, 0o600)
        XCTAssertEqual(diskStat.st_mode & 0o7777, 0o600)
        XCTAssertEqual(try Data(contentsOf: targetURL), payload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: targetDir.path), ["target"])
    }

    func testWritePrivateFileReplaceFailureUnlinksTempAndPreservesExistingTarget() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let targetDir = root.appendingPathComponent("store", isDirectory: true)
        let dirFD = try KontextConstants.openOrCreatePrivateDirectory(at: targetDir)
        defer { close(dirFD) }

        let targetURL = targetDir.appendingPathComponent("target")
        let originalData = Data("existing-secret".utf8)
        try originalData.write(to: targetURL)
        XCTAssertEqual(chmod(targetURL.path, 0o600), 0)
        let originalStat = try lstatItem(at: targetURL)

        var capturedSource: String?
        var capturedDestination: String?
        XCTAssertThrowsError(
            try KontextConstants.writePrivateFile(
                in: dirFD,
                tempName: "target.tmp",
                finalName: "target",
                data: Data("new-secret".utf8),
                replace: { _, source, destination in
                    capturedSource = source
                    capturedDestination = destination
                    return EPERM
                }
            )
        ) { error in
            XCTAssertEqual(error as? KontextPrivateFileError, .replaceFailed(EPERM))
        }

        XCTAssertEqual(capturedSource, "target.tmp")
        XCTAssertEqual(capturedDestination, "target")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: targetDir.path), ["target"])

        let afterStat = try lstatItem(at: targetURL)
        XCTAssertEqual(afterStat.st_ino, originalStat.st_ino)
        XCTAssertEqual(afterStat.st_mode & 0o7777, 0o600)
        XCTAssertEqual(try Data(contentsOf: targetURL), originalData)
    }

    func testWritePrivateFileThrowsWriteFailedOnTempCollisionAndInvalidDirectoryFD() throws {
        let root = try makeTempDirectory(prefix: "private-file-io")
        let targetDir = root.appendingPathComponent("store", isDirectory: true)
        let dirFD = try KontextConstants.openOrCreatePrivateDirectory(at: targetDir)
        defer { close(dirFD) }

        let existingTempURL = targetDir.appendingPathComponent("existing.tmp")
        let existingTempData = Data("pre-existing".utf8)
        try existingTempData.write(to: existingTempURL)
        XCTAssertEqual(chmod(existingTempURL.path, 0o644), 0)
        let existingTempStat = try lstatItem(at: existingTempURL)

        XCTAssertThrowsError(
            try KontextConstants.writePrivateFile(
                in: dirFD,
                tempName: "existing.tmp",
                finalName: "target",
                data: Data("replacement".utf8)
            )
        ) { error in
            XCTAssertEqual(error as? KontextPrivateFileError, .writeFailed(EEXIST))
        }

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: targetDir.path), ["existing.tmp"])
        let afterStat = try lstatItem(at: existingTempURL)
        XCTAssertEqual(afterStat.st_ino, existingTempStat.st_ino)
        XCTAssertEqual(afterStat.st_mode & 0o7777, 0o644)
        XCTAssertEqual(try Data(contentsOf: existingTempURL), existingTempData)

        XCTAssertThrowsError(
            try KontextConstants.writePrivateFile(
                in: -1,
                tempName: "item.tmp",
                finalName: "target",
                data: Data("payload".utf8)
            )
        ) { error in
            XCTAssertEqual(error as? KontextPrivateFileError, .writeFailed(EBADF))
        }
    }

    // MARK: - Helpers

    private func makePatternData(count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) })
    }
}
