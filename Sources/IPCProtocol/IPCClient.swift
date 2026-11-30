import Darwin
import Foundation

public enum IPCError: Error, LocalizedError {
    case daemonUnavailable
    case socketError(String)
    case protocolError(String)
    case serverError(String)

    public var errorCode: String {
        switch self {
        case .daemonUnavailable:
            return IPCErrorCode.daemonUnavailable
        case .socketError(let msg):
            if msg.contains("uid=") {
                return IPCErrorCode.untrustedDaemonPeer
            }
            return IPCErrorCode.socketError
        case .protocolError:
            return IPCErrorCode.protocolError
        case .serverError:
            return IPCErrorCode.invalidRequest
        }
    }

    public var errorDescription: String? {
        switch self {
        case .daemonUnavailable:
            return "Background daemon service is not running."
        case .socketError(let msg):
            return "IPC socket error: \(msg)"
        case .protocolError(let msg):
            return "IPC protocol error: \(msg)"
        case .serverError(let msg):
            return msg
        }
    }

    public func localizedMessage(lang: IPCLanguage) -> String {
        switch self {
        case .daemonUnavailable:
            return localizedErrorMessage(code: IPCErrorCode.daemonUnavailable, fallback: errorDescription, lang: lang)
        case .socketError(let msg):
            if msg.contains("uid=") {
                return localizedErrorMessage(code: IPCErrorCode.untrustedDaemonPeer, fallback: errorDescription, lang: lang)
            }
            return lang == .zh ? "IPC 通信错误: \(msg)" : "IPC socket error: \(msg)"
        case .protocolError(let msg):
            return lang == .zh ? "IPC 协议错误: \(msg)" : "IPC protocol error: \(msg)"
        case .serverError(let msg):
            return localizedErrorMessage(code: nil, fallback: msg, lang: lang)
        }
    }
}

public func ipcMakeUnixAddr(_ path: String) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = path.utf8CString
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count <= maxLen else {
        throw IPCError.socketError("Socket path exceeds maximum UNIX domain length")
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
            for i in 0..<pathBytes.count {
                dst[i] = pathBytes[i]
            }
        }
    }
    return addr
}

// Buffered newline-terminated frame reader with total monotonic deadline.
// Preserves any post-'\n' bytes in `remainder` so pipelined or persistent-connection frames never drop bytes.
// Rejects EOF without '\n' and rejects payloads >= maxBytes without '\n'.
public func ipcReadLineBuffered(
    _ fd: Int32,
    remainder: inout Data,
    maxBytes: Int = 65536,
    timeoutSec: Double = 5.0
) -> Data? {
    guard maxBytes > 0 else { return nil }

    if let nl = remainder.firstIndex(of: 0x0A) {
        let line = Data(remainder[..<nl])
        let after = remainder.index(after: nl)
        remainder = after < remainder.endIndex ? Data(remainder[after...]) : Data()
        return line.count < maxBytes ? line : nil
    }
    if remainder.count >= maxBytes {
        remainder.removeAll(keepingCapacity: false)
        return nil
    }

    let deadline = ProcessInfo.processInfo.systemUptime + max(0.05, timeoutSec)
    var chunk = [UInt8](repeating: 0, count: 1024)

    while remainder.count < maxBytes {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        if remaining <= 0 {
            return nil
        }
        let waitMs = Int32(min(max(1.0, remaining * 1000.0), Double(Int32.max)))
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let pr = Darwin.poll(&pfd, 1, waitMs)
        if pr < 0 {
            if errno == EINTR { continue }
            return nil
        }
        if pr == 0 {
            return nil
        }

        let toRead = min(chunk.count, maxBytes - remainder.count)
        let n = Darwin.read(fd, &chunk, toRead)
        if n < 0 {
            if errno == EINTR { continue }
            return nil
        }
        if n == 0 {
            // EOF without '\n' is strictly rejected.
            return nil
        }
        remainder.append(contentsOf: chunk[0..<n])
        if let nl = remainder.firstIndex(of: 0x0A) {
            let line = Data(remainder[..<nl])
            let after = remainder.index(after: nl)
            remainder = after < remainder.endIndex ? Data(remainder[after...]) : Data()
            return line
        }
    }
    // Reached maxBytes without encountering '\n': reject oversized unframed payload.
    remainder.removeAll(keepingCapacity: false)
    return nil
}

// Strict single-frame newline reader wrapper.
public func ipcReadLineFD(_ fd: Int32, maxBytes: Int = 65536, timeoutSec: Double = 5.0) -> Data? {
    var remainder = Data()
    return ipcReadLineBuffered(fd, remainder: &remainder, maxBytes: maxBytes, timeoutSec: timeoutSec)
}

public func ipcWriteAllFD(_ fd: Int32, data: Data) -> Bool {
    return data.withUnsafeBytes { rawBuf -> Bool in
        guard let base = rawBuf.baseAddress else { return true }
        var sent = 0
        while sent < data.count {
            let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            sent += n
        }
        return true
    }
}

public final class IPCClient {
    public static let defaultTimeoutSeconds = 5
    public static let upgradeTimeoutSeconds = 180

    private let socketPath: String
    private let keepAliveRequested: Bool
    private let expectedServerUID: uid_t?

    private let lock = NSLock()
    private var persistentFD: Int32 = -1
    private var readRemainder = Data()
    private var serverSupportsKeepAlive = false

    public init(
        socketPath: String = AppConstants.socketPath,
        keepAlive: Bool = false,
        expectedServerUID: uid_t? = 0
    ) {
        self.socketPath = socketPath
        self.keepAliveRequested = keepAlive
        self.expectedServerUID = expectedServerUID
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        let fd = persistentFD
        persistentFD = -1
        readRemainder.removeAll(keepingCapacity: false)
        serverSupportsKeepAlive = false
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private static func isReadOnlyCommand(_ command: String) -> Bool {
        switch command {
        case "hello", "ping", "status":
            return true
        default:
            return false
        }
    }

    private func openVerifiedSocket(timeoutSec: Int) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.socketError("socket() failed: errno=\(errno)")
        }

        var tv = timeval(tv_sec: timeoutSec, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr: sockaddr_un
        do {
            addr = try ipcMakeUnixAddr(socketPath)
        } catch {
            Darwin.close(fd)
            throw error
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectResult != 0 {
            let e = errno
            Darwin.close(fd)
            if e == ENOENT || e == ECONNREFUSED {
                throw IPCError.daemonUnavailable
            }
            throw IPCError.socketError("connect() failed: errno=\(e)")
        }

        // Verify peer EUID == 0 immediately after connect() to reject spoofed non-root sockets.
        if let requiredUID = expectedServerUID {
            var serverUID: uid_t = UInt32.max
            var serverGID: gid_t = UInt32.max
            guard getpeereid(fd, &serverUID, &serverGID) == 0 && serverUID == requiredUID else {
                Darwin.close(fd)
                throw IPCError.socketError("Untrusted server peer uid=\(serverUID) (expected uid=\(requiredUID))")
            }
        }

        return fd
    }

    // Version-tolerant handshake: cleanly negotiates with both v2 and legacy v1 daemons.
    public func hello(timeoutSec: Int = 2) throws -> DaemonHandshake {
        var helloError: String? = nil
        do {
            let resp = try send(IPCRequest(command: "hello"), timeoutSec: timeoutSec)
            if resp.ok, let hs = resp.handshake {
                return hs
            }
            helloError = resp.error
        } catch IPCError.daemonUnavailable {
            throw IPCError.daemonUnavailable
        } catch IPCError.socketError(let msg) where msg.contains("uid=") {
            throw IPCError.socketError(msg)
        } catch IPCError.protocolError(let msg) {
            helloError = msg
        } catch IPCError.socketError(let msg) {
            helloError = msg
        }

        // Fallback for legacy v1 daemon that only supports "ping" or disconnects on unknown "hello".
        let ping = try send(IPCRequest(command: "ping"), timeoutSec: timeoutSec)
        if ping.ok {
            return DaemonHandshake(apiVersion: 1, daemonBuildId: "legacy-v1", daemonSourceHash: "", instanceId: "")
        }
        throw IPCError.serverError(helloError ?? ping.error ?? "Daemon handshake failed")
    }

    public func send(_ request: IPCRequest, timeoutSec: Int? = nil) throws -> IPCResponse {
        let resolvedTimeout = timeoutSec ?? (
            request.command == "apply_upgrade" ? Self.upgradeTimeoutSeconds : Self.defaultTimeoutSeconds
        )
        if !keepAliveRequested || request.command == "apply_upgrade" {
            return try sendOneShot(request, timeoutSec: resolvedTimeout)
        }
        return try sendPersistent(request, timeoutSec: resolvedTimeout)
    }

    private func sendOneShot(_ request: IPCRequest, timeoutSec: Int) throws -> IPCResponse {
        let fd = try openVerifiedSocket(timeoutSec: timeoutSec)
        defer { Darwin.close(fd) }

        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        guard ipcWriteAllFD(fd, data: payload) else {
            throw IPCError.socketError("Failed to write IPC request")
        }

        var remainder = Data()
        guard let respData = ipcReadLineBuffered(fd, remainder: &remainder, maxBytes: 65536, timeoutSec: Double(timeoutSec)) else {
            throw IPCError.protocolError("No response received from daemon")
        }

        return try JSONDecoder().decode(IPCResponse.self, from: respData)
    }

    private func sendPersistent(_ request: IPCRequest, timeoutSec: Int) throws -> IPCResponse {
        lock.lock()
        defer { lock.unlock() }

        let canRetryReadOnly = Self.isReadOnlyCommand(request.command)
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)

        // Reuse existing socket ONLY when keep-alive was explicitly confirmed by daemon `hello`.
        if persistentFD >= 0 && serverSupportsKeepAlive {
            let existingFD = persistentFD
            if ipcWriteAllFD(existingFD, data: payload),
               let respData = ipcReadLineBuffered(existingFD, remainder: &readRemainder, maxBytes: 65536, timeoutSec: Double(timeoutSec)),
               let decoded = try? JSONDecoder().decode(IPCResponse.self, from: respData) {
                return decoded
            }
            // Connection dropped or timed out: tear down cached socket.
            Darwin.close(existingFD)
            persistentFD = -1
            readRemainder.removeAll(keepingCapacity: false)
            serverSupportsKeepAlive = false

            // Never auto-retry mutating commands after attempting write on a dropped socket!
            if !canRetryReadOnly {
                throw IPCError.socketError("Persistent IPC connection closed during command; refresh status before retrying")
            }
        } else if persistentFD >= 0 {
            Darwin.close(persistentFD)
            persistentFD = -1
            readRemainder.removeAll(keepingCapacity: false)
            serverSupportsKeepAlive = false
        }

        let fd = try openVerifiedSocket(timeoutSec: timeoutSec)
        var localRemainder = Data()

        // Negotiate keep-alive via `hello` on a fresh persistent socket.
        if request.command == "hello" {
            guard ipcWriteAllFD(fd, data: payload),
                  let respData = ipcReadLineBuffered(fd, remainder: &localRemainder, maxBytes: 65536, timeoutSec: Double(timeoutSec)) else {
                Darwin.close(fd)
                throw IPCError.protocolError("No response received from daemon")
            }
            let decoded: IPCResponse
            do {
                decoded = try JSONDecoder().decode(IPCResponse.self, from: respData)
            } catch {
                Darwin.close(fd)
                throw error
            }
            if decoded.ok, decoded.handshake?.keepAlive == true {
                persistentFD = fd
                readRemainder = localRemainder
                serverSupportsKeepAlive = true
            } else {
                Darwin.close(fd)
            }
            return decoded
        }

        // First frame is non-hello: probe `hello` first to check keep-alive support, or fall back to single-shot.
        var helloPayload = try JSONEncoder().encode(IPCRequest(command: "hello"))
        helloPayload.append(0x0A)
        if ipcWriteAllFD(fd, data: helloPayload),
           let hsData = ipcReadLineBuffered(fd, remainder: &localRemainder, maxBytes: 65536, timeoutSec: Double(min(timeoutSec, 2))),
           let hsResp = try? JSONDecoder().decode(IPCResponse.self, from: hsData),
           hsResp.ok,
           hsResp.handshake?.keepAlive == true {
            guard ipcWriteAllFD(fd, data: payload),
                  let respData = ipcReadLineBuffered(fd, remainder: &localRemainder, maxBytes: 65536, timeoutSec: Double(timeoutSec)) else {
                Darwin.close(fd)
                throw IPCError.protocolError("No response received from daemon")
            }
            let decoded: IPCResponse
            do {
                decoded = try JSONDecoder().decode(IPCResponse.self, from: respData)
            } catch {
                Darwin.close(fd)
                throw error
            }
            persistentFD = fd
            readRemainder = localRemainder
            serverSupportsKeepAlive = true
            return decoded
        }

        Darwin.close(fd)
        return try sendOneShot(request, timeoutSec: timeoutSec)
    }
}
