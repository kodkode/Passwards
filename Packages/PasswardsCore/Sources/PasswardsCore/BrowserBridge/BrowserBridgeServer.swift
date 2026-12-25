import Foundation
import CryptoKit
import Network
import os

/// App-side callbacks the bridge needs. Implemented by the app target;
/// kept abstract here so the whole server is testable headless.
public protocol BrowserBridgeDelegate: Sendable {
    /// Show the verification code and ask the user to approve the new
    /// browser pairing. Return false to reject. `client` is what the browser calls
    /// itself, which proves nothing.
    func approveBrowserPairing(verificationCode: String, client: String?) async -> Bool
    /// Serve one decrypted RPC. Implementations decide lock-state policy.
    func handleBrowserRequest(_ request: BrowserRequest) async -> BrowserResponse
}

/// Persistence for approved pairings (the app stores them in the Keychain).
public protocol BrowserPairingStore: Sendable {
    func pairingSecret(forExtensionKey key: Data) async -> Data?
    func savePairing(extensionKey: Data, secret: Data, client: String?) async
    /// A session of this pairing sent its first valid message.
    func notePairingUse(extensionKey: Data, client: String?) async
}

/// Unix-socket server speaking the `BrowserWireMessage` protocol.
///
/// Session and pairing state are keyed by the extension's `cid`, not by socket
/// connection — so the same logical port resumes its sequence counters even if
/// the underlying socket is dropped and reopened. That's what lets Safari's
/// short-lived app-extension act as a stateless relay: it may reconnect between
/// any two messages, and the app simply continues the `cid`'s session. Chrome's
/// persistent host connection is just the degenerate case where one socket
/// carries the whole `cid` lifetime.
public actor BrowserBridgeServer {
    /// Both the app (server) and the Safari extension (client) must agree on
    /// this; on macOS an app-group id is Team-ID-prefixed.
    public static let appGroupIdentifier = "L5774582ZK.com.michael.passwards"

    /// Lives in the shared App Group container so the sandboxed Safari
    /// app-extension can reach it too (a sandboxed process may only open a
    /// Unix socket inside a group container both sides are entitled for). The
    /// short filename keeps the path under the 104-byte `sockaddr_un` limit.
    public static func defaultSocketPath() -> String {
        if let test = TestMode.socketPath("2pw.sock") { return test }
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return container.appendingPathComponent("2pw.sock").path
        }
        // Unentitled contexts (unit tests, command-line tooling): the group
        // container is unavailable, so fall back to the home directory.
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".2password-bridge.sock").path
        #else
        // The browser bridge is a macOS-only feature; on iOS the group container
        // always resolves, so this fallback is unreachable. Kept compilable only
        // because iOS links PasswardsCore.
        return NSTemporaryDirectory() + ".2password-bridge.sock"
        #endif
    }

    /// Per-`cid` decrypted session, owned here (not in the transient socket).
    private struct Session {
        /// Tells a session apart from a later one with the same `cid`.
        let id = UUID()
        let extensionKey: Data
        let client: String?
        /// The peer has sent a message that decrypts, so it holds the pairing secret.
        var isProven = false
        /// Where its last message came from.
        var connection: ObjectIdentifier?
        var extensionToApp: SymmetricKey
        var appToExtension: SymmetricKey
        var receiveSeq: UInt64
        var sendSeq: UInt64
        var lastSeen: Date
    }

    /// A pairing whose verification code the user is currently deciding on.
    /// The verdict is *pulled* by the extension via `pairPoll`, because Safari
    /// forbids the app pushing an unsolicited `pairConfirmed`.
    private struct PendingPairing {
        enum Verdict { case pending, confirmed, rejected }
        var secret: Data
        var extensionKey: Data
        var client: String?
        var verdict: Verdict
        var createdAt: Date
    }

    private static let sessionTTL: TimeInterval = 600   // 10 min idle
    private static let pairingTTL: TimeInterval = 300   // 5 min to approve

    private let path: String
    private let delegate: BrowserBridgeDelegate
    private let pairings: BrowserPairingStore
    private var listener: NWListener?
    private var connectionTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var sessions: [String: Session] = [:]
    private var pendingPairings: [String: PendingPairing] = [:]
    /// App keys committed to but not revealed yet, by `cid`.
    private var offeredKeys: [String: (key: Curve25519.KeyAgreement.PrivateKey, createdAt: Date)] = [:]
    private var isAwaitingApproval = false
    /// Revoked since launch, for a session start that already has the secret.
    private var revokedKeys: Set<Data> = []

    public init(socketPath: String, delegate: BrowserBridgeDelegate, pairings: BrowserPairingStore) {
        self.path = socketPath
        self.delegate = delegate
        self.pairings = pairings
    }

    public func start() throws {
        guard listener == nil else { return }
        // The group container is provisioned lazily; make sure it exists so
        // bind() doesn't fail on a missing parent directory.
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        // A stale socket file from a previous run blocks bind.
        unlink(path)
        let parameters = NWParameters()
        parameters.defaultProtocolStack.transportProtocol = NWProtocolTCP.Options()
        parameters.requiredLocalEndpoint = NWEndpoint.unix(path: path)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            Task { await self.adopt(connection) }
        }
        listener.stateUpdateHandler = { [path] state in
            switch state {
            case .ready:
                // Only this user may talk to the vault.
                chmod(path, 0o600)
            case .failed(let error):
                Logger(subsystem: "com.michael.passwards", category: "browser-bridge")
                    .error("listener failed: \(error)")
            default:
                break
            }
        }
        listener.start(queue: DispatchQueue(label: "browser-bridge-listener"))
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        for task in connectionTasks.values { task.cancel() }
        connectionTasks.removeAll()
        sessions.removeAll()
        pendingPairings.removeAll()
        offeredKeys.removeAll()
        unlink(path)
    }

    /// Ends every session of a pairing at once, including a request the app is
    /// still working on. Remove it from the pairing store first.
    public func revoke(extensionKey: Data) {
        revokedKeys.insert(extensionKey)
        sessions = sessions.filter { $0.value.extensionKey != extensionKey }
        pendingPairings = pendingPairings.filter { $0.value.extensionKey != extensionKey }
    }

    /// Pairings with an open connection that has proven it holds the secret.
    public func connectedExtensionKeys() -> Set<Data> {
        Set(sessions.values.filter { session in
            session.isProven && session.connection != nil
        }.map(\.extensionKey))
    }

    private func adopt(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let bridge = BridgeConnection(connection: connection, server: self)
        connectionTasks[id] = Task {
            await bridge.run()
            self.forget(id)
        }
    }

    private func forget(_ id: ObjectIdentifier) {
        connectionTasks[id] = nil
        for (cid, session) in sessions where session.connection == id { sessions[cid]?.connection = nil }
    }

    // MARK: Dispatch (all state lives here, serialized by the actor)

    /// Handle one inbound wire message and return exactly one reply. One reply
    /// per inbound message is what keeps the protocol usable over Safari's
    /// per-message `beginRequest`/`completeRequest` relay.
    func handle(_ message: BrowserWireMessage, from connection: ObjectIdentifier? = nil) async -> BrowserWireMessage {
        switch message.type {
        case .pairRequest:  return handlePairRequest(message)
        case .pairKey:      return handlePairKey(message)
        case .pairPoll:     return handlePairPoll(message.cid)
        case .sessionStart: return await handleSessionStart(message)
        case .sessionEnd:
            if let cid = message.cid { sessions[cid] = nil }
            return BrowserWireMessage(type: .sessionEnd, cid: message.cid)
        case .enc:          return await handleEnc(message, from: connection)
        default:
            return BrowserWireMessage(type: .error, cid: message.cid, message: "protocol error")
        }
    }

    // MARK: Pairing (request → response, then poll for the user's verdict)

    /// Step 1: commit to a fresh app key without revealing it.
    private func handlePairRequest(_ message: BrowserWireMessage) -> BrowserWireMessage {
        guard let cid = message.cid else {
            return BrowserWireMessage(type: .error, message: "invalid pairing request")
        }
        // Versions before the commitment sent their key here.
        guard message.publicKey == nil else {
            return BrowserWireMessage(type: .error, cid: cid, message: "Reload the Passwards extension to update it, then try again.")
        }
        pruneStalePairings()
        guard offeredKeys[cid] == nil, pendingPairings[cid] == nil else {
            return BrowserWireMessage(type: .error, cid: cid, message: "pairing already in progress")
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        offeredKeys[cid] = (key, Date())
        let commitment = BrowserChannelCrypto.commitment(toAppPublicKey: key.publicKey.rawRepresentation)
        return BrowserWireMessage(type: .pairCommit, cid: cid, commitment: commitment.base64EncodedString())
    }

    /// Step 2: the extension's key fixes the code, so ask the user right away. An
    /// attacker can't try again with new keys without another prompt.
    private func handlePairKey(_ message: BrowserWireMessage) -> BrowserWireMessage {
        guard let cid = message.cid, let appKeyPair = offeredKeys.removeValue(forKey: cid)?.key,
              let keyB64 = message.publicKey, let extensionKey = Data(base64Encoded: keyB64), extensionKey.count == 32 else {
            return BrowserWireMessage(type: .error, cid: message.cid, message: "invalid pairing request")
        }
        // One question at a time, so prompts can't be stacked up to wear the user down.
        guard !isAwaitingApproval else {
            return BrowserWireMessage(type: .error, cid: cid, message: "Another browser is waiting for approval in Passwards.")
        }
        let appPublic = appKeyPair.publicKey.rawRepresentation
        guard let (secret, code) = try? BrowserChannelCrypto.pairing(
            myPrivateKey: appKeyPair, peerPublicKey: extensionKey,
            extensionPublicKey: extensionKey, appPublicKey: appPublic) else {
            return BrowserWireMessage(type: .error, cid: cid, message: "invalid public key")
        }
        pendingPairings[cid] = PendingPairing(
            secret: secret.withUnsafeBytes { Data($0) },
            extensionKey: extensionKey, client: Self.label(message.client), verdict: .pending, createdAt: Date())
        isAwaitingApproval = true

        // Ask the user out of band; the extension learns the verdict via
        // pairPoll (Safari can't be handed an unsolicited push).
        let delegate = self.delegate
        let client = Self.label(message.client)
        Task { [weak self] in
            let approved = await delegate.approveBrowserPairing(verificationCode: code, client: client)
            await self?.completePairing(cid: cid, extensionKey: extensionKey, approved: approved)
        }
        return BrowserWireMessage(type: .pairResponse, cid: cid, publicKey: appPublic.base64EncodedString())
    }

    private func completePairing(cid: String, extensionKey: Data, approved: Bool) async {
        isAwaitingApproval = false
        guard var pending = pendingPairings[cid], pending.extensionKey == extensionKey else { return }
        if approved {
            await pairings.savePairing(extensionKey: pending.extensionKey, secret: pending.secret, client: pending.client)
            pending.verdict = .confirmed
        } else {
            pending.verdict = .rejected
        }
        pendingPairings[cid] = pending
    }

    /// The name goes into a prompt and a list, so it can't be long or contain
    /// line breaks or other tricks.
    static func label(_ client: String?) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .-"))
        let text = String(String.UnicodeScalarView((client ?? "").unicodeScalars.filter(allowed.contains)).prefix(40))
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private func handlePairPoll(_ cid: String?) -> BrowserWireMessage {
        guard let cid, let pending = pendingPairings[cid] else {
            return BrowserWireMessage(type: .error, cid: cid, message: "unknown pairing")
        }
        switch pending.verdict {
        case .pending:
            return BrowserWireMessage(type: .pairPending, cid: cid)
        case .confirmed:
            pendingPairings[cid] = nil
            return BrowserWireMessage(type: .pairConfirmed, cid: cid)
        case .rejected:
            pendingPairings[cid] = nil
            return BrowserWireMessage(type: .pairRejected, cid: cid)
        }
    }

    // MARK: Session

    private func handleSessionStart(_ message: BrowserWireMessage) async -> BrowserWireMessage {
        guard let cid = message.cid,
              let staticB64 = message.publicKey, let extensionKey = Data(base64Encoded: staticB64),
              let ephB64 = message.ephemeralKey, let extensionEphemeral = Data(base64Encoded: ephB64) else {
            return BrowserWireMessage(type: .error, cid: message.cid, message: "invalid session start")
        }
        guard let secretData = await pairings.pairingSecret(forExtensionKey: extensionKey) else {
            return BrowserWireMessage(type: .error, cid: cid, message: "not paired")
        }
        guard !revokedKeys.contains(extensionKey) else {
            return BrowserWireMessage(type: .error, cid: cid, message: "not paired")
        }
        let appEphemeral = Curve25519.KeyAgreement.PrivateKey()
        let appEphemeralPublic = appEphemeral.publicKey.rawRepresentation
        guard let keys = try? BrowserChannelCrypto.sessionKeys(
            myEphemeral: appEphemeral, peerEphemeralPublicKey: extensionEphemeral,
            pairingSecret: SymmetricKey(data: secretData),
            extensionEphemeralPublicKey: extensionEphemeral, appEphemeralPublicKey: appEphemeralPublic) else {
            return BrowserWireMessage(type: .error, cid: cid, message: "invalid public key")
        }
        pruneStaleSessions()
        // A fresh session-start replaces any prior session for this cid (fresh
        // ephemerals → fresh keys → counters reset to 0).
        sessions[cid] = Session(
            extensionKey: extensionKey, client: Self.label(message.client),
            extensionToApp: keys.extensionToApp, appToExtension: keys.appToExtension,
            receiveSeq: 0, sendSeq: 0, lastSeen: Date())
        return BrowserWireMessage(type: .sessionAccept, cid: cid, ephemeralKey: appEphemeralPublic.base64EncodedString())
    }

    private func handleEnc(_ message: BrowserWireMessage, from connection: ObjectIdentifier?) async -> BrowserWireMessage {
        guard let cid = message.cid, var session = sessions[cid] else {
            return BrowserWireMessage(type: .error, cid: message.cid, message: "no session")
        }
        guard let plaintext = try? BrowserChannelCrypto.open(
                message, from: .extensionSide, expectedSeq: session.receiveSeq, key: session.extensionToApp) else {
            // Desync or tampering: drop the session so the extension re-handshakes.
            sessions[cid] = nil
            return BrowserWireMessage(type: .error, cid: cid, message: "session desync")
        }
        // Reserve and commit the counter advance BEFORE awaiting the delegate,
        // so a duplicate/concurrent frame for the same cid (actor reentrancy)
        // is rejected by the seq check rather than reading stale state.
        let sendSeq = session.sendSeq
        session.receiveSeq += 1
        session.sendSeq += 1
        session.lastSeen = Date()
        session.connection = connection
        let isFirst = !session.isProven
        session.isProven = true
        sessions[cid] = session
        if isFirst { await pairings.notePairingUse(extensionKey: session.extensionKey, client: session.client) }

        // A request from a newer extension is refused, not treated as tampering.
        let response = if let request = try? JSONDecoder().decode(BrowserRequest.self, from: plaintext),
                          request.method != .unsupported {
            await delegate.handleBrowserRequest(request)
        } else {
            BrowserResponse(id: 0, error: BrowserResponse.unsupported)
        }
        // Revoked while the user was approving it: nothing goes out.
        guard sessions[cid]?.id == session.id else {
            return BrowserWireMessage(type: .error, cid: cid, message: "no session")
        }
        guard let payload = try? JSONEncoder().encode(response),
              var sealed = try? BrowserChannelCrypto.seal(payload, role: .app, seq: sendSeq, key: session.appToExtension) else {
            sessions[cid] = nil
            return BrowserWireMessage(type: .error, cid: cid, message: "seal failed")
        }
        sealed.cid = cid
        return sealed
    }

    // MARK: Expiry

    private func pruneStaleSessions() {
        let cutoff = Date().addingTimeInterval(-Self.sessionTTL)
        sessions = sessions.filter { $0.value.lastSeen > cutoff }
    }

    private func pruneStalePairings() {
        let cutoff = Date().addingTimeInterval(-Self.pairingTTL)
        pendingPairings = pendingPairings.filter { $0.value.createdAt > cutoff }
        offeredKeys = offeredKeys.filter { $0.value.createdAt > cutoff }
    }
}

/// Per-connection transport: frames the socket byte stream into wire messages,
/// hands each to the server for dispatch, and writes back the single reply.
/// Holds no session state — that lives in `BrowserBridgeServer`, keyed by cid.
private actor BridgeConnection {
    private let connection: NWConnection
    private weak var server: BrowserBridgeServer?
    private var buffer = Data()

    init(connection: NWConnection, server: BrowserBridgeServer) {
        self.connection = connection
        self.server = server
    }

    func run() async {
        connection.start(queue: DispatchQueue(label: "browser-bridge-connection"))
        do {
            while true {
                guard let chunk = try await receiveChunk() else { break }
                buffer += chunk
                for frame in try NativeMessageFraming.drainFrames(from: &buffer) {
                    let message = try NativeMessageFraming.decodeMessage(frame)
                    if let reply = await server?.handle(message, from: ObjectIdentifier(connection)) {
                        try await send(reply)
                    }
                }
            }
        } catch {
            try? await send(BrowserWireMessage(type: .error, message: "protocol error"))
        }
        connection.cancel()
    }

    // MARK: Network plumbing

    private func receiveChunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    private func send(_ message: BrowserWireMessage) async throws {
        let data = try NativeMessageFraming.encodeMessage(message)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
}
