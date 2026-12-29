import Foundation

/// Wire protocol between the browser extension and the app.
///
/// Transport: Chrome native-messaging framing (4-byte little-endian length +
/// UTF-8 JSON) end to end — the native messaging host is a dumb pipe between
/// the extension port and the app's Unix socket, so the same codec works on
/// both hops and the JS side never re-frames.
///
/// Every message carries a `cid` (connection id) the extension mints once per
/// `connectNative` port. The app keys all session/sequence state by `cid`, not
/// by socket-connection identity — so a relay (Safari's app-extension) that
/// silently drops and reopens the underlying socket mid-session resumes the
/// same `cid` and the sequence counters never reset. See `BrowserBridgeServer`.
///
/// Lifecycle (strictly one reply per inbound message, so it works over Safari's
/// per-message `beginRequest`/`completeRequest` as well as a streaming socket):
///   1. Pairing (once): `pairRequest` → `pairCommit` (a hash of the app's public
///      key); `pairKey` (the extension's public key) → `pairResponse` (the app's);
///      the user approves a verification code shown in both the app and the
///      extension; the extension then polls `pairPoll` → `pairPending` until
///      the app answers `pairConfirmed` / `pairRejected`. (The verdict is a
///      *pulled* reply, never an unsolicited push — Safari forbids pushes.)
///   2. Session (every connect): `sessionStart` ⇄ `sessionAccept` derive fresh
///      AES-GCM keys (see `BrowserChannelCrypto`); `sessionEnd` drops it.
///   3. RPC: `enc` envelopes carrying `BrowserRequest`/`BrowserResponse` JSON.
///
/// Changing it: the extension and the app are updated separately, so every new
/// field must be optional and `Kind` must not grow (an unknown kind closes the
/// connection). New `BrowserRequest.Method`s are fine: the extension checks the
/// `version` that `status` returns before using one, and an app that doesn't know
/// a method answers it with `BrowserResponse.unsupported`.
public struct BrowserWireMessage: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case pairRequest = "pair-request"
        case pairCommit = "pair-commit"
        case pairKey = "pair-key"
        case pairResponse = "pair-response"
        case pairPoll = "pair-poll"
        case pairPending = "pair-pending"
        case pairConfirmed = "pair-confirmed"
        case pairRejected = "pair-rejected"
        case sessionStart = "session-start"
        case sessionAccept = "session-accept"
        case sessionEnd = "session-end"
        case enc
        case error
    }

    public var type: Kind
    /// Connection id minted per extension port; routes every message to its
    /// session/pairing state in the app, independent of socket identity.
    public var cid: String?
    /// With the first message on a port, for the native host: whether it may open the app.
    /// Only for something the user clicked; missing counts as no.
    public var allowLaunch: Bool?
    /// Base64 X25519 static public key (pairing identity).
    public var publicKey: String?
    /// Base64 `BrowserChannelCrypto.commitment` to the app's pairing key.
    public var commitment: String?
    /// Base64 X25519 ephemeral public key (session handshake).
    public var ephemeralKey: String?
    /// Monotonic per-direction counter for `enc` payloads.
    public var seq: UInt64?
    /// Base64 AES-GCM `combined` ciphertext of a request/response JSON.
    public var payload: String?
    /// Human-readable detail for `error`.
    public var message: String?
    /// With `pairKey` and `sessionStart`: what the browser calls itself, e.g.
    /// "Google Chrome". Anyone can claim any name, so it is only ever a label.
    public var client: String?

    public init(type: Kind, cid: String? = nil, allowLaunch: Bool? = nil, publicKey: String? = nil, commitment: String? = nil,
                ephemeralKey: String? = nil, seq: UInt64? = nil, payload: String? = nil, message: String? = nil,
                client: String? = nil) {
        self.type = type
        self.cid = cid
        self.allowLaunch = allowLaunch
        self.publicKey = publicKey
        self.commitment = commitment
        self.ephemeralKey = ephemeralKey
        self.seq = seq
        self.payload = payload
        self.message = message
        self.client = client
    }
}

/// Decrypted RPC request. Flat shape: `method` decides which fields matter.
public struct BrowserRequest: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable {
        /// → `matches` for the page URL. No secrets in the response.
        case credentialsQuery = "credentials.query"
        /// → `username` + `password` for one item; requires prior query.
        case credentialsFill = "credentials.fill"
        /// Popup "Copy": the app puts the password on the clipboard itself, so it
        /// is concealed and cleared like any other copy. No secret in the response.
        case credentialsCopy = "credentials.copy"
        /// After a sign-in: is this login already saved (→ `matches`, empty if several
        /// have the username), and with this password (→ `unchanged`)? No secret in the
        /// response.
        case loginCheck = "login.check"
        /// Create (or offer to update) a Login item from a submitted form.
        case loginSave = "login.save"
        /// Open & Fill: asked by the content script on page load — returns
        /// credentials (+ submit flag) only if the app staged a pending fill
        /// for this domain moments ago.
        case fillPending = "fill.pending"
        /// → app lock state + `version`.
        case status

        // Version 2:

        /// → the item's current one-time code in `code`, for a page the item
        /// matches. Needs approval like `credentialsFill`.
        case codeFill = "code.fill"
        /// Popup: the app copies the item's one-time code. Needs approval.
        case codeCopy = "code.copy"
        /// → `icons` for `itemIDs`: website or custom icons as small PNGs. An icon
        /// still being fetched is left out; asking again a little later gets it.
        case itemIcons = "item.icons"
        /// → a new random password in `generated` following `recipe`, and its
        /// `strength`. Not stored anywhere.
        case generate = "password.generate"
        /// The app copies the password it generated last (concealed, unlike a
        /// copy made by the browser). Refused for any other text.
        case generatedCopy = "password.copy"
        /// Version 3: the page took a password the app generated, which then goes into
        /// the generator's history. Refused for any other text.
        case generatedUsed = "password.used"
        /// Brings the app to the front, also while locked, to unlock it or to show
        /// `itemID`, edit it (`action` "edit") or start a new login ("new").
        ///
        /// Version 3, only while unlocked and without coming to the front: "favorite"
        /// and "unfavorite" set the item's star; "fill" (popup's Open & Fill) needs
        /// approval and then stages the item for `url`, one of its own websites, which
        /// the extension opens. The page gets it through `fillPending`.
        case appOpen = "app.open"
        /// Locks the vault.
        case appLock = "app.lock"

        /// Any method this version doesn't know.
        case unsupported

        public init(from decoder: Decoder) throws {
            self = Method(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unsupported
        }
    }

    /// How to build a password. Anything missing or unknown gets the app's default.
    public struct Recipe: Codable, Sendable, Equatable {
        /// "smart" (has no other settings), "random", "memorable" or "pin".
        public var kind: String?
        /// Characters, words or digits, depending on `kind`.
        public var length: Int?
        public var numbers: Bool?
        public var symbols: Bool?
        /// A `PasswordGenerator.Separator` raw value.
        public var separator: String?
        public var capitalize: Bool?
        /// The page's own limit.
        public var maxLength: Int?

        public init(kind: String? = nil, length: Int? = nil, numbers: Bool? = nil, symbols: Bool? = nil,
                    separator: String? = nil, capitalize: Bool? = nil, maxLength: Int? = nil) {
            self.kind = kind
            self.length = length
            self.numbers = numbers
            self.symbols = symbols
            self.separator = separator
            self.capitalize = capitalize
            self.maxLength = maxLength
        }
    }

    public var id: UInt64
    public var method: Method
    public var url: String?
    public var itemID: String?
    public var username: String?
    public var password: String?
    public var title: String?
    /// `credentialsQuery` without a URL (the popup): include everything the popup
    /// shows about an item, in pages starting at `offset` (→ `next`).
    public var detail: Bool?
    public var offset: Int?
    /// `loginSave`: vault for a new item.
    public var vaultID: String?
    /// `loginSave`: make a new item even if one with this username exists.
    /// With neither this nor `itemID`, the app decides by username.
    public var createNew: Bool?
    public var itemIDs: [String]?
    public var recipe: Recipe?
    public var action: String?

    public init(id: UInt64, method: Method, url: String? = nil, itemID: String? = nil,
                username: String? = nil, password: String? = nil, title: String? = nil,
                detail: Bool? = nil, offset: Int? = nil, vaultID: String? = nil, createNew: Bool? = nil,
                itemIDs: [String]? = nil, recipe: Recipe? = nil, action: String? = nil) {
        self.id = id
        self.method = method
        self.url = url
        self.itemID = itemID
        self.username = username
        self.password = password
        self.title = title
        self.detail = detail
        self.offset = offset
        self.vaultID = vaultID
        self.createNew = createNew
        self.itemIDs = itemIDs
        self.recipe = recipe
        self.action = action
    }
}

public struct BrowserResponse: Codable, Sendable, Equatable {
    /// What this app speaks; returned by `status`. 1 (never sent) had only the
    /// methods up to `status`.
    public static let currentVersion = 3
    /// `error` for a method or request this version doesn't know.
    public static let unsupported = "unsupported"

    /// An item, without any secret.
    public struct Match: Codable, Sendable, Equatable {
        public var itemID: String
        public var title: String
        public var username: String
        /// It has a one-time code to fill.
        public var hasCode: Bool?
        // Popup only (`detail`):
        public var hasPassword: Bool?
        public var favorite: Bool?
        public var urls: [String]?
        /// Also in `candidates`.
        public var vaultID: String?
        /// Titles of its open Watchtower alerts, such as "Weak Password".
        public var alerts: [String]?

        public init(itemID: String, title: String, username: String, hasCode: Bool? = nil, hasPassword: Bool? = nil,
                    favorite: Bool? = nil, urls: [String]? = nil, vaultID: String? = nil) {
            self.itemID = itemID
            self.title = title
            self.username = username
            self.hasCode = hasCode
            self.hasPassword = hasPassword
            self.favorite = favorite
            self.urls = urls
            self.vaultID = vaultID
        }
    }

    public struct VaultName: Codable, Sendable, Equatable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public var id: UInt64
    public var error: String?
    public var locked: Bool?
    public var matches: [Match]?
    public var username: String?
    public var password: String?
    public var savedItemID: String?
    /// Open & Fill: also submit the form after filling.
    public var submit: Bool?
    /// `login.check`: the saved password is the one that was asked about.
    public var unchanged: Bool?
    public var version: Int?
    /// `credentialsQuery` with `detail`: the `offset` of the next page, if any.
    public var next: Int?
    /// `loginCheck`: every login saved for the site, to choose one to update.
    public var candidates: [Match]?
    /// `loginCheck` and `credentialsQuery` with `detail`: the default vault first.
    public var vaults: [VaultName]?
    /// `codeFill` only.
    public var code: String?
    public var generated: String?
    /// 0–4, as `PasswordStrength.Score`.
    public var strength: Int?
    /// Item ID → base64 PNG. Items without an icon of their own are left out.
    public var icons: [String: String]?

    public init(id: UInt64, error: String? = nil, locked: Bool? = nil, matches: [Match]? = nil,
                username: String? = nil, password: String? = nil, savedItemID: String? = nil,
                submit: Bool? = nil, unchanged: Bool? = nil, version: Int? = nil, next: Int? = nil,
                candidates: [Match]? = nil, vaults: [VaultName]? = nil, code: String? = nil,
                generated: String? = nil, strength: Int? = nil, icons: [String: String]? = nil) {
        self.id = id
        self.error = error
        self.locked = locked
        self.matches = matches
        self.username = username
        self.password = password
        self.savedItemID = savedItemID
        self.submit = submit
        self.unchanged = unchanged
        self.version = version
        self.next = next
        self.candidates = candidates
        self.vaults = vaults
        self.code = code
        self.generated = generated
        self.strength = strength
        self.icons = icons
    }
}

/// Chrome native-messaging framing: 4-byte little-endian length + JSON bytes.
public enum NativeMessageFraming {
    /// 1 MiB — Chrome's own limit for messages to the browser.
    public static let maxFrameLength = 1024 * 1024

    public enum FramingError: Error, Equatable {
        case frameTooLarge(Int)
    }

    public static func encode(_ body: Data) throws -> Data {
        guard body.count <= maxFrameLength else { throw FramingError.frameTooLarge(body.count) }
        var length = UInt32(body.count).littleEndian
        return withUnsafeBytes(of: &length) { Data($0) } + body
    }

    /// Extracts complete frames from an accumulating buffer, leaving any
    /// partial frame in place. Call again as more bytes arrive.
    public static func drainFrames(from buffer: inout Data) throws -> [Data] {
        var frames: [Data] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
            guard Int(length) <= maxFrameLength else { throw FramingError.frameTooLarge(Int(length)) }
            guard buffer.count >= 4 + Int(length) else { break }
            frames.append(buffer.subdata(in: (buffer.startIndex + 4)..<(buffer.startIndex + 4 + Int(length))))
            buffer.removeFirst(4 + Int(length))
        }
        return frames
    }

    public static func encodeMessage(_ message: BrowserWireMessage) throws -> Data {
        try encode(JSONEncoder().encode(message))
    }

    public static func decodeMessage(_ frame: Data) throws -> BrowserWireMessage {
        try JSONDecoder().decode(BrowserWireMessage.self, from: frame)
    }
}
