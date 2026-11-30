import CSMCBridge
import Darwin
import Foundation
import IPCProtocol
import Security

public struct PeerIdentity: Equatable {
    public let uid: uid_t
    public let isRoot: Bool
    public let isConsoleUser: Bool
    public let cdhash: String?

    public init(uid: uid_t, isRoot: Bool, isConsoleUser: Bool, cdhash: String? = nil) {
        self.uid = uid
        self.isRoot = isRoot
        self.isConsoleUser = isConsoleUser
        self.cdhash = cdhash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public struct PeerAuthorizationFailure: Equatable {
    public let errorCode: String
    public let message: String

    public init(errorCode: String, message: String) {
        self.errorCode = errorCode
        self.message = message
    }
}

public protocol PeerAuthorizing {
    func authorize(peer: PeerIdentity, command: String) -> PeerAuthorizationFailure?
}

public typealias PeerAuthorizerProtocol = PeerAuthorizing

public struct AllowedClientsFile: Codable, Equatable {
    public var cdhashes: [String]

    public init(cdhashes: [String]) {
        self.cdhashes = cdhashes
    }
}

public enum PeerCodeSignInspector {
    public static func isMutatingCommand(_ command: String) -> Bool {
        switch command {
        case "set_enabled", "toggle", "set_mode", "set_config", "force_discharge", "force_recharge", "apply_upgrade":
            return true
        default:
            return false
        }
    }

    // Resolves peer SHA-256 CDHash (40 lowercase hex chars from kSecCodeInfoUnique)
    // using kernel-verified LOCAL_PEERTOKEN (audit_token_t) -> SecCodeCopyGuestWithAttributes.
    public static func copyPeerCDHash(socketFD fd: Int32) -> String? {
        var rawToken = [UInt8](repeating: 0, count: 32)
        let rc = rawToken.withUnsafeMutableBytes { buf -> Int32 in
            guard let base = buf.baseAddress else { return -1 }
            return smc_get_peer_audit_token(fd, base, buf.count)
        }
        guard rc == 0 else {
            return nil
        }

        let tokenData = Data(rawToken) as CFData
        let attrs: [CFString: Any] = [kSecGuestAttributeAudit: tokenData]

        var guestCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attrs as CFDictionary, SecCSFlags(), &guestCode) == errSecSuccess,
              let guest = guestCode else {
            return nil
        }

        // Verify code signature integrity in memory/on disk (supports both Developer ID and ad-hoc signatures).
        guard SecCodeCheckValidity(guest, SecCSFlags(), nil) == errSecSuccess else {
            return nil
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(guest, SecCSFlags(), &staticCode) == errSecSuccess,
              let sCode = staticCode else {
            return nil
        }

        var rawInfo: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(sCode, infoFlags, &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any],
              let uniqueData = info[kSecCodeInfoUnique as String] as? Data,
              !uniqueData.isEmpty else {
            return nil
        }

        return uniqueData.map { String(format: "%02x", $0) }.joined()
    }
}

// Production peer authorizer:
// - prepare_upgrade / restore_and_stop: strictly root (uid == 0)
// - hello / ping / status: root OR active /dev/console user (uid >= 500)
// - set_enabled / toggle / set_mode / set_config / force_discharge / force_recharge / apply_upgrade:
//   root OR (active /dev/console user AND verified CDHash in allowed_clients.json)
// - unknown commands: default-deny
public final class CDHashPeerAuthorizer: PeerAuthorizing {
    private struct FileCacheKey: Equatable {
        let mtimeSec: Int
        let mtimeNsec: Int
        let ino: UInt64
        let size: Int64
    }

    private let allowlistPath: String
    private let requireRootOwnedFile: Bool
    private let lock = NSLock()
    private var cachedKey: FileCacheKey?
    private var cachedCDHashes: Set<String>?

    public init(
        allowlistPath: String = AppConstants.allowedClientsPath,
        requireRootOwnedFile: Bool = true
    ) {
        self.allowlistPath = allowlistPath
        self.requireRootOwnedFile = requireRootOwnedFile
    }

    private static func isValidHexCDHash(_ raw: String) -> Bool {
        guard (40...64).contains(raw.count) else { return false }
        for b in raw.utf8 {
            let isDigit = (b >= 0x30 && b <= 0x39)
            let isLowerHex = (b >= 0x61 && b <= 0x66)
            if !isDigit && !isLowerHex {
                return false
            }
        }
        return true
    }

    private func loadAllowedCDHashes() -> Set<String>? {
        var st = stat()
        guard lstat(allowlistPath, &st) == 0 else {
            lock.lock()
            cachedKey = nil
            cachedCDHashes = nil
            lock.unlock()
            return nil
        }

        // Reject symlinks or non-regular files.
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        // Reject non-root or group/world-writable allowlist files in production.
        if requireRootOwnedFile {
            if st.st_uid != 0 || (st.st_mode & (S_IWGRP | S_IWOTH)) != 0 {
                return nil
            }
        }

        let key = FileCacheKey(
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            ino: st.st_ino,
            size: st.st_size
        )

        lock.lock()
        if cachedKey == key, let existing = cachedCDHashes {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard st.st_size > 0 && st.st_size <= 65536 else {
            return nil
        }

        let fd = Darwin.open(allowlistPath, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            return nil
        }
        defer { Darwin.close(fd) }

        var fstatBuf = stat()
        guard fstat(fd, &fstatBuf) == 0,
              fstatBuf.st_ino == st.st_ino,
              (fstatBuf.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        if requireRootOwnedFile {
            if fstatBuf.st_uid != 0 || (fstatBuf.st_mode & (S_IWGRP | S_IWOTH)) != 0 {
                return nil
            }
        }

        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while data.count < 65536 {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            data.append(contentsOf: chunk[0..<n])
        }

        guard let parsed = try? JSONDecoder().decode(AllowedClientsFile.self, from: data) else {
            return nil
        }

        var normalized = Set<String>()
        for entry in parsed.cdhashes {
            let cleaned = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.isValidHexCDHash(cleaned) else {
                return nil
            }
            normalized.insert(cleaned)
        }
        guard !normalized.isEmpty else {
            return nil
        }

        let verifiedKey = FileCacheKey(
            mtimeSec: fstatBuf.st_mtimespec.tv_sec,
            mtimeNsec: fstatBuf.st_mtimespec.tv_nsec,
            ino: fstatBuf.st_ino,
            size: fstatBuf.st_size
        )
        lock.lock()
        cachedKey = verifiedKey
        cachedCDHashes = normalized
        lock.unlock()
        return normalized
    }

    public func authorize(peer: PeerIdentity, command: String) -> PeerAuthorizationFailure? {
        switch command {
        case "prepare_upgrade", "restore_and_stop":
            if peer.isRoot {
                return nil
            }
            return PeerAuthorizationFailure(
                errorCode: IPCErrorCode.unauthorizedRootRequired,
                message: "Command '\(command)' requires root (uid 0) privileges."
            )

        case "hello", "ping", "status":
            if peer.isRoot || peer.isConsoleUser {
                return nil
            }
            return PeerAuthorizationFailure(
                errorCode: IPCErrorCode.unauthorizedNonConsoleUser,
                message: "Access denied for non-console user (uid=\(peer.uid))."
            )

        case "set_enabled", "toggle", "set_mode", "set_config", "force_discharge", "force_recharge", "apply_upgrade":
            if peer.isRoot {
                return nil
            }
            guard peer.isConsoleUser else {
                return PeerAuthorizationFailure(
                    errorCode: IPCErrorCode.unauthorizedNonConsoleUser,
                    message: "Access denied for non-console user (uid=\(peer.uid))."
                )
            }
            guard let peerHash = peer.cdhash, !peerHash.isEmpty else {
                return PeerAuthorizationFailure(
                    errorCode: IPCErrorCode.peerIdentityUnverifiable,
                    message: "Unable to verify peer code signature via LOCAL_PEERTOKEN."
                )
            }
            guard let allowed = loadAllowedCDHashes() else {
                return PeerAuthorizationFailure(
                    errorCode: IPCErrorCode.unauthorizedClientAllowlistMissing,
                    message: "Client CDHash allowlist is missing or invalid at \(allowlistPath)."
                )
            }
            guard allowed.contains(peerHash) else {
                return PeerAuthorizationFailure(
                    errorCode: IPCErrorCode.unauthorizedClientBinary,
                    message: "Client binary CDHash (\(peerHash.prefix(12))...) is not authorized."
                )
            }
            return nil

        default:
            return PeerAuthorizationFailure(
                errorCode: IPCErrorCode.unknownCommand,
                message: "Unsupported IPC command '\(command)'."
            )
        }
    }
}
