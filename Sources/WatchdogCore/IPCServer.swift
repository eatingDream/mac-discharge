import CSMCBridge
import Darwin
import Dispatch
import Foundation
import IPCProtocol

public final class IPCServer {
    public typealias RequestHandler = (IPCRequest, PeerIdentity) -> IPCResponse
    public typealias PeerCDHashResolver = (Int32) -> String?
    public typealias ResponseCompletionHandler = (IPCRequest, IPCResponse) -> Void

    private static let maxTotalConnections = 16
    private static let maxPersistentConnections = 4
    private static let frameDeadlineSeconds: Double = 3.0
    private static let persistentIdleTimeoutSeconds: Double = 30.0
    private static let maxFrameBytes = 65536

    private final class PersistentClientSession {
        let fd: Int32
        let peerUID: uid_t
        var cachedCDHash: String?
        var remainder: Data
        var readSource: DispatchSourceRead?
        var idleTimer: DispatchSourceTimer?
        private let closeLock = NSLock()
        private var closed = false

        init(fd: Int32, peerUID: uid_t, cachedCDHash: String?, remainder: Data) {
            self.fd = fd
            self.peerUID = peerUID
            self.cachedCDHash = cachedCDHash
            self.remainder = remainder
        }

        func markClosingOnce() -> Bool {
            closeLock.lock()
            defer { closeLock.unlock() }
            if closed { return false }
            closed = true
            return true
        }
    }

    private let socketPath: String
    private let authorizer: PeerAuthorizing
    private let cdhashResolver: PeerCDHashResolver
    private let consoleUIDProvider: () -> uid_t?
    private let handler: RequestHandler
    public var onAfterResponseSent: ResponseCompletionHandler?

    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var accepting = false
    private var activeClientFDs = Set<Int32>()
    private var activePersistentCount = 0

    private let acceptQueue = DispatchQueue(label: "com.macdischarge.ipc.accept")
    private let workerQueue = DispatchQueue(label: "com.macdischarge.ipc.worker", attributes: .concurrent)
    private let persistentIOQueue = DispatchQueue(label: "com.macdischarge.ipc.persistent")
    private let connSemaphore = DispatchSemaphore(value: maxTotalConnections)
    private let inFlightGroup = DispatchGroup()

    public init(
        socketPath: String = AppConstants.socketPath,
        authorizer: PeerAuthorizing = CDHashPeerAuthorizer(),
        cdhashResolver: @escaping PeerCDHashResolver = PeerCodeSignInspector.copyPeerCDHash(socketFD:),
        consoleUIDProvider: @escaping () -> uid_t? = {
            var uid: uid_t = 0
            return smc_get_console_uid(&uid) == 0 ? uid : nil
        },
        handler: @escaping RequestHandler
    ) {
        self.socketPath = socketPath
        self.authorizer = authorizer
        self.cdhashResolver = cdhashResolver
        self.consoleUIDProvider = consoleUIDProvider
        self.handler = handler
    }

    public func start() throws {
        stateLock.lock()
        defer { stateLock.unlock() }

        unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.socketError("socket() failed: errno=\(errno)")
        }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr: sockaddr_un
        do {
            addr = try ipcMakeUnixAddr(socketPath)
        } catch {
            Darwin.close(fd)
            throw error
        }

        // Restrict socket inode creation permissions via umask(0o177) BEFORE bind() so it is never world-open.
        let bindRes: Int32 = {
            let oldMask = Darwin.umask(0o177)
            defer { _ = Darwin.umask(oldMask) }
            return withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }()
        guard bindRes == 0 else {
            let e = errno
            Darwin.close(fd)
            throw IPCError.socketError("bind(\(socketPath)) failed: errno=\(e)")
        }

        if geteuid() == 0 {
            _ = chown(socketPath, 0, 20)
        }
        _ = chmod(socketPath, 0o660)

        guard Darwin.listen(fd, Int32(Self.maxTotalConnections)) == 0 else {
            let e = errno
            Darwin.close(fd)
            unlink(socketPath)
            throw IPCError.socketError("listen() failed: errno=\(e)")
        }

        listenFD = fd
        accepting = true

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    public func stop() {
        stateLock.lock()
        accepting = false
        let fdToClose = listenFD
        listenFD = -1
        let clientsToWake = Array(activeClientFDs)
        stateLock.unlock()

        if fdToClose >= 0 {
            Darwin.shutdown(fdToClose, SHUT_RDWR)
            Darwin.close(fdToClose)
        }
        for cfd in clientsToWake {
            Darwin.shutdown(cfd, SHUT_RDWR)
        }
        unlink(socketPath)

        // Drain all active handlers and persistent sessions cleanly before daemon hardware shutdown.
        _ = inFlightGroup.wait(timeout: .now() + 2.0)
    }

    private func isAccepting() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return accepting
    }

    private func currentListenFD() -> Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return accepting ? listenFD : -1
    }

    private func registerClientFD(_ fd: Int32) {
        stateLock.lock()
        activeClientFDs.insert(fd)
        stateLock.unlock()
    }

    private func unregisterClientFD(_ fd: Int32) {
        stateLock.lock()
        activeClientFDs.remove(fd)
        stateLock.unlock()
    }

    private func tryAcquirePersistentSlot() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard accepting, activePersistentCount < Self.maxPersistentConnections else {
            return false
        }
        activePersistentCount += 1
        return true
    }

    private func releasePersistentSlot() {
        stateLock.lock()
        if activePersistentCount > 0 {
            activePersistentCount -= 1
        }
        stateLock.unlock()
    }

    private func acceptLoop() {
        while true {
            let fd = currentListenFD()
            if fd < 0 { break }

            let clientFD = Darwin.accept(fd, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                if !isAccepting() { break }
                usleep(20_000)
                continue
            }

            if connSemaphore.wait(timeout: .now()) == .timedOut {
                Darwin.close(clientFD)
                continue
            }

            registerClientFD(clientFD)
            inFlightGroup.enter()
            workerQueue.async { [weak self] in
                self?.handleInitialClient(clientFD)
            }
        }
    }

    private func buildPeerIdentity(peerUID: uid_t, cdhash: String?) -> PeerIdentity {
        let consoleUID = consoleUIDProvider()
        // If /dev/console is owned by a logged-in user (uid >= 500), require exact match;
        // if no console user is logged in, allow root only.
        let isConsole = (consoleUID != nil) && (consoleUID! >= 500) && (peerUID == consoleUID!)
        return PeerIdentity(uid: peerUID, isRoot: peerUID == 0, isConsoleUser: isConsole, cdhash: cdhash)
    }

    private func finishOneShotClient(_ fd: Int32) {
        unregisterClientFD(fd)
        Darwin.close(fd)
        connSemaphore.signal()
        inFlightGroup.leave()
    }

    private func processDecodedRequest(
        _ req: IPCRequest,
        fd: Int32,
        peerUID: uid_t,
        cachedCDHash: inout String?
    ) -> (response: IPCResponse, allowKeepAlive: Bool) {
        guard isAccepting() else {
            let resp = IPCResponse(
                ok: false,
                errorCode: IPCErrorCode.serverShuttingDown,
                error: "Background daemon is shutting down."
            )
            return (resp, false)
        }

        if peerUID != 0 && PeerCodeSignInspector.isMutatingCommand(req.command) && cachedCDHash == nil {
            cachedCDHash = cdhashResolver(fd)
        }

        let freshPeer = buildPeerIdentity(peerUID: peerUID, cdhash: cachedCDHash)
        if let deny = authorizer.authorize(peer: freshPeer, command: req.command) {
            let resp = IPCResponse(
                ok: false,
                errorCode: deny.errorCode,
                error: deny.message
            )
            return (resp, false)
        }

        let resp = handler(req, freshPeer)
        let allowKeepAlive = (req.command != "apply_upgrade")
        return (resp, allowKeepAlive)
    }

    private func handleInitialClient(_ fd: Int32) {
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var peerUID: uid_t = 0
        guard smc_get_peer_uid(fd, &peerUID) == 0 else {
            sendResponse(
                fd,
                IPCResponse(
                    ok: false,
                    errorCode: IPCErrorCode.peerIdentityUnverifiable,
                    error: "Unable to verify peer UID."
                )
            )
            finishOneShotClient(fd)
            return
        }

        let initialPeer = buildPeerIdentity(peerUID: peerUID, cdhash: nil)
        guard initialPeer.isRoot || initialPeer.isConsoleUser else {
            sendResponse(
                fd,
                IPCResponse(
                    ok: false,
                    errorCode: IPCErrorCode.unauthorizedNonConsoleUser,
                    error: "Access denied for non-console user (uid=\(peerUID))."
                )
            )
            finishOneShotClient(fd)
            return
        }

        var remainder = Data()
        guard let reqData = ipcReadLineBuffered(
            fd,
            remainder: &remainder,
            maxBytes: Self.maxFrameBytes,
            timeoutSec: Self.frameDeadlineSeconds
        ),
        let req = try? JSONDecoder().decode(IPCRequest.self, from: reqData) else {
            sendResponse(
                fd,
                IPCResponse(
                    ok: false,
                    errorCode: IPCErrorCode.invalidRequest,
                    error: "Invalid request payload or read timeout."
                )
            )
            finishOneShotClient(fd)
            return
        }

        var cachedCDHash: String? = nil
        let (resp, canKeepAlive) = processDecodedRequest(req, fd: fd, peerUID: peerUID, cachedCDHash: &cachedCDHash)
        guard sendResponse(fd, resp) else {
            finishOneShotClient(fd)
            onAfterResponseSent?(req, resp)
            return
        }

        // Only promote to persistent kqueue session when allowed AND within dedicated 4-slot keep-alive budget
        // so 12+ slots remain guaranteed for one-shot CLI invocations!
        guard canKeepAlive, isAccepting(), tryAcquirePersistentSlot() else {
            finishOneShotClient(fd)
            onAfterResponseSent?(req, resp)
            return
        }
        onAfterResponseSent?(req, resp)

        let session = PersistentClientSession(
            fd: fd,
            peerUID: peerUID,
            cachedCDHash: cachedCDHash,
            remainder: remainder
        )
        persistentIOQueue.async { [weak self] in
            self?.attachPersistentSession(session)
        }
    }

    private func attachPersistentSession(_ session: PersistentClientSession) {
        guard isAccepting() else {
            teardownPersistentSession(session)
            return
        }

        // Drain any already-pipelined complete frames in `remainder` immediately before parking in kqueue.
        if !drainReadyFramesOrReadNext(session, triggeredByReadableEvent: false) {
            return
        }

        let readSrc = DispatchSource.makeReadSource(fileDescriptor: session.fd, queue: persistentIOQueue)
        let timer = DispatchSource.makeTimerSource(queue: persistentIOQueue)

        session.readSource = readSrc
        session.idleTimer = timer

        timer.schedule(
            deadline: .now() + Self.persistentIdleTimeoutSeconds,
            leeway: .seconds(2)
        )
        timer.setEventHandler { [weak self] in
            self?.teardownPersistentSession(session)
        }

        readSrc.setEventHandler { [weak self] in
            guard let self = self else { return }
            _ = self.drainReadyFramesOrReadNext(session, triggeredByReadableEvent: true)
        }

        timer.resume()
        readSrc.resume()
    }

    // Returns true if session stays open; false if closed/torn down.
    private func drainReadyFramesOrReadNext(_ session: PersistentClientSession, triggeredByReadableEvent: Bool) -> Bool {
        if !isAccepting() {
            teardownPersistentSession(session)
            return false
        }

        if triggeredByReadableEvent && !session.remainder.contains(0x0A) {
            var chunk = [UInt8](repeating: 0, count: 4096)
            let flags = fcntl(session.fd, F_GETFL, 0)
            _ = fcntl(session.fd, F_SETFL, flags | O_NONBLOCK)
            let n = Darwin.read(session.fd, &chunk, min(chunk.count, Self.maxFrameBytes - session.remainder.count))
            _ = fcntl(session.fd, F_SETFL, flags)

            if n == 0 {
                // Clean EOF from client closing socket (including one-shot CLI clients!).
                teardownPersistentSession(session)
                return false
            }
            if n < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    return true
                }
                teardownPersistentSession(session)
                return false
            }
            session.remainder.append(contentsOf: chunk[0..<n])
            if session.remainder.count >= Self.maxFrameBytes && !session.remainder.contains(0x0A) {
                _ = sendResponse(
                    session.fd,
                    IPCResponse(
                        ok: false,
                        errorCode: IPCErrorCode.invalidRequest,
                        error: "Oversized IPC frame rejected."
                    )
                )
                teardownPersistentSession(session)
                return false
            }

            // First byte arrived without '\n' yet: finish reading the frame within strict 3.0s post-first-byte deadline.
            if !session.remainder.contains(0x0A) {
                guard let line = ipcReadLineBuffered(
                    session.fd,
                    remainder: &session.remainder,
                    maxBytes: Self.maxFrameBytes,
                    timeoutSec: Self.frameDeadlineSeconds
                ) else {
                    _ = sendResponse(
                        session.fd,
                        IPCResponse(
                            ok: false,
                            errorCode: IPCErrorCode.invalidRequest,
                            error: "Incomplete IPC frame timed out."
                        )
                    )
                    teardownPersistentSession(session)
                    return false
                }
                if !dispatchPersistentFrame(line, session: session) {
                    return false
                }
            }
        }

        while let nl = session.remainder.firstIndex(of: 0x0A) {
            let line = Data(session.remainder[..<nl])
            let after = session.remainder.index(after: nl)
            session.remainder = after < session.remainder.endIndex ? Data(session.remainder[after...]) : Data()
            if line.count >= Self.maxFrameBytes {
                _ = sendResponse(
                    session.fd,
                    IPCResponse(
                        ok: false,
                        errorCode: IPCErrorCode.invalidRequest,
                        error: "Oversized IPC frame rejected."
                    )
                )
                teardownPersistentSession(session)
                return false
            }
            if !dispatchPersistentFrame(line, session: session) {
                return false
            }
        }

        session.idleTimer?.schedule(
            deadline: .now() + Self.persistentIdleTimeoutSeconds,
            leeway: .seconds(2)
        )
        return true
    }

    private func dispatchPersistentFrame(_ lineData: Data, session: PersistentClientSession) -> Bool {
        guard let req = try? JSONDecoder().decode(IPCRequest.self, from: lineData) else {
            _ = sendResponse(
                session.fd,
                IPCResponse(
                    ok: false,
                    errorCode: IPCErrorCode.invalidRequest,
                    error: "Malformed JSON request."
                )
            )
            teardownPersistentSession(session)
            return false
        }

        if req.command == "apply_upgrade" {
            // Never execute slow network/disk upgrades on the shared persistentIOQueue!
            // Detach the socket from persistent kqueue sources and run on concurrent workerQueue.
            guard session.markClosingOnce() else { return false }
            if let timer = session.idleTimer {
                session.idleTimer = nil
                timer.setEventHandler {}
                timer.cancel()
            }
            if let readSrc = session.readSource {
                session.readSource = nil
                readSrc.setEventHandler {}
                readSrc.cancel()
            }
            releasePersistentSlot()
            let fd = session.fd
            let peerUID = session.peerUID
            let initialCDHash = session.cachedCDHash
            workerQueue.async { [weak self] in
                guard let self = self else {
                    Darwin.close(fd)
                    return
                }
                var cdhash = initialCDHash
                let (resp, _) = self.processDecodedRequest(req, fd: fd, peerUID: peerUID, cachedCDHash: &cdhash)
                _ = self.sendResponse(fd, resp)
                self.finishOneShotClient(fd)
                self.onAfterResponseSent?(req, resp)
            }
            return false
        }

        var cdhash = session.cachedCDHash
        let (resp, keepOpen) = processDecodedRequest(req, fd: session.fd, peerUID: session.peerUID, cachedCDHash: &cdhash)
        session.cachedCDHash = cdhash

        guard sendResponse(session.fd, resp), keepOpen, isAccepting() else {
            teardownPersistentSession(session)
            onAfterResponseSent?(req, resp)
            return false
        }
        onAfterResponseSent?(req, resp)
        return true
    }

    private func teardownPersistentSession(_ session: PersistentClientSession) {
        guard session.markClosingOnce() else { return }

        if let timer = session.idleTimer {
            session.idleTimer = nil
            timer.setEventHandler {}
            timer.cancel()
        }
        if let readSrc = session.readSource {
            session.readSource = nil
            readSrc.setEventHandler {}
            readSrc.cancel()
        }

        unregisterClientFD(session.fd)
        Darwin.close(session.fd)
        releasePersistentSlot()
        connSemaphore.signal()
        inFlightGroup.leave()
    }

    @discardableResult
    private func sendResponse(_ fd: Int32, _ resp: IPCResponse) -> Bool {
        guard var outData = try? JSONEncoder().encode(resp) else {
            return false
        }
        outData.append(0x0A)
        return ipcWriteAllFD(fd, data: outData)
    }
}
