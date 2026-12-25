import Foundation
import Testing
import CryptoKit
import Network
@testable import PasswardsCore

/// Fake app side: approves every pairing, remembers it, serves canned RPCs.
private final class FakeAppSide: BrowserBridgeDelegate, BrowserPairingStore, @unchecked Sendable {
    let lock = NSLock()
    var pairings: [Data: Data] = [:]
    var approvedCodes: [String] = []
    var approve = true
    var names: [String?] = []
    var uses: [String?] = []
    /// Run while a request is being answered, like a Touch ID prompt on screen.
    var duringRequest: (@Sendable () async -> Void)?
    var approvalDelay: Duration = .zero

    func approveBrowserPairing(verificationCode: String, client: String?) async -> Bool {
        lock.withLock { approvedCodes.append(verificationCode); names.append(client) }
        try? await Task.sleep(for: approvalDelay)
        return lock.withLock { approve }
    }

    func handleBrowserRequest(_ request: BrowserRequest) async -> BrowserResponse {
        await lock.withLock { duringRequest }?()
        switch request.method {
        case .status:
            return BrowserResponse(id: request.id, locked: false)
        case .credentialsQuery:
            return BrowserResponse(id: request.id, matches: [
                .init(itemID: "item-1", title: "GitHub", username: "michael"),
            ])
        case .credentialsFill:
            return BrowserResponse(id: request.id, username: "michael", password: "hunter2")
        case .credentialsCopy:
            return BrowserResponse(id: request.id)
        case .loginCheck:
            return BrowserResponse(id: request.id, matches: [])
        case .loginSave:
            return BrowserResponse(id: request.id, savedItemID: "item-2")
        case .fillPending:
            return BrowserResponse(id: request.id, username: "michael", password: "hunter2", submit: true)
        case .codeFill, .codeCopy, .itemIcons, .generate, .generatedCopy, .generatedUsed, .appOpen, .appLock, .unsupported:
            return BrowserResponse(id: request.id)
        }
    }

    func pairingSecret(forExtensionKey key: Data) async -> Data? {
        lock.withLock { pairings[key] }
    }

    func savePairing(extensionKey: Data, secret: Data, client: String?) async {
        lock.withLock { pairings[extensionKey] = secret }
    }

    func notePairingUse(extensionKey: Data, client: String?) async {
        lock.withLock { uses.append(client) }
    }
}

/// Minimal extension-side client speaking the wire protocol over the socket,
/// the same way the JS background worker will.
private final class FakeExtensionClient: @unchecked Sendable {
    let connection: NWConnection
    var buffer = Data()
    var pending: [BrowserWireMessage] = []

    init(socketPath: String) {
        connection = NWConnection(to: .unix(path: socketPath), using: .tcp)
        connection.start(queue: DispatchQueue(label: "fake-extension"))
    }

    func send(_ message: BrowserWireMessage) async throws {
        let data = try NativeMessageFraming.encodeMessage(message)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            })
        }
    }

    func receive() async throws -> BrowserWireMessage {
        while true {
            if !pending.isEmpty { return pending.removeFirst() }
            let chunk: Data = try await withCheckedThrowingContinuation { c in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let error { c.resume(throwing: error) }
                    else if let data, !data.isEmpty { c.resume(returning: data) }
                    else if isComplete { c.resume(throwing: BrowserChannelCrypto.ChannelError.decryptFailed) }
                    else { c.resume(returning: Data()) }
                }
            }
            buffer += chunk
            for frame in try NativeMessageFraming.drainFrames(from: &buffer) {
                pending.append(try NativeMessageFraming.decodeMessage(frame))
            }
        }
    }

    /// One round trip: send a message, await the single reply.
    func roundTrip(_ message: BrowserWireMessage) async throws -> BrowserWireMessage {
        try await send(message)
        return try await receive()
    }
}

@Suite("Browser bridge server", .serialized)
struct BrowserBridgeServerTests {

    private func tempSocketPath() -> String {
        // Unix socket paths cap at ~104 bytes; keep it short.
        "/tmp/2pw-test-\(UInt32.random(in: 0..<UInt32.max)).sock"
    }

    private func makeServer(_ app: FakeAppSide) async throws -> (BrowserBridgeServer, String) {
        let path = tempSocketPath()
        let server = BrowserBridgeServer(socketPath: path, delegate: app, pairings: app)
        try await server.start()
        try await Task.sleep(for: .milliseconds(200))
        return (server, path)
    }

    /// Drive the pairing handshake to a verdict, polling like the JS does.
    private func pair(
        client: FakeExtensionClient, expectConfirmed: Bool, name: String? = nil
    ) async throws -> (staticKey: Curve25519.KeyAgreement.PrivateKey, staticPub: Data, secret: SymmetricKey, code: String) {
        let cid = UUID().uuidString
        let staticKey = Curve25519.KeyAgreement.PrivateKey()
        let staticPub = staticKey.publicKey.rawRepresentation

        let commit = try await client.roundTrip(BrowserWireMessage(type: .pairRequest, cid: cid))
        #expect(commit.type == .pairCommit)
        #expect(commit.publicKey == nil) // revealed only after ours is sent
        let response = try await client.roundTrip(
            BrowserWireMessage(type: .pairKey, cid: cid, publicKey: staticPub.base64EncodedString(), client: name))
        #expect(response.type == .pairResponse)
        let appPub = Data(base64Encoded: response.publicKey!)!
        #expect(commit.commitment == BrowserChannelCrypto.commitment(toAppPublicKey: appPub).base64EncodedString())
        let (secret, code) = try BrowserChannelCrypto.pairing(
            myPrivateKey: staticKey, peerPublicKey: appPub,
            extensionPublicKey: staticPub, appPublicKey: appPub)

        // Poll until the app's async approval resolves.
        for _ in 0..<50 {
            let verdict = try await client.roundTrip(BrowserWireMessage(type: .pairPoll, cid: cid))
            if verdict.type == .pairPending { try await Task.sleep(for: .milliseconds(50)); continue }
            #expect(verdict.type == (expectConfirmed ? .pairConfirmed : .pairRejected))
            return (staticKey, staticPub, secret, code)
        }
        Issue.record("pairing never resolved")
        return (staticKey, staticPub, secret, code)
    }

    /// Open a session over `client` for `cid`, returning the derived keys.
    private func startSession(
        client: FakeExtensionClient, cid: String,
        staticPub: Data, secret: SymmetricKey, name: String? = nil
    ) async throws -> (extToApp: SymmetricKey, appToExt: SymmetricKey) {
        let eph = Curve25519.KeyAgreement.PrivateKey()
        let ephPub = eph.publicKey.rawRepresentation
        let accept = try await client.roundTrip(BrowserWireMessage(
            type: .sessionStart, cid: cid,
            publicKey: staticPub.base64EncodedString(),
            ephemeralKey: ephPub.base64EncodedString(), client: name))
        #expect(accept.type == .sessionAccept)
        let appEph = Data(base64Encoded: accept.ephemeralKey!)!
        let keys = try BrowserChannelCrypto.sessionKeys(
            myEphemeral: eph, peerEphemeralPublicKey: appEph, pairingSecret: secret,
            extensionEphemeralPublicKey: ephPub, appEphemeralPublicKey: appEph)
        return (keys.extensionToApp, keys.appToExtension)
    }

    @Test func pairThenSessionThenRPC() async throws {
        let app = FakeAppSide()
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }

        let client = FakeExtensionClient(socketPath: path)
        let paired = try await pair(client: client, expectConfirmed: true)
        #expect(app.lock.withLock { app.approvedCodes } == [paired.code])

        // Session over a new connection (like a browser restart).
        let cid = UUID().uuidString
        let client2 = FakeExtensionClient(socketPath: path)
        let keys = try await startSession(
            client: client2, cid: cid, staticPub: paired.staticPub, secret: paired.secret)

        // RPCs.
        let query = BrowserRequest(id: 1, method: .credentialsQuery, url: "https://github.com/login")
        let reply1 = try BrowserChannelCrypto.open(
            try await client2.roundTrip(try BrowserChannelCrypto.seal(
                JSONEncoder().encode(query), role: .extensionSide, seq: 0, key: keys.extToApp).with(cid: cid)),
            from: .app, expectedSeq: 0, key: keys.appToExt)
        #expect(try JSONDecoder().decode(BrowserResponse.self, from: reply1).matches?.first?.title == "GitHub")

        let fill = BrowserRequest(id: 2, method: .credentialsFill, url: "https://github.com/login", itemID: "item-1")
        let reply2 = try BrowserChannelCrypto.open(
            try await client2.roundTrip(try BrowserChannelCrypto.seal(
                JSONEncoder().encode(fill), role: .extensionSide, seq: 1, key: keys.extToApp).with(cid: cid)),
            from: .app, expectedSeq: 1, key: keys.appToExt)
        #expect(try JSONDecoder().decode(BrowserResponse.self, from: reply2).password == "hunter2")
    }

    @Test func sessionResumesAcrossReconnect() async throws {
        // The whole point of cid-keying: Safari's relay can drop and reopen the
        // socket mid-session, so a NEW socket carrying the same cid must keep
        // the sequence counters running rather than reset them.
        let app = FakeAppSide()
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }

        let client = FakeExtensionClient(socketPath: path)
        let paired = try await pair(client: client, expectConfirmed: true)

        let cid = UUID().uuidString
        let connA = FakeExtensionClient(socketPath: path)
        let keys = try await startSession(
            client: connA, cid: cid, staticPub: paired.staticPub, secret: paired.secret)

        // First RPC on connection A (seq 0).
        let q0 = BrowserRequest(id: 1, method: .status)
        let r0 = try BrowserChannelCrypto.open(
            try await connA.roundTrip(try BrowserChannelCrypto.seal(
                JSONEncoder().encode(q0), role: .extensionSide, seq: 0, key: keys.extToApp).with(cid: cid)),
            from: .app, expectedSeq: 0, key: keys.appToExt)
        #expect(try JSONDecoder().decode(BrowserResponse.self, from: r0).locked == false)

        // Reconnect: brand-new socket, SAME cid + SAME keys, next seq (1).
        let connB = FakeExtensionClient(socketPath: path)
        let q1 = BrowserRequest(id: 2, method: .credentialsFill, itemID: "item-1")
        let r1 = try BrowserChannelCrypto.open(
            try await connB.roundTrip(try BrowserChannelCrypto.seal(
                JSONEncoder().encode(q1), role: .extensionSide, seq: 1, key: keys.extToApp).with(cid: cid)),
            from: .app, expectedSeq: 1, key: keys.appToExt)
        #expect(try JSONDecoder().decode(BrowserResponse.self, from: r1).password == "hunter2")
    }

    @Test func sessionEndDropsSession() async throws {
        let app = FakeAppSide()
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }

        let client = FakeExtensionClient(socketPath: path)
        let paired = try await pair(client: client, expectConfirmed: true)

        let cid = UUID().uuidString
        let conn = FakeExtensionClient(socketPath: path)
        let keys = try await startSession(
            client: conn, cid: cid, staticPub: paired.staticPub, secret: paired.secret)

        _ = try await conn.roundTrip(BrowserWireMessage(type: .sessionEnd, cid: cid))

        // After session-end the cid is gone: an enc must be refused, not served.
        let q = BrowserRequest(id: 1, method: .status)
        let reply = try await conn.roundTrip(try BrowserChannelCrypto.seal(
            JSONEncoder().encode(q), role: .extensionSide, seq: 0, key: keys.extToApp).with(cid: cid))
        #expect(reply.type == .error)
    }

    @Test func unpairedSessionIsRefused() async throws {
        let app = FakeAppSide()
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }

        let client = FakeExtensionClient(socketPath: path)
        let eph = Curve25519.KeyAgreement.PrivateKey()
        let reply = try await client.roundTrip(BrowserWireMessage(
            type: .sessionStart, cid: UUID().uuidString,
            publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString(),
            ephemeralKey: eph.publicKey.rawRepresentation.base64EncodedString()))
        #expect(reply.type == .error)
        #expect(reply.message == "not paired")
    }

    @Test func rejectedPairingIsNotStored() async throws {
        let app = FakeAppSide()
        app.approve = false
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }

        let client = FakeExtensionClient(socketPath: path)
        _ = try await pair(client: client, expectConfirmed: false)
        #expect(app.lock.withLock { app.pairings.isEmpty })
    }

    @Test("A second pairing request can't swap its key into one awaiting approval")
    func pairingKeyCannotBeSwapped() async throws {
        let app = FakeAppSide()
        app.approvalDelay = .milliseconds(200)
        let server = BrowserBridgeServer(socketPath: tempSocketPath(), delegate: app, pairings: app)
        func newKey(cid: String) -> (key: Data, message: BrowserWireMessage) {
            let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
            return (key, BrowserWireMessage(type: .pairKey, cid: cid, publicKey: key.base64EncodedString()))
        }
        let real = newKey(cid: "shared")

        #expect(await server.handle(real.message).type == .error) // no commitment asked for
        #expect(await server.handle(BrowserWireMessage(type: .pairRequest, cid: "shared")).type == .pairCommit)
        #expect(await server.handle(real.message).type == .pairResponse)
        #expect(await server.handle(BrowserWireMessage(type: .pairRequest, cid: "shared")).type == .error)
        #expect(await server.handle(newKey(cid: "shared").message).type == .error)
        // Nor stack up a second prompt under another cid.
        #expect(await server.handle(BrowserWireMessage(type: .pairRequest, cid: "other")).type == .pairCommit)
        #expect(await server.handle(newKey(cid: "other").message).type == .error)

        for _ in 0..<100 where app.lock.withLock({ app.pairings.isEmpty }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(app.lock.withLock { Array(app.pairings.keys) } == [real.key])
        #expect(app.lock.withLock { app.approvedCodes.count } == 1)
    }

    private func call(_ client: FakeExtensionClient, _ json: String, seq: UInt64, cid: String,
                      keys: (extToApp: SymmetricKey, appToExt: SymmetricKey)) async throws -> BrowserWireMessage {
        try await client.roundTrip(try BrowserChannelCrypto.seal(
            Data(json.utf8), role: .extensionSide, seq: seq, key: keys.extToApp).with(cid: cid))
    }

    private func response(_ message: BrowserWireMessage, seq: UInt64, key: SymmetricKey) throws -> BrowserResponse {
        try JSONDecoder().decode(BrowserResponse.self, from: BrowserChannelCrypto.open(
            message, from: .app, expectedSeq: seq, key: key))
    }

    @Test("A request from a newer extension is refused without ending the session")
    func unknownRequestKeepsSession() async throws {
        let app = FakeAppSide()
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }
        let client = FakeExtensionClient(socketPath: path)
        let paired = try await pair(client: client, expectConfirmed: true)
        let cid = UUID().uuidString
        let keys = try await startSession(client: client, cid: cid, staticPub: paired.staticPub, secret: paired.secret)

        for (seq, json) in [#"{"id":1,"method":"time.travel"}"#, #"{"id":2}"#].enumerated() {
            let reply = try response(try await call(client, json, seq: UInt64(seq), cid: cid, keys: keys), seq: UInt64(seq), key: keys.appToExt)
            #expect(reply.error == BrowserResponse.unsupported)
        }
        let status = try response(
            try await call(client, #"{"id":3,"method":"status","future":true}"#, seq: 2, cid: cid, keys: keys), seq: 2, key: keys.appToExt)
        #expect(status.locked == false)
    }

    @Test("Revoking a browser ends its session at once and withholds a reply in progress")
    func revokeDropsLiveSessions() async throws {
        let app = FakeAppSide()
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }
        let client = FakeExtensionClient(socketPath: path)
        let first = try await pair(client: client, expectConfirmed: true)
        let second = try await pair(client: client, expectConfirmed: true)
        let firstKeys = try await startSession(client: client, cid: "first", staticPub: first.staticPub, secret: first.secret)
        let secondKeys = try await startSession(client: client, cid: "second", staticPub: second.staticPub, secret: second.secret)

        // Revoked while the user looks at the Touch ID prompt.
        app.lock.withLock {
            app.duringRequest = {
                app.lock.withLock { app.pairings[first.staticPub] = nil }
                await server.revoke(extensionKey: first.staticPub)
            }
        }
        let fill = #"{"id":1,"method":"credentials.fill","itemID":"item-1","url":"https://github.com"}"#
        let refused = try await call(client, fill, seq: 0, cid: "first", keys: firstKeys)
        #expect(refused.type == .error)
        #expect(refused.payload == nil)
        app.lock.withLock { app.duringRequest = nil }

        #expect(try await call(client, fill, seq: 1, cid: "first", keys: firstKeys).type == .error)
        let restart = try await client.roundTrip(BrowserWireMessage(
            type: .sessionStart, cid: "again", publicKey: first.staticPub.base64EncodedString(),
            ephemeralKey: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()))
        #expect(restart.message == "not paired")
        // The other browser is unaffected.
        #expect(try response(try await call(client, fill, seq: 0, cid: "second", keys: secondKeys), seq: 0, key: secondKeys.appToExt).password == "hunter2")
    }

    @Test("Connected means an open connection that proved it holds the pairing secret")
    func connectedPairings() async throws {
        let app = FakeAppSide()
        let (server, path) = try await makeServer(app)
        defer { Task { await server.stop() } }
        let client = FakeExtensionClient(socketPath: path)
        let paired = try await pair(client: client, expectConfirmed: true, name: "Google Chrome\nApproved by Apple 🎉")
        #expect(app.lock.withLock { app.names } == ["Google ChromeApproved by Apple"])

        let keys = try await startSession(client: client, cid: "c", staticPub: paired.staticPub, secret: paired.secret, name: "Google Chrome")
        #expect(await server.connectedExtensionKeys().isEmpty) // anyone can start one
        _ = try await call(client, #"{"id":1,"method":"status"}"#, seq: 0, cid: "c", keys: keys)
        _ = try await call(client, #"{"id":2,"method":"status"}"#, seq: 1, cid: "c", keys: keys)
        #expect(await server.connectedExtensionKeys() == [paired.staticPub])
        #expect(app.lock.withLock { app.uses } == ["Google Chrome"])

        client.connection.cancel()
        for _ in 0..<100 where await !server.connectedExtensionKeys().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await server.connectedExtensionKeys().isEmpty)
    }
}

private extension BrowserWireMessage {
    /// Stamp the connection id onto a sealed envelope (seal() doesn't know it).
    func with(cid: String) -> BrowserWireMessage {
        var copy = self
        copy.cid = cid
        return copy
    }
}
