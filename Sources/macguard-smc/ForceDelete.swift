import Foundation
import Darwin
import SharedCore

/// Hardened privileged file operation entry point for `macguard-smc`.
///
/// Security invariants:
/// - NEVER accepts arbitrary `--progress` or `--output` write paths (eliminates root-write primitive).
/// - Resolves active macOS console user (`uid`, `gid`, `homePath`) strictly on the helper side.
/// - Opens manifest ONCE via `O_NOFOLLOW`, checks `fstat` (`S_ISREG`, owner == console UID, safe mode,
///   `st_nlink == 1`, size cap), verifies SHA-256 on the in-memory buffer, and decodes strictly from that buffer.
/// - Delegates execution to `PrivilegedDeleteEngine` (descriptor-based `openat`/`fstatat`/`unlinkat`/`renameat`,
///   strict allowlists, private root quarantine + crash-consistent journal).
func runForceDelete(
    manifestPath: String,
    manifestSHA256: String,
    runIDString: String?,
    cancelPath: String?
) -> Int32 {
    guard geteuid() == 0 else {
        printJSON(PrivilegedDeleteResponse(results: [], fatalError: "force-delete должен запускаться с правами администратора (root)."))
        return 1
    }

    let sessionUser: SessionUser
    do {
        sessionUser = try SessionUserResolver.resolveActiveConsoleUser()
    } catch let err as SessionUserError {
        printJSON(PrivilegedDeleteResponse(results: [], fatalError: err.localizedDescription))
        return 1
    } catch {
        printJSON(PrivilegedDeleteResponse(results: [], fatalError: error.localizedDescription))
        return 1
    }

    let manifest: PrivilegedManifest
    do {
        manifest = try ManifestLoader.loadAndVerify(
            path: manifestPath,
            expectedSHA256: manifestSHA256,
            expectedOwnerUID: sessionUser.uid
        )
    } catch let err as ManifestValidationError {
        printJSON(PrivilegedDeleteResponse(results: [], fatalError: err.localizedDescription))
        return 1
    } catch {
        printJSON(PrivilegedDeleteResponse(results: [], fatalError: error.localizedDescription))
        return 1
    }

    let runID = runIDString.flatMap(UUID.init(uuidString:))
    let context = PrivilegedDeleteEngine.Context(
        sessionUser: sessionUser,
        quarantineRoot: AppPaths.quarantineDir,
        runDir: AppPaths.runDir,
        ownerUIDForQuarantine: 0,
        restoreOwnership: true,
        runID: runID,
        cancelFilePath: cancelPath
    )

    let response = PrivilegedDeleteEngine.execute(manifest: manifest, context: context)
    // Clean up our own progress file after completion so Run/ doesn't accumulate files.
    if let runID, let runFD = try? DescriptorFileOps.openDirectoryNoFollow(path: AppPaths.runDir) {
        _ = unlinkat(runFD, "progress-\(runID.uuidString).json", 0)
        close(runFD)
    }
    printJSON(response)
    return response.fatalError == nil ? 0 : 1
}
