/*
 * Copyright 2022 The Yorkie Authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import Combine
import Connect
import Foundation
import Logging
import Semaphore
import SwiftProtobuf

/**
 * `ClientStatus` represents the status of the client.
 */
public enum ClientStatus: String {
    /**
     * Deactivated means that the client is not registered to the server.
     */
    case deactivated
    /**
     * Activated means that the client is registered to the server.
     * So, the client can sync documents with the server.
     */
    case activated
}

/**
 * `SyncMode` defines synchronization modes for the PushPullChanges API.
 */
public enum SyncMode {
    /**
     * `manual` mode indicates that changes are not automatically pushed or pulled.
     */
    case manual

    /**
     * `realtime` mode indicates that changes are automatically pushed and pulled.
     */
    case realtime

    /**
     * `realtimePushonly` mode indicates that only local changes are automatically pushed.
     *
     * The reply to a push-only request is taken as a push ack only: its client-seq
     * acknowledgement and pack metadata, never remote state and never its version vector.
     * Garbage-collecting with that vector would purge tombstones that remote changes this
     * document has not pulled yet may anchor on, leaving them unapplicable once it resumes
     * pulling.
     */
    case realtimePushOnly

    /**
     * `realtimeSyncoff` mode indicates that changes are not automatically pushed or pulled,
     * but the watch stream is kept active.
     */
    case realtimeSyncOff

    /// `polling` mode runs the sync loop without opening a watch stream.
    /// `PushPullChanges` runs at the polling interval; remote changes arrive on the next tick
    /// (latency = interval). Not suitable for collaborative editing — use `realtime` for that.
    case polling
}

/**
 * `ClientCondition` represents the condition of the client.
 */
public enum ClientCondition: String {
    /**
     * `SyncLoop` is a key of the sync loop condition.
     */
    case syncLoop = "SyncLoop"

    /**
     * `WatchLoop` is a key of the watch loop condition.
     */
    case watchLoop = "WatchLoop"
}

/**
 * `ClientOptions` are user-settable options used when defining clients.
 */
public struct ClientOptions {
    private enum DefaultClientOptions {
        static let syncLoopDuration = 50
        static let retrySyncLoopDelay = 1000 // 1000 millisecond
        static let reconnectStreamDelay = 1000 // 1000 millisecond
        static let maximumAttachmentTimeout = 5000 // millisecond
        static let watchHeartbeatInterval = 20000 // millisecond
    }

    /**
     * `key` is the client key. It is used to identify the client.
     * If not set, a random key is generated.
     *
     * The random default is a `UUID`, drawn from the system CSPRNG, and is minted per ``Client``
     * instance. Only a client whose key was generated re-issues the tickets of a document edited
     * before ``Client/attach(_:_:)``: an explicit key names an actor shared by every session that
     * passes it, so a pre-attach document keeps the initial actor there.
     *
     * That random default is minted per ``Client`` instance, so it differs on every launch.
     * **Offline persistence requires a stable key**: the server derives the actor stamped
     * into every change from the project and this key, and it also scopes the ``store``
     * keys (`apiKey/clientKey/docKey`). A new key therefore does not address the previous
     * launch's entries at all -- the restore finds nothing, the un-pushed edits are lost
     * *silently* (no `LocalChangesDropped` event: the actor-mismatch guard in
     * ``Document/restoreFromBytes(_:)`` only fires when the *same* store key is reached
     * under a different actor), and the previous namespace is orphaned with nothing to
     * reclaim it.
     *
     * An app setting ``store`` must therefore pass a key it persists itself and reuses on
     * the next launch. Make it an **opaque random value the app mints once** -- a UUID kept
     * in the Keychain, say -- scoped to the signed-in user and cleared on sign-out. Do
     * **not** derive it from a user id, a device id, an email, or anything else guessable or
     * shared:
     *
     * - The key is an identifier, not a credential. It is sent verbatim in the activate
     *   request and nothing proves the caller owns it, so a guessable key lets another
     *   client of the same project activate under the same derived actor and attribute
     *   changes to it.
     * - A key shared between users of one device gives them one store namespace, whose
     *   bytes attach restores locally before the attach RPC -- one user's un-pushed edits
     *   would surface in the next user's session ahead of any server authorization.
     */
    var key: String?

    /**
     * `apiKey` is the API key of the project. It is used to identify the project.
     * If not set, API key of the default project is used.
     */
    var apiKey: String?

    /**
     * `authTokenInjector` is a function that provides a token for the auth webhook.
     * When the webhook response status code is 401, this function is called to refresh the token.
     * The `reason` parameter is the reason from the webhook response.
     *
     * If the function throws, the client keeps the previous token, and its loops (the sync loop,
     * the Watch streams and broadcast retries) do not call the function again for a while: 1s
     * after the first failure, doubling up to 30s, jittered. A loop that got a 401 retries on its
     * own after its usual delay, or once that time is up if it is later, but waits at most 5s for
     * it, so the loops come back once the token API does. A one-shot call such as `attach`,
     * `detach`, `remove` or `sync` calls the function on every 401: it throws the function's error
     * if the function throws, and the `errUnauthenticated` it received otherwise; retrying it is
     * up to the caller. The first try of `broadcast` calls it the same way and throws the
     * function's error if it throws; otherwise `broadcast` retries as usual.
     *
     * A failure is treated as transient. When the function can tell that a refresh will never
     * succeed (for example, the token API answers that the user is signed out), the app should
     * deactivate the client to stop the retries. If the server refuses the deactivation with a 401
     * as well and the function throws again, `deactivate` still stops the client locally and
     * throws the function's error; the server reaps it after its `clientDeactivateThreshold`.
     */
    var authTokenInjector: AuthTokenInjector?

    /**
     * `syncLoopDuration` is the duration of the sync loop. After each sync loop,
     * the client waits for the duration to next sync. The default value is
     * `50`(ms).
     */
    var syncLoopDuration: Int

    /**
     * `retrySyncLoopDelay` is the delay of the retry sync loop. If the sync loop
     * fails, the client waits for the delay to retry the sync loop, or up to 5s
     * after a 401 while the token refresh backs off (see `authTokenInjector`).
     * The default value is `1000`(ms).
     */
    var retrySyncLoopDelay: Int

    /**
     * `reconnectStreamDelay` is the delay of the reconnect stream. If the stream
     * is disconnected, the client waits for the delay to reconnect the stream,
     * or up to 5s after a 401 while the token refresh backs off (see
     * `authTokenInjector`). The default value is `1000`(ms).
     */
    var reconnectStreamDelay: Int

    /**
     * `maximumAttachmentTimeout` is the latest time to wait for a initialization of attached document.
     * The default value is `5000`(ms).
     */
    var maximumAttachmentTimeout: Int

    /// The interval, in milliseconds, at which the client asks the server to send a heartbeat on
    /// an idle Watch stream. The default is `20000` (20 seconds).
    ///
    /// The server clamps the request into its own bounds (5 to 60 seconds by default) and echoes
    /// the effective value back when the stream starts; that echoed value is what arms the idle
    /// watchdog, which reconnects a stream that stays silent for several intervals. Like the other
    /// interval options, the unit is milliseconds, not seconds. Zero or a negative value opts out:
    /// the client asks for no heartbeat and the stream then has no idle watchdog. A value too large
    /// for the wire is capped rather than rejected.
    ///
    /// This needs server support (v0.7.25 or later). An older server ignores the request.
    public var watchHeartbeatInterval: Int

    private(set) var metadata: [String: String]

    /// The store that persists attached documents between sessions.
    ///
    /// When set, the client writes ``Document/toBytes()`` after every local change and
    /// restores from the store on the next attach, so changes made offline are re-pushed.
    /// Leaving it `nil` keeps the previous behaviour: nothing is persisted.
    ///
    /// You **must** also set ``key`` to an opaque random value the app mints once and
    /// reuses across launches. Both the store keys and the actor recovery is keyed by are
    /// derived from it, and the default is a fresh random key per ``Client``, so leaving it
    /// unset means every restart silently loses every un-pushed change and orphans the
    /// previous launch's entries. This cannot be defaulted correctly -- only the app knows
    /// what identity should outlive the process -- so the client warns rather than guessing.
    /// See ``key`` for why the value must not be a user id, a device id, or anything else
    /// guessable or shared between users of one device.
    public var store: DocStore?

    /// The guard that keeps two sessions from resuming the same persisted document.
    ///
    /// Consulted only when ``store`` is set. Defaults to ``NoopSessionLock``, which grants
    /// every lease — correct for a single process. Supply your own when a persistent store
    /// is shared across processes, such as an app and its extensions.
    public var sessionLock: SessionLock

    public init(key: String? = nil,
                apiKey: String? = nil,
                authTokenInjector: AuthTokenInjector? = nil,
                syncLoopDuration: Int? = nil,
                retrySyncLoopDelay: Int? = nil,
                reconnectStreamDelay: Int? = nil,
                attachTimeout: Int? = nil,
                watchHeartbeatInterval: Int? = nil,
                store: DocStore? = nil,
                sessionLock: SessionLock? = nil)
    {
        self.key = key
        self.apiKey = apiKey
        self.authTokenInjector = authTokenInjector
        self.syncLoopDuration = syncLoopDuration ?? DefaultClientOptions.syncLoopDuration
        self.retrySyncLoopDelay = retrySyncLoopDelay ?? DefaultClientOptions.retrySyncLoopDelay
        self.reconnectStreamDelay = reconnectStreamDelay ?? DefaultClientOptions.reconnectStreamDelay
        self.maximumAttachmentTimeout = attachTimeout ?? DefaultClientOptions.maximumAttachmentTimeout
        self.watchHeartbeatInterval = watchHeartbeatInterval ?? DefaultClientOptions.watchHeartbeatInterval
        self.metadata = [:]
        self.store = store
        self.sessionLock = sessionLock ?? NoopSessionLock()
    }
}

/**
 * `DefaultBroadcastOptions` is the default options for broadcast.
 */
enum DefaultBroadcastOptions {
    static let maxRetries: Int = .max
    static let initialRetryInterval: Double = 1000 // milliseconds
    static let maxBackoff: Double = 20000 // milliseconds
}

/// Percent-encodes the separator (and the escape character itself) so a namespace component
/// cannot forge one.
///
/// Without this, ``namespaceOf(_:_:_:)`` is not injective: `apiKey` and the client key are
/// taken verbatim from ``ClientOptions``, and a document key is caller-supplied, so a
/// component containing `/` could produce the same joined string as a different
/// (apiKey, clientKey, docKey) triple -- two distinct identities sharing one store namespace
/// and one session lock. Escaping `%` first keeps the encoding reversible and collision-free.
private func escapeNamespacePart(_ part: String) -> String {
    part.replacingOccurrences(of: "%", with: "%25")
        .replacingOccurrences(of: "/", with: "%2F")
}

/// Builds the `apiKey/clientKey/docKey` identity namespace used for both the store key and
/// the single-active-session lock name.
///
/// Each component is escaped via ``escapeNamespacePart(_:)``, so the mapping from identity to
/// namespace is one-to-one: distinct identities can never address the same persisted envelope
/// or block each other's session lock.
private func namespaceOf(_ apiKey: String, _ clientKey: String, _ docKey: String) -> String {
    "\(escapeNamespacePart(apiKey))/\(escapeNamespacePart(clientKey))/\(escapeNamespacePart(docKey))"
}

/**
 * `Client` is a normal client that can communicate with the server.
 * It has documents and sends changes of the documents in local
 * to the server to synchronize with other replicas in remote.
 */
@MainActor
public class Client {
    private(set) var attachmentMap = [String: Any]() // Stores Attachment<Document> and Attachment<Channel>
    /// Every attachment this client created and has not torn down yet, with the key it was
    /// attached under.
    ///
    /// `attachmentMap` keeps at most one attachment per key, so an attach that takes a key
    /// another attachment already holds drops the old one out of it; teardown still has to reach
    /// that one, or its watch stream outlives the client. Entries are added where `attachmentMap`
    /// is written and removed by `detachInternal`.
    private var liveAttachments = [ObjectIdentifier: (key: String, attachment: AnyObject)]()
    /// The stable actor stamped into this client's document changes.
    ///
    /// Supplied by the server on activate and derived from the project and client key, so it
    /// survives across sessions where the session id does not. Falls back to the session id
    /// when the server does not send one, which is how an older server behaves.
    private var actorID: ActorID?
    /// The project API key, used to scope the session lease name.
    private let apiKey: String
    /// The store that persists attached documents, when offline persistence is enabled.
    private let store: DocStore?
    /// The guard that keeps two sessions from resuming the same persisted document.
    private let sessionLock: SessionLock
    /// The in-flight persist for each store key, so writes for one document stay ordered.
    private var persistTasks = [String: Task<Void, Never>]()
    /// What the append-or-compact decision is made from, per store key.
    private var persistStates = [String: DocumentPersistState]()

    /// Keys with an in-flight attach.
    ///
    /// `attachmentMap` is only populated once the attach round trip resolves, so this
    /// set is what rejects a concurrent duplicate attach of the same key.
    private var attachingDocs = Set<String>()
    /// Keys whose cleanup detach of an unregistered attachment is still in flight, including one
    /// the attach stopped waiting for after its timeout. An attach of such a key is refused until
    /// the detach settles: landing after a fresh attach, it would detach that one.
    private var orphanDetachingDocs = Set<String>()
    /// Bound on the best-effort detach of an attachment the client never registered.
    var orphanDetachTimeout: TimeInterval = 5

    /// Whether the client key was generated for this instance rather than passed in
    /// (`ClientOptions.key == nil`), which makes the actor derived from it this client's alone.
    ///
    /// The generated key is a `UUID`, which draws from the system CSPRNG, so unlike yorkie-js-sdk
    /// (where `uuid()` can fall back to `Math.random`) there is no weak-randomness case to refuse
    /// here. See ``claimReissue(_:docKey:)``.
    private let keyGenerated: Bool
    /// Maps a document key to the actor this client last minted tickets under there. See
    /// ``claimReissue(_:docKey:)``.
    private var reissueClaims = [String: ActorID]()
    private var conditions: [ClientCondition: Bool] = [
        ClientCondition.syncLoop: false,
        ClientCondition.watchLoop: false
    ]

    private let syncLoopDuration: Int
    private let reconnectStreamDelay: Int
    private let retrySyncLoopDelay: Int
    private let maximumAttachmentTimeout: Int
    /// The heartbeat interval each Watch request asks for, converted once from the option.
    let watchHeartbeatIntervalMs: Int64
    /// The clock the Watch idle watchdogs run on. Tests substitute a fake one.
    var watchIdleClock = WatchIdleClock.system
    private let channelHeartbeatInterval: TimeInterval = 5.0 // 5 seconds
    private let defaultPollingInterval: TimeInterval = 3.0 // 3 seconds

    private var yorkieService: YorkieService
    private var authTokenInjector: AuthTokenInjector?
    private var authHeader: AuthHeader
    /// Token refresh backoff state, see ``refreshAuthToken(reason:inRetryLoop:)``.
    var authRefresh = AuthRefreshState()
    /// The clock the token refresh backoff runs on (ms). Tests substitute a fake one.
    var authRefreshNow: @MainActor () -> Int64 = { WatchIdleWatchdog.monotonicNowMs() }
    /// Numbers the sync loops, so a deactivate followed by an activate cannot leave two running;
    /// see ``runSyncLoop()``.
    private var syncLoopGeneration = 0
    /// Counts teardowns, so work started under one session can tell that the client was torn
    /// down underneath it. See ``captureSession()``.
    private var sessionGeneration = 0
    private var semaphoresForInitialzation = [String: DispatchSemaphore]()
    /// Serialises every sync pass, and is the barrier ``resync(_:discardLocalChanges:initialPresence:)``
    /// holds across its recovery.
    let syncSemaphore = AsyncSemaphore(value: 1)
    private var channelHeartbeatTimer: Timer?

    // Public variables.
    public private(set) var id: ActorID?
    public nonisolated let key: String
    public var isActive: Bool { self.status == .activated }
    public private(set) var status: ClientStatus = .deactivated

    private(set) var metadata: [String: String]

    // MARK: - Helper methods for typed attachments

    func getDocumentAttachment(_ key: String) -> Attachment<Document>? {
        return self.attachmentMap[key] as? Attachment<Document>
    }

    private func getChannelAttachment(_ key: String) -> Attachment<Channel>? {
        return self.attachmentMap[key] as? Attachment<Channel>
    }

    /// Returns the stable actor this client stamps into document changes.
    ///
    /// Supplied by the server on activate and derived from the project and client key, so it
    /// is stable across sessions where ``id`` is not. Returns `nil` before activation, and the
    /// session id when the server does not supply one.
    ///
    /// - Returns: The stable actor, or `nil` when the client is not activated.
    public func getActorID() -> ActorID? {
        self.actorID
    }

    /**
     * `has` checks whether the given resource is attached to this client or not.
     */
    public func has(_ key: String) -> Bool {
        return self.attachmentMap[key] != nil
    }

    /**
     * @param rpcAddr - the address of the RPC server.
     * @param opts - the options of the client.
     */
    public init(
        _ urlString: String,
        _ options: ClientOptions = ClientOptions(),
        isMockingEnabled: Bool = false
    ) {
        self.key = options.key ?? UUID().uuidString
        // A generated key names an actor this client alone can reach, which is what the
        // pre-attach re-issue rests on; an explicit one is shared by every session that passes it.
        self.keyGenerated = options.key == nil
        self.syncLoopDuration = options.syncLoopDuration
        self.retrySyncLoopDelay = options.retrySyncLoopDelay
        self.reconnectStreamDelay = options.reconnectStreamDelay
        self.maximumAttachmentTimeout = options.maximumAttachmentTimeout
        self.watchHeartbeatIntervalMs = Self.toHeartbeatIntervalMs(options.watchHeartbeatInterval)

        let protocolClient = ProtocolClient(httpClient: URLSessionHTTPClient(),
                                            config: ProtocolClientConfig(host: urlString,
                                                                         networkProtocol: .connect,
                                                                         codec: ProtoCodec()))

        self.yorkieService = YorkieService(rpcClient: YorkieServiceClient(client: protocolClient), isMockingEnabled: isMockingEnabled)
        self.authTokenInjector = options.authTokenInjector
        self.authHeader = AuthHeader(apiKey: options.apiKey, token: "")
        self.metadata = options.metadata
        self.store = options.store
        self.sessionLock = options.sessionLock
        self.apiKey = options.apiKey ?? ""

        // NOTE(yorkie-js-sdk#1402): a store with no caller-supplied key cannot survive a
        // restart, by construction. `self.key` just defaulted to a fresh UUID when
        // `options.key` was nil, and that key scopes both the store keys (``storeKey(_:)``)
        // and the actor the server derives -- so the next launch addresses a namespace of
        // its own: it restores nothing and orphans what this one persists, silently, since
        // the actor-mismatch guard in ``Document/restoreFromBytes(_:)`` only fires when the
        // *same* store key is reached under a different actor. Neither option is wrong
        // alone, so warn where they meet rather than deeper in the restore path, where the
        // report would read as an unexplained actor mismatch.
        if self.store != nil, options.key == nil {
            Logger.warning(
                "[PS] c:\"\(self.key)\" offline persistence needs a stable clientKey: `store` is set but " +
                    "`key` is not, so a random one was generated for this instance. The next launch " +
                    "addresses a different namespace, silently restoring nothing and stranding what this " +
                    "one persists. Pass `key` as an opaque random value your app mints once and persists " +
                    "across launches -- not a user id, an email, or a device id."
            )
        }
    }

    /**
     * @param url - the url of the RPC server.
     * @param opts - the options of the client.
     */
    convenience init?(_ url: URL, _ options: ClientOptions = ClientOptions()) {
        self.init(url.absoluteString, options)
    }

    /**
     * `ativate` activates this client. That is, it register itself to the server
     * and receives a unique ID from the server. The given ID is used to
     * distinguish different clients.
     */
    public func activate() async throws {
        guard self.isActive == false else {
            return
        }

        if let authTokenInjector {
            let token = try await authTokenInjector.getToken(reason: nil)
            self.authHeader.updateToken(token)
            self.authRefresh.tokenSetByActivation()
        }

        do {
            let activateRequest = ActivateClientRequest.with {
                $0.clientKey = self.key
                $0.metadata = self.metadata
            }

            let activateResponse = await self.yorkieService.activateClient(
                request: activateRequest,
                headers: self.authHeader.makeHeader(self.key)
            )

            guard activateResponse.error == nil, let message = activateResponse.message else {
                throw self.handleErrorResponse(activateResponse.error, defaultMessage: "Unknown activate error")
            }

            self.id = message.clientID
            // The server's stable actor, derived from the project and client key. An older
            // server leaves it empty, in which case the session id remains the actor.
            // Adopted only when it is a usable ActorID. Every ticket and change id encodes the
            // actor through `String.toData`, which yields nil for anything that is not an
            // even-length hex string and is then written as an empty actor with no error --
            // collapsing tie-breaks and keying the version vector on "". Falling back to the
            // session id keeps a server that sends something unexpected from silently
            // corrupting every change this client makes.
            if message.actorID.isEmpty || message.actorID.toData == nil {
                if message.actorID.isEmpty == false {
                    Logger.warning("[AC] c:\"\(self.key)\" server sent an unusable actor id; using the session id")
                }
                self.actorID = message.clientID
            } else {
                self.actorID = message.actorID
            }

            self.status = .activated
            await self.runSyncLoop()

            Logger.debug("Client(\(self.key)) activated")
        } catch {
            Logger.error("Failed to request activate client(\(self.key)).")
            try await self.handleConnectError(error)
            throw error
        }
    }

    /**
     * `deactivate` deactivates this client.
     */
    public func deactivate() async throws {
        guard self.status == .activated, let clientID = self.id else {
            return
        }
        // The request and the lease releases suspend. If the client was torn down meanwhile, and
        // perhaps activated again, this call has nothing left to end: the newer session is not
        // its to tear down.
        let ownsSession = self.captureSession()

        do {
            let deactivateRequest = DeactivateClientRequest.with { $0.clientID = clientID }

            let deactivateResponse = await self.yorkieService.deactivateClient(request: deactivateRequest,
                                                                               headers: self.authHeader.makeHeader(self.key))

            guard deactivateResponse.error == nil else {
                throw self.handleErrorResponse(deactivateResponse.error, defaultMessage: "Unknown deactivate error")
            }

            // Before `deactivateInternal`, which drops the attachments this reads. Held
            // leases must not outlive the client: with a cross-process ``SessionLock`` a
            // leaked lease locks the document key out of every later activate for the
            // lifetime of the process. The stored copies stay, so a later session can resume
            // the changes they carry.
            await self.releaseAllSessions(ownsSession: ownsSession)
            guard ownsSession() else {
                return
            }
            try self.deactivateInternal()

            Logger.info("Client(\(self.key) deactivated.")
        } catch {
            Logger.error("Failed to request deactivate client(\(self.key)).")

            // NOTE(chacha912): The app deactivates to stop the retries when the token can no
            // longer be refreshed, and the auth webhook may refuse `DeactivateClient` too. Stop
            // locally then, or the loops would keep resending the refused token with nothing left
            // to stop them.
            if let connectError = error as? ConnectError,
               YorkieError.Code(rawValue: errorCodeOf(error: connectError)) == .errUnauthenticated,
               self.authTokenInjector != nil
            {
                do {
                    try await self.refreshAuthToken(reason: errorMetadataOf(error: connectError)["reason"], inRetryLoop: false)
                } catch let refreshError {
                    await self.releaseAllSessions(ownsSession: ownsSession)
                    if ownsSession() {
                        do {
                            try self.deactivateInternal()
                        } catch {
                            Logger.error("Failed deactivateInternal for client (\(self.key)) with error: \(error)")
                        }
                    }
                    throw refreshError
                }
                throw error
            }

            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }

    /**
     *   `attach` attaches the given document to this client. It tells the server that
     *   the client will synchronize the given document.
     *
     *   - Parameter documentPollInterval: The poll interval in **seconds** (iOS `TimeInterval`),
     *     used only when `syncMode` is `.polling`. Unlike the JS SDK's millisecond `documentPollInterval`
     *     (default 3000), this is seconds (default `3.0`). Must be greater than 0.
     */
    @discardableResult
    public func attach(_ doc: Document,
                       _ initialPresence: PresenceData = [:],
                       _ syncMode: SyncMode = .realtime,
                       _ schema: String = "",
                       initialRoot: [String: JSONValuable?]? = nil,
                       documentPollInterval: TimeInterval? = nil,
                       disableGC: Bool = false,
                       disablePresence: Bool? = nil) async throws -> Document
    {
        try await self.attachInternal(doc,
                                      presence: .values(initialPresence),
                                      syncMode: syncMode,
                                      schema: schema,
                                      initialRoot: initialRoot,
                                      documentPollInterval: documentPollInterval,
                                      disableGC: disableGC,
                                      disablePresence: disablePresence)
    }

    /// The attach behind ``attach(_:_:_:_:initialRoot:documentPollInterval:disableGC:disablePresence:)``,
    /// taking the initial presence either as values or already encoded.
    ///
    /// The encoded form exists for ``resync(_:discardLocalChanges:initialPresence:)``, which
    /// re-attaches with the presence the document already holds.
    func attachInternal(_ doc: Document,
                        presence initialPresence: InitialPresence,
                        syncMode: SyncMode,
                        schema: String = "",
                        initialRoot: [String: JSONValuable?]? = nil,
                        documentPollInterval: TimeInterval? = nil,
                        disableGC: Bool = false,
                        disablePresence: Bool? = nil) async throws -> Document
    {
        // 01. Check if the client is ready to attach documents.
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard doc.status == .detached else {
            throw YorkieError(code: .errNotDetached, message: "\(self.key) is not detached.")
        }

        // Reject a duplicate attach of the same key on this client. Without this guard
        // the request reaches the server, which reports the already-attached key as a
        // misleading `ErrClientNotFound`; `handleConnectError` then escalates that into
        // deactivating the whole client. `attachmentMap` covers the resolved case and
        // `attachingDocs` covers a concurrent in-flight attach.
        guard self.attachmentMap[doc.getKey()] == nil, !self.isAttachInFlight(doc.getKey()) else {
            throw YorkieError(code: .errAlreadyAttached, message: "\(doc.getKey()) is already attached.")
        }

        // Marked in flight here, before the first suspension point, so a concurrent attach of
        // the same key is rejected by the guard above. Marking it later would leave the whole
        // offline-resume preamble — which really suspends on `sessionLock.acquire` and
        // `store.load` — as a window in which a second call sees both containers still empty,
        // passes the guard, and reaches the server, where the duplicate surfaces as a
        // misleading `ErrClientNotFound` that deactivates the entire client. Cleared however
        // this attach ends.
        self.attachingDocs.insert(doc.getKey())
        defer { self.attachingDocs.remove(doc.getKey()) }

        // Captured before the first suspension point: this attach belongs to the session in which
        // it was requested, even if the client is deactivated and activated again before it ends.
        let ownsSession = self.captureSession()
        // Set when the attach is abandoned because the session went away, so the `catch` below
        // knows the throw is not a connection error.
        var abandoned = false
        func assertSession() throws {
            guard ownsSession() else {
                abandoned = true
                throw YorkieError(code: .errClientNotActivated,
                                  message: "\(self.key) lost its session while attaching \(doc.getKey())")
            }
        }

        if let interval = documentPollInterval, interval <= 0 {
            throw YorkieError(code: .errInvalidArgument, message: "documentPollInterval must be greater than 0")
        }
        let pollIntervalPinned = documentPollInterval != nil
        let pollInterval = self.resolvePollInterval(documentPollInterval, syncMode)

        // Before the first suspension point below: a document edited before this attach re-issues the
        // tickets it minted under the initial actor to this client's actor (yorkie-js-sdk#1449). The
        // store restore (which repopulates the root, change id and pending changes under their
        // persisted actor) runs after this, in `prepareOfflineResume`.
        try self.stampActor(of: doc, actor: self.actorID ?? clientID)

        // Resolve the effective presence-disabled state at attach time. The
        // explicit option wins; absent that, the Document's seeded value (from
        // construction or a prior attach response on this instance) is used. The
        // server is authoritative — the attach response overwrites this with the
        // fixated value — so this purely controls whether to push the initial
        // presence and what to send on the request.
        let resolvedDisablePresence = disablePresence ?? doc.isPresenceDisabled()

        var attachRequest = AttachDocumentRequest()
        attachRequest.clientID = clientID
        // Offline persistence preamble: take the session lease and restore any stored copy,
        // both before the change pack is built below.
        let resume = try await self.prepareOfflineResume(for: doc)
        var pendingSessionLockHandle = resume.handle
        // The attachment this attempt registers, for the rollback: the key may hold another
        // resource by the time a later step fails.
        var createdAttachment: Attachment<Document>?
        // What the server registered for this attach, known once its response arrived. If the
        // attach then fails, nothing on the client will ever detach it (see the catch).
        var serverAttachment: (documentID: String, serverSeq: Int64)?
        let didRestore = resume.didRestore
        let canPersist = resume.canPersist

        // Seeded after the restore, and skipped when one happened: a restore brings the
        // presence map back with it, so setting the initial presence here would append a
        // spurious local change on every resume. Seeding it before the restore would be
        // worse still — the restore overwrites the map and the change is silently lost.
        if !resolvedDisablePresence, !didRestore {
            try await self.seedInitialPresence(doc, initialPresence, lease: pendingSessionLockHandle)
        }

        // Built AFTER any restore, so the change pack carries the un-acknowledged local
        // changes the restore brought back. Building it first would push an empty pack and
        // silently strand everything the previous session left unsynced.
        attachRequest.schemaKey = schema
        attachRequest.disableGc = disableGC
        attachRequest.disablePresence = resolvedDisablePresence
        do {
            // The offline-resume preamble above suspends, so the session may already be gone.
            try assertSession()
            let docKey = doc.getKey()
            let semaphore = DispatchSemaphore(value: 0)

            self.semaphoresForInitialzation[docKey] = semaphore

            // A restored queue can still hold presence patches, and this attach is the request they
            // ride out on, so it needs the presence-base fallback as much as a sync does.
            // When the server still holds an attachment of this key for THIS client (an earlier
            // attach reached it and its response never made it back), that one is released and the
            // attach sent once more.
            var attachResponse = await self.sendAttachReleasingStale(&attachRequest, for: doc,
                                                                     clientID: clientID, ownsSession: ownsSession)

            // A restored document whose epoch the server has since compacted past cannot be
            // resumed: the un-acknowledged changes it carries are anchored to a state the
            // server no longer has. Re-anchor from scratch and retry once as a fresh attach,
            // surfacing the discarded changes so the app can decide what to do about them.
            var resumed = didRestore
            // Gated on the store, not on whether a restore happened, matching upstream. A
            // Document instance reused across attaches keeps the epoch it learned last time,
            // so it can present a stale one with nothing restored; a store-backed client
            // should re-anchor from that too rather than surfacing the rejection. Clients
            // without a store keep today's app-driven epoch-mismatch behaviour.
            if self.store != nil, self.isEpochMismatch(attachResponse.error) {
                // The recovery resets the document and drops its stored copy, so it runs only
                // for the session this attach was made in.
                try assertSession()
                attachResponse = try await self.retryAttachAfterReanchor(doc: doc,
                                                                         request: &attachRequest,
                                                                         initialPresence: initialPresence,
                                                                         disablePresence: resolvedDisablePresence,
                                                                         ownsSession: ownsSession)
                // The retry is a fresh attach, so the purge guard below has nothing persisted
                // left to compare against.
                resumed = false
            }

            guard attachResponse.error == nil, let message = attachResponse.message else {
                throw self.handleErrorResponse(attachResponse.error, defaultMessage: "Unknown attach error")
            }

            serverAttachment = (message.documentID, message.changePack.checkpoint.serverSeq)

            // The client may have been torn down while the round trip was in flight. Registering
            // the attachment now would put it -- and the watch stream opened below -- on a
            // deactivated client, where nothing will ever detach it. The same holds if the client
            // was activated again meanwhile: this attach was made under the previous client id, so
            // the server never associated it with the live session.
            try assertSession()

            try await self.applyAttachResponse(message, to: doc, seed: .init(initialPresence, resolvedDisablePresence, resumed), disableGC: disableGC, ownsSession: ownsSession)
            // Dropping a resumed copy's purged state can suspend on the store, and a teardown that
            // finishes meanwhile must not find this attachment registered after it.
            try assertSession()

            let attachment = Attachment<Document>(resource: doc,
                                                  resourceID: message.documentID,
                                                  syncMode: syncMode,
                                                  changeEventReceived: false,
                                                  pollInterval: pollInterval,
                                                  pollIntervalPinned: pollIntervalPinned,
                                                  disableGC: disableGC,
                                                  disablePresence: message.disablePresence)
            self.setAttachment(attachment, for: doc.getKey())
            createdAttachment = attachment
            self.installOfflinePersistence(on: attachment, doc: doc, lease: pendingSessionLockHandle, persist: canPersist)
            // Ownership of the lease has moved to the attachment, which releases it on
            // detach. Cleared so the failure path below cannot release it a second time.
            pendingSessionLockHandle = nil
            // Status subscribers can deactivate the client. Make the attachment visible to
            // teardown before notifying them.
            doc.applyStatus(.attached)
            try assertSession()

            // Polling mode opens no watch stream; the timer-driven sync loop drives pushpull
            // via needRealtimeSync. Skip waitForInitialization too — no stream to wait for.
            if syncMode != .manual && syncMode != .polling {
                try self.runWatchLoop(docKey)
                try await self.waitForInitialization(semaphore, docKey)
            }
            try assertSession()

            Logger.info("[AD] c:\"\(self.key))\" attaches d:\"\(doc.getKey())\"")

            self.semaphoresForInitialzation.removeValue(forKey: docKey)

            try self.seedInitialRoot(doc, initialRoot)

            serverAttachment = nil
            return doc
        } catch var error {
            // A teardown during the attach can surface as some other error first -- the
            // initialization wait it woke, or a request it cut off. Report it as the abandoned
            // attach it is, without connection recovery.
            if !abandoned, !ownsSession() {
                abandoned = true
                error = YorkieError(code: .errClientNotActivated,
                                    message: "\(self.key) lost its session while attaching \(doc.getKey())")
            }
            // Roll back whatever this attach had already set up. The setup after the RPC can
            // still throw -- the watch loop, the initialization wait timing out, the
            // initialRoot update -- and by then the attachment owns the lease and the document
            // is persisting. Leaving that in place behind a thrown attach would hold the lease
            // for the process lifetime and keep writing for a document the caller believes is
            // not attached.
            await self.rollBackFailedAttach(doc, attachment: createdAttachment)
            // The server registered this attach but the client does not hold it, and nothing will
            // ever detach it: every later attach of the key by this client would be refused. Sent
            // while the key is still marked in flight, so no attach of it can interleave.
            await self.releaseOrphanedAttachment(serverAttachment, docKey: doc.getKey(), clientID: clientID, ownsSession: ownsSession)
            // Only reached when no attachment took ownership of it.
            await pendingSessionLockHandle?.release()
            Logger.error("Failed to request attach document(\(self.key)).", error: error)
            // An abandoned attach is a local lifecycle cancellation, not a server error requiring
            // connection recovery.
            if !abandoned {
                try await self.handleConnectError(error, ownsSession: ownsSession)
            }
            throw error
        }
    }

    /// What `applyAttachResponse` needs to seed the presence again: the initial presence, whether the
    /// request asked for presence to be off, and whether the document was restored from a store.
    struct AttachPresenceSeed {
        let initialPresence: InitialPresence
        let requestedDisable: Bool
        let resumed: Bool

        init(_ initialPresence: InitialPresence, _ requestedDisable: Bool, _ resumed: Bool) {
            self.initialPresence = initialPresence
            self.requestedDisable = requestedDisable
            self.resumed = resumed
        }
    }

    /// Applies a successful attach response to `doc`: the server's size limit and schema, the GC
    /// and presence settings it fixated, and its change pack.
    ///
    /// - Parameters:
    ///   - message: The attach response.
    ///   - doc: The document being attached.
    ///   - disableGC: Whether the attach opted out of GC.
    ///   - seed: The initial presence to put again if the response leaves the document without its
    ///     own presence, whether the request disabled presence, and whether the attach resumes a
    ///     restored copy (whose purged state is dropped first, and which is not seeded again unless
    ///     it was purged).
    ///   - ownsSession: Whether the attach's session is still current, checked after the purge
    ///     path suspends.
    /// - Throws: `errDocumentRemoved` when the change pack removed the document, and
    ///   `errClientNotActivated` when the session was lost while the purge path suspended.
    ///
    /// Internal, not private, so a unit test can feed it a hand-built attach response.
    func applyAttachResponse(_ message: Yorkie_V1_AttachDocumentResponse,
                             to doc: Document,
                             seed: AttachPresenceSeed,
                             disableGC: Bool,
                             ownsSession: @MainActor () -> Bool) async throws
    {
        let maxSizePerDocument = message.maxSizePerDocument
        if maxSizePerDocument > 0 {
            doc.setMaxSizePerDocument(Int(maxSizePerDocument))
        }

        if !message.schemaRules.isEmpty {
            doc.setSchemaRules(Converter.fromSchemaRules(message.schemaRules))
        }

        // Record the opt-out decision before applying the attach response so the
        // first applyChangePack already routes remote changes through the
        // lamport-only sync path.
        doc.setDisableGC(disableGC)
        // Align the document's presence gating to the server-fixated value
        // before applying the pack, so any subsequent update sees it settled.
        doc.setDisablePresence(message.disablePresence)

        let pack = try Converter.fromChangePack(message.changePack)

        var purged = false
        if seed.resumed {
            purged = try await self.dropPurgedOfflineState(doc: doc,
                                                           pack: pack,
                                                           documentID: message.documentID,
                                                           disableGC: disableGC,
                                                           disablePresence: message.disablePresence,
                                                           ownsSession: ownsSession)
        }

        try doc.applyChangePack(pack)
        // Record the server-assigned document id so the next persisted envelope carries it
        // for the purge guard on a later restore.
        doc.setDocID(message.documentID)

        // A key this client attached and detached before comes back with that session's own-actor
        // history: its detach cleared the presence, and the attach response carries that Clear
        // without the seed Put (the seed is already acknowledged by the same response). Applying
        // it removes our own presence, and dropping the acknowledged seed leaves nothing to put it
        // back. Seed it again as a local change that the next sync pushes.
        //
        // A restored document is left alone, as the first seed leaves it: the restore brought its
        // presence back with it, and a re-put would add a spurious local change on every resume.
        // One that was purged or re-anchored lost its state, presence included, so it is seeded.
        let seedOwed = !seed.resumed || purged
        if seedOwed, !seed.requestedDisable, !message.disablePresence, !doc.isPresenceDisabled(),
           let actorID = doc.actorID, !doc.hasPresence(actorID)
        {
            // Best effort: the server has registered the attach, so a failure here must not fail it.
            do {
                try await self.seedInitialPresence(doc, seed.initialPresence, lease: nil)
            } catch {
                Logger.warning("[AD] c:\"\(self.key)\" d:\"\(doc.getKey())\" could not seed presence after the attach response: \(error)")
            }
        }

        if doc.status == .removed {
            throw YorkieError(code: .errDocumentRemoved, message: "\(doc) is removed.")
        }
    }

    /**
     * `detach` detaches the given document from this client. It tells the
     * server that this client will no longer synchronize the given document.
     *
     * To collect garbage things like CRDT tombstones left on the document, all
     * the changes should be applied to other replicas before GC time. For this,
     * if the document is no longer used by this client, it should be detached.
     */
    @discardableResult
    public func detach(_ doc: Document) async throws -> Document {
        try await self.detachDocument(doc, skipPresenceClear: false)
        return doc
    }

    /// The detach behind ``detach(_:)``.
    ///
    /// - Parameters:
    ///   - doc: The document to detach.
    ///   - skipPresenceClear: Suppresses the presence-clear change a detach normally mints. For
    ///     ``resync(_:discardLocalChanges:initialPresence:)``, whose premise is that this client
    ///     may mint no further change. The server drops the client's presence on detach regardless.
    /// - Returns: `true` when this call detached the document, `false` when a teardown or another
    ///   attachment of the key took it over while the request was in flight. A `false` detach
    ///   touched nothing, so a caller that goes on to act on the document must not.
    @discardableResult
    func detachDocument(_ doc: Document, skipPresenceClear: Bool) async throws -> Bool {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard let attachment = getDocumentAttachment(doc.getKey()) else {
            throw YorkieError(code: .errNotAttached, message: "\(doc.getKey()) is not attached when \(#function).")
        }

        // The clear is a courtesy to the other peers, not part of the detach contract, so it is
        // skipped rather than failing the detach when the document cannot mint it.
        if !skipPresenceClear, doc.isMintable {
            try doc.update { _, presence in
                presence.clear()
            }
        }

        var detachDocumentRequest = DetachDocumentRequest()
        detachDocumentRequest.clientID = clientID
        detachDocumentRequest.documentID = attachment.resourceID

        // Captured with the client id the request carries, so a late `errClientNotFound` cannot
        // deactivate a session that replaced this one, and a late response cannot touch a document
        // that teardown already detached.
        let ownsSession = self.captureSession()
        let ownsAttachment = { @MainActor [weak self] () -> Bool in
            ownsSession() && (self?.attachmentMap[doc.getKey()] as AnyObject?) === attachment
        }

        do {
            let detachDocumentResponse = await self.pushWithPresenceBase(doc,
                                                                         build: { Converter.toChangePack(pack: doc.createChangePack()) },
                                                                         send: { pack in
                                                                             detachDocumentRequest.changePack = pack
                                                                             return await self.yorkieService.detachDocument(request: detachDocumentRequest,
                                                                                                                            headers: self.authHeader.makeHeader(doc.getKey()))
                                                                         })

            guard detachDocumentResponse.error == nil, let message = detachDocumentResponse.message else {
                throw self.handleErrorResponse(detachDocumentResponse.error, defaultMessage: "Unknown detach error")
            }

            guard ownsAttachment() else {
                return false
            }
            let pack = try Converter.fromChangePack(message.changePack)

            try doc.applyChangePack(pack)

            if doc.status != .removed {
                doc.applyStatus(.detached)
            }

            let releasedAttachment = self.getDocumentAttachment(doc.getKey())
            try self.detachInternal(doc.getKey())
            await self.releasePersistence(for: doc, attachment: releasedAttachment)

            Logger.info("[DD] c:\"\(self.key)\" detaches d:\"\(doc.getKey())\"")

            return true
        } catch {
            guard ownsAttachment() else {
                return false
            }
            Logger.error("Failed to request detach document(\(self.key)).", error: error)
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }

    /**
     * `remove` mrevoes the given document.
     */
    @discardableResult
    public func remove(_ doc: Document) async throws -> Document {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard let attachment = getDocumentAttachment(doc.getKey()) else {
            throw YorkieError(code: .errNotAttached, message: "\(doc.getKey()) is not attached when \(#function).")
        }

        var removeDocumentRequest = RemoveDocumentRequest()
        removeDocumentRequest.clientID = clientID
        removeDocumentRequest.documentID = attachment.resourceID

        let ownsSession = self.captureSession()
        let ownsAttachment = { @MainActor [weak self] () -> Bool in
            ownsSession() && (self?.attachmentMap[doc.getKey()] as AnyObject?) === attachment
        }

        do {
            let removeDocumentResponse = await self.pushWithPresenceBase(doc,
                                                                         build: { Converter.toChangePack(pack: doc.createChangePack(true)) },
                                                                         send: { pack in
                                                                             removeDocumentRequest.changePack = pack
                                                                             return await self.yorkieService.removeDocument(request: removeDocumentRequest,
                                                                                                                            headers: self.authHeader.makeHeader(doc.getKey()))
                                                                         })

            guard removeDocumentResponse.error == nil, let message = removeDocumentResponse.message else {
                throw self.handleErrorResponse(removeDocumentResponse.error, defaultMessage: "Unknown remove error")
            }

            // A late remove response must not touch a document teardown already detached, or one
            // attached again since.
            guard ownsAttachment() else {
                return doc
            }

            let pack = try Converter.fromChangePack(message.changePack)
            try doc.applyChangePack(pack)

            // Captured before `detachInternal`, which clears `attachmentMap` itself — looking
            // it up afterwards yields nil and the session lease is never released.
            let releasedAttachment = self.getDocumentAttachment(doc.getKey())
            try self.detachInternal(doc.getKey())
            await self.releasePersistence(for: doc, attachment: releasedAttachment)

            Logger.info("[DD] c:\"\(self.key)\" removed d:\"\(doc.getKey())\"")

            return doc
        } catch {
            Logger.error("Failed to request remove document(\(self.key)).", error: error)
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }

    /**
     * `getCondition` returns the condition of this client.
     */
    public func getCondition(_ condition: ClientCondition) -> Bool {
        return self.conditions[condition] ?? false
    }

    /**
     * `setCondition` set the condition of this client.
     */
    public func setCondition(_ condition: ClientCondition, value: Bool) {
        self.conditions[condition] = value
    }

    /**
     * `broadcast` broadcasts the given payload to the given topic over the channel
     * identified by the given key.
     */
    public func broadcast(_ channelKey: String, topic: String, payload: Payload, options: BroadcastOptions?) async throws {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard self.getChannelAttachment(channelKey) != nil else {
            throw YorkieError(code: .errNotAttached, message: "\(channelKey) is not attached when \(#function).")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID: \(String(describing: self.id))")
        }

        guard let payloadData = try? payload.toJSONData() else {
            throw YorkieError(code: .errInvalidArgument, message: "payload is not serializable")
        }

        let maxRetries = options?.maxRetries ?? DefaultBroadcastOptions.maxRetries

        var request = BroadcastRequest()
        request.clientID = clientID
        request.channelKey = channelKey
        request.topic = topic
        request.payload = payloadData

        try await self.broadcast(channelKey: channelKey, request: request, maxRetries: maxRetries)
    }

    /**
     * `changeSyncMode` changes the synchronization mode of the given document.
     */
    @discardableResult
    public func changeSyncMode(_ doc: Document, _ syncMode: SyncMode) throws -> Document {
        let docKey = doc.getKey()

        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(docKey) is not active")
        }

        guard let docAttachment = getDocumentAttachment(docKey) else {
            throw YorkieError(code: .errNotAttached, message: "Can't find attachment by docKey! [\(docKey)]")
        }

        let prevSyncMode = docAttachment.syncMode
        if prevSyncMode == syncMode {
            return doc
        }

        // Set the mode first so an in-flight stream-disconnect callback observes
        // the new (stream-less) mode and does not reschedule a reconnect.
        docAttachment.syncMode = syncMode

        // Tear down stream when leaving a stream-using mode.
        if syncMode == .manual || syncMode == .polling {
            try self.stopWatchLoop(docKey, with: docAttachment)
        }

        if syncMode == .realtime {
            // NOTE(hackerwins): In non-pushpull mode, the client does not receive change events
            // from the server. Therefore, we need to set `changeEventReceived` to true
            // to sync the local and remote changes. This has limitations in that unnecessary
            // syncs occur if the client and server do not have any changes.
            docAttachment.changeEventReceived = true
        }

        // Recompute interval default if the user did not pin it.
        if !docAttachment.pollIntervalPinned {
            docAttachment.pollInterval = (syncMode == .polling) ? self.defaultPollingInterval : 0
        }

        // Start watch stream when entering a stream-using mode from a stream-less one.
        if (prevSyncMode == .manual || prevSyncMode == .polling)
            && syncMode != .manual && syncMode != .polling
        {
            // runWatchLoop already resets the attachment's `cancelled` flag, no extra reset needed.
            try self.runWatchLoop(docKey)
        }

        return doc
    }

    /**
     * `sync` pushes local changes of the attached documents to the server and
     * receives changes of the remote replica from the server then apply them to
     * local documents.
     */
    @discardableResult
    public func sync(_ doc: Document? = nil) async throws -> [Document] {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        var attachment: Attachment<Document>?

        if let doc {
            attachment = self.getDocumentAttachment(doc.getKey())
            guard attachment != nil else {
                throw YorkieError(code: .errNotAttached, message: "\(doc.getKey()) is not attached when \(#function).")
            }
        }

        let ownsSession = self.captureSession()
        do {
            return try await self.performSyncInternal(false, attachment)
        } catch {
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }

    private func setSyncTimer(_ reconnect: Bool, generation: Int, delayMs: Int? = nil) {
        let isDisconnectedWatchStream = self.attachmentMap.values.contains { value in
            if let docAttachment = value as? Attachment<Document> {
                return docAttachment.isDisconnectedStream
            }
            return false
        }
        let syncLoopDuration = delayMs ?? ((reconnect || isDisconnectedWatchStream) ? self.reconnectStreamDelay : self.syncLoopDuration)

        let timer = Timer(timeInterval: Double(syncLoopDuration) / 1000, repeats: false) { _ in
            Task {
                await self.doSyncLoop(generation: generation)
            }
        }

        RunLoop.main.add(timer, forMode: .common)
    }

    @discardableResult
    private func performSyncInternal(_ isRealtimeSync: Bool, _ attachment: Attachment<Document>? = nil) async throws -> [Document] {
        await self.syncSemaphore.wait()

        defer {
            self.syncSemaphore.signal()
        }

        var result = [Document]()

        do {
            if isRealtimeSync {
                for (key, anyAttachment) in self.attachmentMap {
                    if let docAttachment = anyAttachment as? Attachment<Document>,
                       await docAttachment.needRealtimeSync()
                    {
                        // Skip a document whose last push the server rejected outright:
                        // resending the same pack cannot change its verdict. Only this
                        // attachment is parked; the loop keeps syncing the rest. An explicit
                        // `sync(doc)` after the document is shrunk clears it.
                        if docAttachment.isWriteRejected() {
                            continue
                        }

                        // The map can change while `needRealtimeSync()` suspends. Only the
                        // attachment still registered under `key` may consume its flag.
                        guard (self.attachmentMap[key] as AnyObject?) === docAttachment else {
                            continue
                        }
                        let changeEventReceived = docAttachment.changeEventReceived
                        docAttachment.changeEventReceived = false
                        result.append(docAttachment.resource)
                        if let syncMode = docAttachment.syncMode {
                            do {
                                try await self.syncParkingWriteRejection(docAttachment, syncMode)
                            } catch {
                                // The pull this sync owed a remote change never happened, so put the
                                // flag back: with no local changes, `needRealtimeSync` would otherwise
                                // skip the document on the retry, and the change would wait for the
                                // next remote event or Watch reconnect.
                                if changeEventReceived == true {
                                    docAttachment.changeEventReceived = true
                                }
                                throw error
                            }
                        }
                    }
                }
            } else {
                if let attachment {
                    result.append(attachment.resource)
                    try await self.syncInternal(attachment, .realtime)
                } else {
                    // Every document is tried even when an earlier one fails, as the JS
                    // `Promise.all` over the attachments still pushes the rest. A document the
                    // server refuses outright (a size-rejected write is permanent) must not
                    // hold up the documents after it. The first error is rethrown at the end.
                    var firstError: Error?
                    for (_, anyAttachment) in self.attachmentMap {
                        if let docAttachment = anyAttachment as? Attachment<Document> {
                            result.append(docAttachment.resource)
                            if let syncMode = docAttachment.syncMode {
                                do {
                                    try await self.syncInternal(docAttachment, syncMode)
                                } catch {
                                    firstError = firstError ?? error
                                }
                            }
                        }
                    }
                    if let firstError {
                        throw firstError
                    }
                }
            }
        } catch {
            throw error
        }

        return result
    }

    private func doSyncLoop(generation: Int) async {
        guard generation == self.syncLoopGeneration else {
            return
        }
        guard self.isActive else {
            Logger.debug("[SL] c:\"\(self.key)\" exit sync loop")
            self.setCondition(.syncLoop, value: false)
            return
        }

        // The session whose client id the syncs carry, so the catch below judges the error
        // against it.
        let ownsSession = self.captureSession()
        do {
            try await self.performSyncInternal(true)

            self.setSyncTimer(false, generation: generation)
        } catch {
            // A pass started before `deactivate()` can fail after a later `activate()` started a new
            // loop. Its error belongs to the old session: handling it could tear down the new one.
            // yorkie-js-sdk drops it with its `deactivating` guard; here the generation tells.
            guard generation == self.syncLoopGeneration else {
                return
            }
            if await self.handleLoopConnectError(error, ownsSession: ownsSession) {
                // One wait, as yorkie-js-sdk schedules it: the retry delay, or up to 5s after a 401
                // while the token refresh backs off. Sleeping it and then arming the reconnect timer
                // as well would add `reconnectStreamDelay` on top of the documented wait.
                self.setSyncTimer(true, generation: generation, delayMs: self.loopRetryDelay(error, self.retrySyncLoopDelay))
            } else {
                self.setCondition(.syncLoop, value: false)
            }
        }
    }

    /**
     * `runSyncLoop` runs the sync loop. The sync loop pushes local changes to
     * the server and pulls remote changes from the server.
     */
    func runSyncLoop() async {
        Logger.debug("[SL] c:\"\(self.key)\" run sync loop")
        self.setCondition(.syncLoop, value: true)
        // A loop started earlier may still have a retry pending, up to 5s away after a 401
        // (``loopRetryDelay(_:_:)``), when `activate` starts this one; it must not run alongside.
        self.syncLoopGeneration += 1
        await self.doSyncLoop(generation: self.syncLoopGeneration)
    }

    private func doWatchLoop<R: Attachable>(_ key: String, with attachment: Attachment<R>) throws {
        attachment.resetWatchLoopTimer()

        guard self.isActive, let id = self.id else {
            Logger.debug("[WL] c:\"\(self.key)\" exit watch loop")
            self.setCondition(.watchLoop, value: false)
            throw YorkieError(code: .errClientNotActivated, message: "$\(key) is not active")
        }

        // NOTE: - Check that this attachment is still the one the key holds, to prevent watch
        // stream creation after detachment. The key alone is not enough: a same-key resource
        // attached since holds it, and a stream opened here would be routed to it by key.
        if attachment.cancelled || (self.attachmentMap[key] as AnyObject?) !== attachment {
            self.conditions[ClientCondition.watchLoop] = false
            throw YorkieError(
                code: .errNotAttached,
                message: "\(key) is not attached"
            )
        }

        // NOTE: Don't create a new stream if one already exists and is connected
        // This prevents duplicate streams when mode switching happens rapidly
        if #available(iOS 16.0.0, *) {
            if attachment.remoteWatchStream != nil, !attachment.isDisconnectedStream {
                Logger.debug("[WL] c:\"\(self.key)\" stream already exists for \(key)")
                return
            }
        } else {
            // Fallback on earlier versions
        }

        // Handle Document watch streams. Uses the unified Watch RPC, sending a
        // single document ResourceDescriptor and consuming WatchResponse.
        if let docAttachment = attachment as? Attachment<Document> {
            // The capture list starts this stream's generation: see ``Attachment/watchGeneration``.
            // The session is captured with the client id the stream is opened under: a late error
            // must not deactivate a session that a deactivate and a re-activation have since replaced.
            let stream = self.yorkieService.watch(headers: self.authHeader.makeHeader(key), onResult: { [generation = docAttachment.beginWatchStream(), ownsSession = self.captureSession()] result in
                // One main-actor hop, so the generation check and the work it guards cannot be
                // split by another task bumping the generation in between.
                Task { @MainActor in
                    await self.handleDocumentWatchResult(result, key: key, attachment: docAttachment, generation: generation, ownsSession: ownsSession)
                }
            })

            let request = self.makeDocumentWatchRequest(clientID: id, documentID: docAttachment.resourceID)

            stream.send(request)

            docAttachment.connectStream(YorkieServerStream(stream))

            docAttachment.resource.publishConnectionEvent(.connected)
        }

        // Handle Channel watch streams. Uses the unified Watch RPC, sending a
        // single channel ResourceDescriptor and dispatching presence-count
        // updates + remote broadcast events to the Channel's event system.
        if let channelAttachment = attachment as? Attachment<Channel> {
            let stream = self.yorkieService.watch(headers: self.authHeader.makeHeader(channelAttachment.resource.getFirstKeyPath()), onResult: { [generation = channelAttachment.beginWatchStream(), ownsSession = self.captureSession()] result in
                Task { @MainActor in
                    await self.handleChannelWatchResult(result, key: key, attachment: channelAttachment, generation: generation, ownsSession: ownsSession)
                }
            })

            let request = self.makeChannelWatchRequest(clientID: id, channelKey: channelAttachment.resource.getKey())

            stream.send(request)
            channelAttachment.connectStream(YorkieServerStream(stream))
        }
    }

    /**
     * `runWatchLoop` runs the watch loop for the given resource. The watch loop
     * listens to the events of the given resource from the server.
     */
    private func runWatchLoop(_ key: String) throws {
        Logger.debug("[WL] c:\"\(self.key)\" run watch loop")
        guard let anyAttachment = self.attachmentMap[key] else {
            throw YorkieError(code: .errNotAttached, message: "\(key) is not attached")
        }

        self.setCondition(.watchLoop, value: true)

        if let docAttachment = anyAttachment as? Attachment<Document> {
            // Reset cancelled flag when starting a new watch loop
            docAttachment.cancelled = false
            try self.doWatchLoop(key, with: docAttachment)
        } else if let channelAttachment = anyAttachment as? Attachment<Channel> {
            // Reset cancelled flag when starting a new watch loop
            channelAttachment.cancelled = false
            try self.doWatchLoop(key, with: channelAttachment)
        }
    }

    private func stopWatchLoop<R: Attachable>(_ key: String, with attachment: Attachment<R>) throws {
        self.disconnectWatchStream(key, with: attachment)
    }

    private func waitForInitialization(_ semaphore: DispatchSemaphore, _ docKey: String) async throws {
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            DispatchQueue.global().async {
                if semaphore.wait(timeout: DispatchTime.now() + DispatchTimeInterval.milliseconds(self.maximumAttachmentTimeout)) == .timedOut {
                    let message = "[AD] Time out for Initialization. d:\"\(docKey)\""
                    Logger.warning(message)
                    continuation.resume(throwing: YorkieError(code: .errUnexpected, message: message))
                } else {
                    Logger.info("[AD] got Initialization. d:\"\(docKey)\"")
                    continuation.resume(returning: docKey)
                }
            }
        }
    }

    func handleWatchDocumentsResponse(docKey: DocKey, response: WatchResponse) {
        Logger.debug("[WL] c:\"\(self.key)\" got response \(response)")

        guard let body = response.body else {
            return
        }

        guard let docAttachment = getDocumentAttachment(docKey) else {
            return
        }

        switch body {
        case .initialization(let initialization):
            // Signal initialization once per init frame (mirrors JS `isInit`),
            // independent of the resource inits contained in it.
            self.semaphoresForInitialzation[docKey]?.signal()

            for resourceInit in initialization.resourceInits {
                guard case .documentInit(let documentInit) = resourceInit.init_p else { continue }

                var onlineClients = Set<ActorID>()
                let actorID = docAttachment.resource.actorID

                for pbClientID in documentInit.clientIds.filter({ $0 != actorID }) {
                    onlineClients.insert(pbClientID)
                }

                docAttachment.resource.setOnlineClients(onlineClients)
                // NOTE: stale presences are intentionally retained (not pruned) so a peer whose
                // watch stream reconnects becomes visible again — see `Document` presence handling.
                docAttachment.resource.publishPresenceEvent(.initialized)
            }
        case .event(let watchEvent):
            guard case .docEvent(let docWatchEvent) = watchEvent.event, docWatchEvent.hasEvent else { return }
            let pbWatchEvent = docWatchEvent.event
            let publisher = pbWatchEvent.publisher

            switch pbWatchEvent.type {
            case .documentChanged:
                docAttachment.changeEventReceived = true
            case .documentWatched:
                if docAttachment.resource.onlineClients.contains(pbWatchEvent.publisher),
                   docAttachment.resource.hasPresence(pbWatchEvent.publisher)
                {
                    return
                }

                docAttachment.resource.addOnlineClient(publisher)
                // NOTE(chacha912): We added to onlineClients, but we won't trigger watched event
                // unless we also know their initial presence data at this point.
                if let presence = docAttachment.resource.getPresence(publisher) {
                    docAttachment.resource.publishPresenceEvent(.watched, publisher, presence)
                }
            case .documentUnwatched:
                // NOTE(chacha912): There is no presence, when PresenceChange(clear) is applied before unwatching.
                // In that case, the 'unwatched' event is triggered while handling the PresenceChange.
                let presence = docAttachment.resource.getPresence(publisher)

                // NOTE(hackerwins): Only the online set is touched here; the presence itself is kept,
                // for the same reason the watch init keeps it above. Dropping it would make
                // `hasPresence` false, so the `documentWatched` that follows a watch-stream reconnect
                // would publish no `watched` event and the peer would stay invisible. The retained
                // entry is never exposed: `getPresence`, `getPresences` and `getOthersPresences` all
                // filter by `onlineClients`.
                docAttachment.resource.removeOnlineClient(publisher)

                if let presence {
                    docAttachment.resource.publishPresenceEvent(.unwatched, publisher, presence)
                }
            default:
                break
            }
        case .heartbeat: break // Proves liveness only; activity is recorded before dispatch.
        }
    }

    private func disconnectWatchStream<R: Attachable>(_: String, with attachment: Attachment<R>) {
        guard !attachment.isDisconnectedStream else {
            return
        }
        attachment.disconnectStream()
        attachment.resetWatchLoopTimer()

        Logger.debug("[WL] c:\"\(self.key)\" disconnected watch stream")
    }

    func onStreamDisconnect<R: Attachable>(_ key: String, with attachment: Attachment<R>, error: Error? = nil) throws {
        let cancelled = attachment.cancelled
        self.disconnectWatchStream(key, with: attachment)
        // check if watch loop is stopped. `.manual` and `.polling` are stream-less
        // modes — never reschedule a watch-stream reconnect for them.
        // A cancelled stream must not reconnect, nor clear the stream of a same-key successor.
        guard !attachment.cancelled,
              (self.attachmentMap[key] as AnyObject?) === attachment,
              attachment.syncMode != .manual,
              attachment.syncMode != .polling
        else {
            return
        }
        // NOTE: Only schedule reconnect if the stream was not explicitly cancelled
        // The check in doWatchLoop will prevent duplicate streams
        if !cancelled {
            let delay = self.loopRetryDelay(error, self.reconnectStreamDelay)
            attachment.watchLoopReconnectTimer = Timer(timeInterval: Double(delay) / 1000, repeats: false) { _ in
                Task {
                    Logger.debug("[WL] c:\"\(self.key)\" reconnect timer fired. do watch loop")
                    try await self.doWatchLoop(key, with: attachment)
                }
            }

            if let watchLoopReconnectTimer = attachment.watchLoopReconnectTimer {
                RunLoop.main.add(watchLoopReconnectTimer, forMode: .common)
            }
        }
    }

    private func deactivateInternal() throws {
        self.sessionGeneration += 1
        self.status = .deactivated

        // Stop heartbeat timer
        self.channelHeartbeatTimer?.invalidate()
        self.channelHeartbeatTimer = nil

        // An attach waiting for its Watch stream's initialization would otherwise block until
        // `maximumAttachmentTimeout`: wake it, so it sees the lost session and is abandoned with
        // `errClientNotActivated` at once.
        for (_, semaphore) in self.semaphoresForInitialzation {
            semaphore.signal()
        }
        self.semaphoresForInitialzation.removeAll()

        for entry in self.attachmentsToTearDown() {
            // Update status based on resource type, but preserve removed status.
            if let docAttachment = entry.attachment as? Attachment<Document> {
                if docAttachment.resource.getStatus() != .removed {
                    docAttachment.resource.applyStatus(.detached)
                }
            } else if let channelAttachment = entry.attachment as? Attachment<Channel> {
                if channelAttachment.resource.getStatus() != .removed {
                    channelAttachment.resource.setStatus(.detached)
                }
            }
            try self.detachInternal(entry.key, entry.attachment)
        }
    }

    /// Stamps the client's actor on a document about to be attached, re-issuing the tickets a
    /// never-synced document minted under the initial actor when ``claimReissue(_:docKey:)`` allows
    /// it.
    ///
    /// Runs once the attach options are known to be valid, so a rejected option has not re-issued the
    /// document or taken the claim.
    private func stampActor(of doc: Document, actor: ActorID) throws {
        let reissued = try doc.setActor(actor, reissue: self.claimReissue(actor, docKey: doc.getKey()))
        // Take the claim where the actor's lamport space in this key stops being free: the re-issue
        // just minted tickets under it, or pre-attach edits the re-issue declined are about to be
        // pushed with their `executedAt` re-stamped to it. It is taken before the round trip, since
        // an attach whose response is lost may still have pushed. A document that has minted nothing
        // leaves the claim alone, so a later document of the key can still re-issue;
        // `detachInternal` takes it if this one mints while attached.
        if reissued || doc.hasMintedOperations() {
            self.markReissueClaim(actor, docKey: doc.getKey())
        }
    }

    /// Returns whether a document of the given key edited before this attach may re-issue its tickets
    /// to the given actor.
    ///
    /// A re-issue keeps each ticket's lamport, which starts at 1 in every fresh document, so it is
    /// sound only for an actor that has minted nothing else in the document. An explicit client key
    /// gives every session of that key -- a relaunch, another process -- one stable actor, and a
    /// re-issued ticket would equal one an earlier session's first edits carry: the server would
    /// keep one of the two elements. Only a generated key makes the actor this client's alone, so
    /// only then does the re-issue run; other documents keep the initial actor, as before.
    ///
    /// Within this client, a second never-synced document of a key whose actor has already minted
    /// operation tickets there would mint the tickets the first document pushed, so such a repeat is
    /// declined. That is what the claim records, and only that: asking is free, and
    /// ``markReissueClaim(_:docKey:)`` takes the claim where tickets naming the actor actually enter
    /// the document -- at attach for a document that already carries them
    /// (``Document/hasMintedOperations()``), and at detach for one that minted them while attached. A
    /// plain attach of an untouched document takes nothing.
    ///
    /// A taken claim is never released: an attach whose response was lost may still have pushed, and
    /// a detach does not take pushed tickets back.
    func claimReissue(_ actor: ActorID, docKey: String) -> Bool {
        guard self.keyGenerated else {
            return false
        }

        return self.reissueClaims[docKey] != actor
    }

    /// Records that the given actor has minted tickets in the document the given key names, so no
    /// later document of that key may re-issue onto this actor. See ``claimReissue(_:docKey:)``.
    func markReissueClaim(_ actor: ActorID, docKey: String) {
        self.reissueClaims[docKey] = actor
    }

    /// Returns every attachment teardown has to reach, with the key each was attached under.
    ///
    /// Not just the ones `attachmentMap` still names: an attachment a same-key attach evicted from
    /// the map is unreachable by key, and leaving it out keeps its watch stream open and its session
    /// lease held on a client the caller has deactivated. The map is folded in too, so teardown stays
    /// complete even if an attachment ever reaches it without being registered as live.
    private func attachmentsToTearDown() -> [(key: String, attachment: AnyObject)] {
        var pending = self.liveAttachments
        for (key, value) in self.attachmentMap {
            let attachment = value as AnyObject
            let id = ObjectIdentifier(attachment)
            if pending[id] == nil {
                pending[id] = (key: key, attachment: attachment)
            }
        }
        return Array(pending.values)
    }

    /// Records `attachment` as the one `key` holds, and as live until `detachInternal` tears it
    /// down.
    private func setAttachment<R: Attachable>(_ attachment: Attachment<R>, for key: String) {
        self.attachmentMap[key] = attachment
        self.liveAttachments[ObjectIdentifier(attachment)] = (key: key, attachment: attachment)
    }

    /// Returns whether a newer attachment of the same ``Channel`` as `attachment` holds `key`.
    ///
    /// - Parameters:
    ///   - key: The channel key.
    ///   - attachment: The attachment being torn down.
    /// - Returns: `true` when the Channel was detached and attached again since `attachment`.
    private func isChannelReattached(_ key: String, replacing attachment: Attachment<Channel>) -> Bool {
        guard let current = self.getChannelAttachment(key) else {
            return false
        }
        return current !== attachment && current.resource === attachment.resource
    }

    /// Tears down `target`, or the attachment `key` holds when `target` is `nil`.
    ///
    /// The state kept by key belongs to whichever attachment the key holds. When a caller tears
    /// down an attachment the key no longer holds (a same-key resource was attached since), only
    /// that attachment's own resources go; the key's entry stays with the newer one.
    ///
    /// - Parameters:
    ///   - key: The resource key.
    ///   - target: The attachment to tear down, or `nil` for the one `key` holds.
    ///   - resetsDocument: Whether to clear the document's online clients. A ``Document`` can be
    ///     attached again, possibly by another client, before a late teardown of its old
    ///     attachment runs, and the online clients are then the new attachment's.
    func detachInternal(_ key: String, _ target: AnyObject? = nil, resetsDocument: Bool = true) throws {
        // NOTE: If no attachment is found, the resource has already been detached by another
        // routine, such as a detach or remove that ran while the watch loop was running.
        guard let target = target ?? (self.attachmentMap[key] as AnyObject?) else {
            return
        }
        let ownsKey = (self.attachmentMap[key] as AnyObject?) === target

        if let attachment = target as? Attachment<Document> {
            // Take the re-issue claim if the document minted operation tickets while it was
            // attached: those tickets are in the document this key names, so the actor's lamports
            // there are no longer free for a later document of the key to re-issue onto. One that
            // minted nothing leaves the claim alone. The actor comes from this client, not from the
            // document: a detach resets the document's own actor to the initial one
            // (`applyStatus(.detached)`) before this runs.
            if let actor = self.actorID ?? self.id, attachment.resource.hasMintedOperations() {
                self.markReissueClaim(actor, docKey: key)
            }
            if resetsDocument {
                attachment.resource.resetOnlineClients()
            }
            // Cancel, not just disconnect: the stream's late completion must neither reconnect
            // this torn-down attachment nor clear the stream of a same-key successor.
            attachment.cancelWatchStream()
        } else if let attachment = target as? Attachment<Channel> {
            // Tear down the local-broadcast forwarder installed by `attachChannel`
            // so a re-attach does not leave a stale forwarder behind. The forwarder lives on the
            // Channel, so it stays when a newer attachment of the same Channel holds the key: it
            // is that attachment's forwarder now.
            if !self.isChannelReattached(key, replacing: attachment) {
                attachment.resource.unsubscribeLocalBroadcast()
            }
            attachment.cancelWatchStream()
        }

        if ownsKey {
            self.attachmentMap.removeValue(forKey: key)
        }
        // Unconditional: this attachment is torn down whether or not the key still points at
        // it, so teardown must stop seeing it either way.
        self.liveAttachments.removeValue(forKey: ObjectIdentifier(target))
    }

    @discardableResult
    func syncInternal(_ attachment: Attachment<Document>, _ syncMode: SyncMode) async throws -> Document {
        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid Client ID!")
        }

        var pushPullRequest = PushPullChangeRequest()
        pushPullRequest.clientID = clientID

        let doc = attachment.resource
        // The size of the pack the request actually carried: the builder records it, so a
        // presence-base retry leaves the log line below reporting the resent one. The pack is
        // built once per send, inside `build`.
        var requestChangeSize = 0
        let pushOnly = syncMode == .realtimePushOnly

        pushPullRequest.documentID = attachment.resourceID
        pushPullRequest.pushOnly = pushOnly
        pushPullRequest.disableGc = attachment.disableGC

        let ownsSession = self.captureSession()
        let ownsAttachment = { @MainActor [weak self] () -> Bool in
            ownsSession() && (self?.attachmentMap[doc.getKey()] as AnyObject?) === attachment
        }
        guard ownsAttachment() else {
            return doc
        }

        do {
            let docKey = doc.getKey()

            let pushpullResponse = await self.pushWithPresenceBase(doc,
                                                                   build: {
                                                                       let pack = doc.createChangePack()
                                                                       requestChangeSize = pack.getChangeSize()
                                                                       return Converter.toChangePack(pack: pack)
                                                                   },
                                                                   send: { pack in
                                                                       pushPullRequest.changePack = pack
                                                                       return await self.yorkieService.pushPullChanges(request: pushPullRequest,
                                                                                                                       headers: self.authHeader.makeHeader(docKey))
                                                                   })

            guard pushpullResponse.error == nil, let message = pushpullResponse.message else {
                throw self.handleErrorResponse(pushpullResponse.error, defaultMessage: "Unknown pushpull error")
            }

            // The document may have been detached, or attached again, while this request was in
            // flight. Never apply its pack to an attachment this sync did not start from.
            guard ownsAttachment() else {
                return doc
            }

            let responsePack = try Converter.fromChangePack(message.changePack)

            // NOTE(chacha912, hackerwins): An explicit sync(doc) still pulls while the
            // document is in PushOnly or SyncOff, e.g. after syncLoop already ran PushPull.
            // Drop any remote state it brings back, a snapshot included: the server seq stays
            // put, so the skipped state is pulled again once realtime sync resumes. The push
            // itself did land, so still take the client seq ack rather than push the same
            // changes again, along with the pack's metadata (compaction epoch, removal flag),
            // which describes the document rather than the content being skipped.
            //
            // The response to a push-only request is a push ack as well, even when it carries
            // no changes: the server still attaches the minimum version vector, and applying
            // that would garbage-collect tombstones while the changes anchored on them are
            // precisely what this document has not pulled yet. Those changes arrive on the
            // first full pull after the pause and are applied before that pull's vector
            // collects anything; collecting here instead leaves the document unable to apply
            // them ("cannot find node"), stuck on a pack the server redelivers forever. Judged
            // by the mode the request was sent in (`pushOnly`), not the mode now
            // (`attachment.syncMode`): the mode can change while the request is in flight, and
            // it is the request that decided whether anything was pulled.
            //
            // The pack's content does not enter the decision. A reply with neither changes nor
            // a snapshot still carries the version vector, and an explicit `sync(doc)` sends
            // PushPull regardless of the attachment mode, so keying on content would let that
            // empty reply reach garbage collection on a document that is paused mid-composition
            // -- the very collection this guard exists to prevent. While a document is in
            // PushOnly/SyncOff, nothing of the reply but the push ack is taken.
            //
            // NOTE: yorkie-js-sdk#1453 counts pending pauses (`pendingPullPauses`) here, because
            // its `changeSyncMode` is queued behind an in-flight pull and the guard would still
            // see the old mode. `changeSyncMode` is synchronous on the MainActor and sets
            // `attachment.syncMode` before returning, and this guard reads it after the
            // `await` above, so a pause requested mid-flight is already visible. No counter.
            let dropsRemoteState = pushOnly ||
                attachment.syncMode == .realtimePushOnly || attachment.syncMode == .realtimeSyncOff

            if dropsRemoteState {
                doc.acknowledgePushedChanges(responsePack)
            } else {
                try doc.applyChangePack(responsePack)
            }
            attachment.updateHeartbeatTime()

            // Whether the response actually moved the root. A dropped pack does not: it only
            // takes the push ack, which leaves the document exactly where the pure push-ack
            // branch below expects it.
            let movedRoot = !dropsRemoteState && (responsePack.hasChanges() || responsePack.hasSnapshot())

            // Record the post-sync header. A push that is merely acked, pulling nothing (or a
            // pulled pack dropped because the document is in PushOnly/SyncOff), advances the
            // checkpoint and drains the pushed changes from `localChanges` without appending
            // one — so the local-change hook never fires and the stored header would stay
            // behind until the next edit. A resume from that state re-pushes a change the
            // server has already applied.
            //
            // The header only, not a snapshot: an online client syncs constantly, and
            // re-snapshotting per sync is exactly the cost the incremental store exists to
            // avoid. The log is left alone too — see ``saveMetaToStore(_:)``.
            //
            // Gated on the attachment still being live, since a deactivate can interleave
            // here and a write queued after its drain would land once the lease is already
            // free — and on the attachment persisting at all, so a sync cannot write over an
            // envelope this session failed to read and deliberately left alone.
            if self.store != nil, self.getDocumentAttachment(docKey)?.persistsToStore == true {
                if movedRoot {
                    // The response moved the root, and the append log holds *local* changes
                    // only -- nothing in it carries remote content. Writing the header alone
                    // would advance the persisted `serverSeq` past a root the store never
                    // received, so the server would never resend those changes and this
                    // replica would lose them permanently while claiming to hold them. A
                    // snapshot is the only thing that records them.
                    //
                    // Cost: a pull re-serializes the document. That is the price of a
                    // local-only log; persisting remote changes incrementally as well would
                    // avoid it and is the natural follow-up.
                    self.enqueueSnapshotPersist(doc)
                } else {
                    // A pure push-ack (nothing pulled, or a pulled pack dropped in
                    // PushOnly/SyncOff): the root did not move, so the cheap header write is
                    // sufficient -- unless the log cannot back the checkpoint, which
                    // `enqueueMetaPersist` decides at write time and repairs with a snapshot.
                    // The decision belongs there rather than here: an append queued before
                    // this point can still fail after it.
                    self.enqueueMetaPersist(doc)
                }
            }

            if doc.status == .removed {
                // Release what offline persistence is holding, then tear the attachment down as
                // upstream does: `detachInternal` cancels its Watch stream, which nothing could
                // reach otherwise, and leaves the key alone if a newer attachment took it while
                // the release suspended.
                await self.releaseSession(for: doc, attachment: attachment)
                try? self.detachInternal(docKey, attachment)
            }

            // The push the server rejected is behind us, so let the sync loop take this document
            // again. Reaching here from an explicit `sync(doc)` is the way back for a document
            // parked by a size rejection.
            attachment.clearWriteRejected()
            doc.publishSyncEvent(.synced)

            let remoteSize = responsePack.getChangeSize()
            Logger.info("[PP] c:\"\(self.key)\" sync d:\"\(docKey)\", push:\(requestChangeSize) pull:\(remoteSize) cp:\(responsePack.getCheckpoint().toTestString)")

            return doc
        } catch {
            guard ownsAttachment() else {
                return doc
            }
            doc.publishSyncEvent(.syncFailed)
            publishAuthErrorIfNeeded(error: error as? ConnectError, attachment: attachment, method: .pushPull)
            publishEpochMismatchIfNeeded(error: error as? ConnectError, attachment: attachment)
            // The server refused to store what was pushed and will refuse it again. `syncFailed`
            // alone cannot be told apart from a network blip, so report the reason too.
            self.publishWriteRejectedIfNeeded(error: error, attachment: attachment)

            Logger.error("[PP] c:\"\(self.key)\" err : \(error)")

            throw error
        }
    }

    /// Captures the session (activation) the caller belongs to.
    ///
    /// Work that suspends -- an attach, a sync, a detach, a Watch stream -- can resume on a client
    /// that was deactivated meanwhile, or activated again under a new client id. Recovery driven by
    /// the old session's errors, or state from its responses, would then be applied to the new one.
    /// Call it where the request's client id is read, so the captured id is the one the request
    /// actually carries.
    ///
    /// - Returns: A predicate reporting whether the client is still in the captured session.
    func captureSession() -> @MainActor () -> Bool {
        let sessionID = self.id
        let generation = self.sessionGeneration
        return { [weak self] in
            guard let self, generation == self.sessionGeneration else {
                return false
            }
            return self.isActive && self.id == sessionID
        }
    }

    private func handleErrorResponse(_ error: Error?, defaultMessage: String) -> Error {
        if let error = error {
            return error
        } else {
            return YorkieError(code: .errRPC, message: defaultMessage)
        }
    }
}

// MARK: - Connection errors

extension Client {
    /**
     * `handleConnectError` handles the given error. If the given error can be
     * retried after handling, it returns true. `inRetryLoop` is true for the
     * loops that retry on their own (sync, Watch, broadcast retries): their
     * 401s skip the token refresh while it backs off, and a refresh that fails
     * does not throw. A one-shot call throws the `authTokenInjector`'s error.
     *
     * `ownsSession` reports whether the caller's session is still the live one (see
     * ``captureSession()``). Only `errClientNotActivated` / `errClientNotFound` consult it,
     * because only they tear the client down.
     */
    @discardableResult
    func handleConnectError(_ error: Error?,
                            inRetryLoop: Bool = false,
                            ownsSession: @MainActor () -> Bool = { true }) async throws -> Bool
    {
        guard let connectError = error as? ConnectError else {
            return false
        }

        // NOTE(hackerwins): `ErrDocumentSizeExceedsLimit` and `ErrChangeTooLarge` mean the server
        // refused to store the pushed changes and will refuse the same pack again, while the
        // shared `PushPull` RPC blocks pulls too. Not retryable; `syncInternal` publishes a
        // `writeRejected` event so the app can say why. Checked ahead of the generic retry block
        // below because the server sends both as `ResourceExhausted`. The sync loop never
        // consults this for a document rejection: it parks that one attachment itself.
        if Self.writeRejectionCode(of: connectError) != nil {
            return false
        }

        // NOTE(hackerwins): These errors are retryable.
        // Connect guide indicates that for error codes like `ResourceExhausted` and
        // `Unavailable`, retries should be attempted following their guidelines.
        // Additionally, `Unknown` and `Canceled` are added separately as it
        // typically occurs when the server is stopped.
        if connectError.code == .canceled ||
            connectError.code == .unknown ||
            connectError.code == .resourceExhausted ||
            connectError.code == .unavailable
        {
            return true
        }

        // NOTE(chacha912): If the error is `Unauthenticated`, it means that the
        // token is invalid or expired. In this case, the client gets a new token
        // from the `authTokenInjector` and retries the api call.
        let yorkieErrorCode = YorkieError.Code(rawValue: errorCodeOf(error: connectError))
        if yorkieErrorCode == .errUnauthenticated {
            if self.authTokenInjector != nil {
                let reason = errorMetadataOf(error: connectError)["reason"]
                try await self.refreshAuthToken(reason: reason, inRetryLoop: inRetryLoop)
            }
            return true
        }

        // NOTE(hackerwins): If the error is `ErrEpochMismatch`, the document has been compacted and
        // the client's checkpoint is stale. The sync loop should stop, and the user must detach and
        // reattach the document to recover.
        if yorkieErrorCode == .errEpochMismatch {
            return false
        }

        // The client has reached the maximum number of allowed attachments.
        // In this case, the client should remove some attachments.
        if yorkieErrorCode == .errTooManyAttachments {
            Logger.error("Yorkie handle error with code: errTooManyAttachments")
            return false
        }

        // that the document has reached the maximum number of allowed subscriptions.
        // In this case, the client should retry the connection.
        if yorkieErrorCode == YorkieError.Code.errTooManySubscribers {
            Logger.error("Too many subscribers: \(String(describing: yorkieErrorCode))")
            return true
        }

        // NOTE(hackerwins): Some errors should fix the state of the client.
        // Only the session the failed request belonged to may be torn down: the server's "no such
        // client" is about an id that may already be gone, with the app activated again since.
        if yorkieErrorCode == YorkieError.Code.errClientNotActivated ||
            yorkieErrorCode == YorkieError.Code.errClientNotFound,
            ownsSession()
        {
            // Held leases must not survive this teardown. `deactivateInternal` drops the
            // attachments, and with them the only reference to each lease, so a lease not
            // released here is never released at all -- locking the document key out of every
            // later session under a cross-process lock, with `deactivate()` early-returning
            // because the status is already deactivated.
            await self.releaseAllSessions(ownsSession: ownsSession)
            // Releasing the leases can suspend, and the client may have been torn down and
            // activated again meanwhile. That newer session is not this request's to end.
            guard ownsSession() else {
                return false
            }
            do {
                try self.deactivateInternal()
            } catch {
                Logger.error("Failed deactivateInternal for client (\(self.key)) with error: \(error)")
            }
        }

        return false
    }
}

// MARK: - Revision Methods

public extension Client {
    /**
     * `createRevision` creates a new revision for the given document.
     */
    @discardableResult
    func createRevision(_ doc: Document, label: String, description: String = "") async throws -> RevisionSummary {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard let attachment = getDocumentAttachment(doc.getKey()) else {
            throw YorkieError(code: .errNotAttached, message: "\(doc.getKey()) is not attached when \(#function).")
        }

        var request = CreateRevisionRequest()
        request.clientID = clientID
        request.documentID = attachment.resourceID
        request.label = label
        request.description_p = description

        let ownsSession = self.captureSession()
        do {
            let response = await self.yorkieService.createRevision(request: request, headers: self.authHeader.makeHeader(doc.getKey()))

            guard response.error == nil, let message = response.message else {
                throw self.handleErrorResponse(response.error, defaultMessage: "Unknown create revision error")
            }

            guard message.hasRevision else {
                throw YorkieError(code: .errInvalidArgument, message: "revision is not returned")
            }

            Logger.info("[CR] c:\"\(self.key)\" creates revision d:\"\(doc.getKey())\" l:\"\(label)\"")

            return Converter.fromRevisionSummary(message.revision)
        } catch {
            Logger.error("Failed to request create revision(\(self.key)).", error: error)
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }

    /**
     * `listRevisions` lists all revisions for the given document.
     */
    func listRevisions(_ doc: Document, pageSize: Int32 = 10, offset: Int32 = 0, isForward: Bool = false) async throws -> [RevisionSummary] {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard let attachment = getDocumentAttachment(doc.getKey()) else {
            throw YorkieError(code: .errNotAttached, message: "\(doc.getKey()) is not attached when \(#function).")
        }

        var request = ListRevisionsRequest()
        request.clientID = clientID
        request.documentID = attachment.resourceID
        request.pageSize = pageSize
        request.offset = offset
        request.isForward = isForward

        let ownsSession = self.captureSession()
        do {
            let response = await self.yorkieService.listRevisions(request: request, headers: self.authHeader.makeHeader(doc.getKey()))

            guard response.error == nil, let message = response.message else {
                throw self.handleErrorResponse(response.error, defaultMessage: "Unknown list revisions error")
            }

            Logger.info("[LR] c:\"\(self.key)\" lists revisions d:\"\(doc.getKey())\" count:\(message.revisions.count)")

            return message.revisions.map(Converter.fromRevisionSummary)
        } catch {
            Logger.error("Failed to request list revisions(\(self.key)).", error: error)
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }

    /**
     * `getRevision` retrieves a specific revision by its ID with full snapshot data.
     */
    func getRevision(_ doc: Document, revisionID: String) async throws -> RevisionSummary {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard let attachment = getDocumentAttachment(doc.getKey()) else {
            throw YorkieError(code: .errNotAttached, message: "\(doc.getKey()) is not attached when \(#function).")
        }

        var request = GetRevisionRequest()
        request.clientID = clientID
        request.documentID = attachment.resourceID
        request.revisionID = revisionID

        let ownsSession = self.captureSession()
        do {
            let response = await self.yorkieService.getRevision(request: request, headers: self.authHeader.makeHeader(doc.getKey()))

            guard response.error == nil, let message = response.message else {
                throw self.handleErrorResponse(response.error, defaultMessage: "Unknown get revision error")
            }

            guard message.hasRevision else {
                throw YorkieError(code: .errInvalidArgument, message: "revision is not returned")
            }

            Logger.info("[GR] c:\"\(self.key)\" gets revision d:\"\(doc.getKey())\" r:\"\(revisionID)\"")

            return Converter.fromRevisionSummary(message.revision)
        } catch {
            Logger.error("Failed to request get revision(\(self.key)).", error: error)
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }

    /**
     * `restoreRevision` restores the document to the given revision.
     */
    func restoreRevision(_ doc: Document, revisionID: String) async throws {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard let attachment = getDocumentAttachment(doc.getKey()) else {
            throw YorkieError(code: .errNotAttached, message: "\(doc.getKey()) is not attached when \(#function).")
        }

        var request = RestoreRevisionRequest()
        request.clientID = clientID
        request.documentID = attachment.resourceID
        request.revisionID = revisionID

        let ownsSession = self.captureSession()
        do {
            let response = await self.yorkieService.restoreRevision(request: request, headers: self.authHeader.makeHeader(doc.getKey()))

            guard response.error == nil, response.message != nil else {
                throw self.handleErrorResponse(response.error, defaultMessage: "Unknown restore revision error")
            }

            Logger.info("[RR] c:\"\(self.key)\" restores revision d:\"\(doc.getKey())\" r:\"\(revisionID)\"")
        } catch {
            Logger.error("Failed to request restore revision(\(self.key)).", error: error)
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
    }
}

public extension Client {
    /**
     * `peekChannel` reads the current session count of a channel without
     * creating a session on the server. Use this when the caller only needs to
     * display the count (e.g. "N people writing") without contributing to it
     * and without receiving broadcasts.
     *
     * Unlike attaching with read-only access, this does not occupy a session
     * entry on the server, does not generate heartbeat RPCs, and does not
     * subscribe to channel events. Polling is the caller's responsibility.
     *
     * - Parameter channelKey: The key of the channel to peek.
     * - Returns: The current online session count of the channel.
     * - Throws: ``YorkieError`` when the client is not active or the request fails.
     */
    func peekChannel(_ channelKey: String) async throws -> Int {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        let firstKeyPath = channelKey.components(separatedBy: ".").first ?? channelKey

        var request = PeekChannelRequest()
        request.channelKey = channelKey

        do {
            let response = await self.yorkieService.peekChannel(request: request, headers: self.authHeader.makeHeader(firstKeyPath))

            guard response.error == nil, let message = response.message else {
                throw self.handleErrorResponse(response.error, defaultMessage: "Unknown peek channel error")
            }

            return Int(message.sessionCount)
        } catch {
            try await self.handleConnectError(error)
            throw error
        }
    }
}

public extension Client {
    /**
     * `setMockError` sets a mock error for a specific method.
     */
    func setMockError(for method: Connect.MethodSpec, error: ConnectError, count: Int = 1) {
        self.yorkieService.setMockError(for: method, error: error, count: count)
    }

    /// Refuses the requests `predicate` accepts with `error`. Test seam, active only when the
    /// client was created with `isMockingEnabled`. See ``YorkieService/setMockError(for:error:where:)``.
    internal func setMockError(for method: Connect.MethodSpec, error: ConnectError, where predicate: @escaping (any Message) -> Bool) {
        self.yorkieService.setMockError(for: method, error: error, where: predicate)
    }

    /// Observes requests sent through `method`. Test seam, active only when the client was created
    /// with `isMockingEnabled`. See ``YorkieService/observeRequests(for:_:)``.
    internal func observeRequests(for method: Connect.MethodSpec, _ observer: ((any Message) -> Void)?) {
        self.yorkieService.observeRequests(for: method, observer)
    }

    /// Makes `attachment` the client's attachment under `key` as an activated client with `actorID`,
    /// so the Watch wiring can be driven without a server. Test seam.
    internal func adoptAttachment<R: Attachable>(_ attachment: Attachment<R>, key: String, actorID: ActorID) {
        self.status = .activated
        self.id = actorID
        self.actorID = actorID
        self.setAttachment(attachment, for: key)
    }

    /// Queues the results the next calls of `method` answer with instead of making the RPC. Test
    /// seam, active only when the client was created with `isMockingEnabled`. See
    /// ``YorkieService/scriptResults(for:_:)``.
    internal func scriptResults(for method: Connect.MethodSpec, _ results: [Result<any Message, ConnectError>]) {
        self.yorkieService.scriptResults(for: method, results)
    }

    /// Makes the next calls of `method` reach the server and answer the caller with a failure. Test
    /// seam, active only when the client was created with `isMockingEnabled`. See
    /// ``YorkieService/loseResponses(for:count:)``.
    internal func loseResponses(for method: Connect.MethodSpec, count: Int = 1) {
        self.yorkieService.loseResponses(for: method, count: count)
    }

    /// Observes the messages Watch streams deliver. Test seam, active only when the client was
    /// created with `isMockingEnabled`. See ``YorkieService/observeWatchResponses(_:)``.
    internal func observeWatchResponses(_ observer: (@Sendable (WatchResponse) -> Void)?) {
        self.yorkieService.observeWatchResponses(observer)
    }

    /// Runs `hook` after the RPC for `method` returns and before the caller sees the response.
    /// Test seam, active only when the client was created with `isMockingEnabled`. See
    /// ``YorkieService/setResponseHook(for:_:)``.
    internal func setResponseHook(for method: Connect.MethodSpec, _ hook: ((any Message) async -> Void)?) {
        self.yorkieService.setResponseHook(for: method, hook)
    }

    /**
     * Calculates an exponential backoff interval based on the retry count
     */
    func exponentialBackoff(retryCount: Int) -> Double {
        return min(DefaultBroadcastOptions.initialRetryInterval * pow(2, Double(retryCount)), DefaultBroadcastOptions.maxBackoff)
    }

    private func broadcast(channelKey: String, request: BroadcastRequest, maxRetries: Int) async throws {
        var retryCount = 0
        let channelAttachment = self.getChannelAttachment(channelKey)
        let ownsSession = self.captureSession()

        while retryCount <= maxRetries {
            let message = await self.yorkieService.broadcast(
                request: request,
                headers: self.authHeader.makeHeader(channelAttachment?.resource.getFirstKeyPath() ?? channelKey)
            )

            switch message.result {
            case .success:
                Logger.info("[BC] c:\(self.key) broadcasted to p: \(request.channelKey) t: \(request.topic)")
                return
            case .failure(let error):
                Logger.error("[BC] c:\(self.key)", error: error)

                // Only the retries are a loop: the first try is the app's call.
                let recovered = retryCount > 0
                    ? await self.handleLoopConnectError(error, ownsSession: ownsSession)
                    : try await self.handleConnectError(error, ownsSession: ownsSession)
                if YorkieError.Code(rawValue: errorCodeOf(error: error)) == .errUnauthenticated,
                   let channel = channelAttachment?.resource
                {
                    channel.publish(
                        ChannelAuthErrorEvent(
                            reason: errorMetadataOf(error: error)["reason"] ?? "AuthError",
                            method: "Broadcast"
                        )
                    )
                }
                if !recovered {
                    throw error
                }

                retryCount += 1

                if retryCount > maxRetries {
                    Logger.error("BROADCAST, Exceeded maximum retry attempts for topic $topic")
                    throw error
                }

                let retryInterval = self.loopRetryDelay(error, Int(self.exponentialBackoff(retryCount: retryCount - 1)))
                try await Task.sleep(nanoseconds: UInt64(retryInterval) * 1_000_000)
            }
        }
    }

    /// Asks `authTokenInjector` for a new token after a 401.
    ///
    /// For a loop, a failure is treated as transient: the previous token is kept and the loop is
    /// still told to retry. Each failure in a row doubles the wait before the injector is called
    /// again (``AuthRefreshBackoff/delayMs(failures:)``); a loop's 401 that arrives sooner skips it,
    /// and the loop's retry waits until then, but at most 5s for it (``loopRetryDelay(_:_:)``). A
    /// one-shot call (`inRetryLoop` false) always calls it and gets its error thrown: the app
    /// retried on purpose, the token API may be back, and the injector's error is how the app learns
    /// why it failed.
    ///
    /// Each 401 makes its own call; they do not join one call, since an injector that never settles
    /// would then hold every later 401 too. A call that settles after a later one already set its
    /// token neither sets its own nor changes the backoff, so an older token never overrides a newer
    /// one, and a call still pending when the client activates again does not override the new
    /// session's token. 401s that arrive together, such as the sync loop's and the Watch streams'
    /// when the token expires, count as one failure.
    ///
    /// - Parameters:
    ///   - reason: The reason from the webhook response.
    ///   - inRetryLoop: Whether a retry loop got the 401.
    /// - Throws: The injector's error, for a one-shot call.
    func refreshAuthToken(reason: String?, inRetryLoop: Bool) async throws {
        guard let authTokenInjector = self.authTokenInjector else {
            return
        }
        if inRetryLoop, self.authRefreshNow() < self.authRefresh.retryAt {
            return
        }

        self.authRefresh.generation += 1
        let generation = self.authRefresh.generation
        let failures = self.authRefresh.failures
        do {
            let token = try await authTokenInjector.getToken(reason: reason)
            if generation > self.authRefresh.tokenGeneration {
                self.authRefresh.tokenGeneration = generation
                self.authHeader.updateToken(token)
                self.authRefresh.failures = 0
                self.authRefresh.retryAt = 0
            }
        } catch {
            Logger.error("[AT] c:\"\(self.key)\" token refresh failed:", error: error)
            if generation > self.authRefresh.tokenGeneration, self.authRefresh.failures == failures {
                self.authRefresh.failures = failures + 1
                self.authRefresh.retryAt = self.authRefreshNow() + AuthRefreshBackoff.delayMs(failures: failures + 1)
            }
            if !inRetryLoop {
                throw error
            }
        }
    }

    internal func publishAuthErrorIfNeeded(error: ConnectError?, attachment: Attachment<Document>?, method: AuthErrorValue.Method) {
        guard let connectError = error, let attachment else { return }
        let rawValue = errorCodeOf(error: connectError)
        guard let code = YorkieError.Code(rawValue: rawValue) else {
            return
        }
        // `ErrPermissionDenied` rides the same event as `ErrUnauthenticated`, but only from
        // PushPull: both mean the server refused this client's writes, and the app needs to tell
        // that apart from a network failure. A watch denial is left out.
        let isDeniedPush = code == .errPermissionDenied && method.isPushPull
        guard code == .errUnauthenticated || isDeniedPush else {
            return
        }

        let reason = errorMetadataOf(error: connectError)["reason"] ?? ""
        attachment.resource.publishAuthErrorEvent(reason: reason, method: method)
    }

    /// Reports whether a response error is the server's stale-epoch signal.
    private func isEpochMismatch(_ error: ConnectError?) -> Bool {
        guard let error else {
            return false
        }
        return YorkieError.Code(rawValue: errorCodeOf(error: error)) == .errEpochMismatch
    }

    private func publishEpochMismatchIfNeeded(error: ConnectError?, attachment: Attachment<Document>?) {
        guard let connectError = error, let attachment else { return }
        let rawValue = errorCodeOf(error: connectError)
        guard let code = YorkieError.Code(rawValue: rawValue), code == .errEpochMismatch else {
            return
        }

        attachment.resource.publishEpochMismatchEvent(method: "PushPull")
    }
}

// MARK: - Channel watch response handling

extension Client {
    @MainActor
    func handleWatchChannelResponse(channelKey: String, response: WatchResponse) {
        guard let channel = getChannelAttachment(channelKey)?.resource else { return }

        switch response.body {
        case .initialization(let initialization):
            for resourceInit in initialization.resourceInits {
                guard case .channelInit(let channelInit) = resourceInit.init_p else { continue }
                if channel.updateSessionCount(Int(channelInit.sessionCount), channelInit.seq) {
                    channel.publish(ChannelPresenceEvent(type: .initialized, count: Int(channelInit.sessionCount)))
                }
            }
        case .event(let watchEvent):
            guard case .channelEvent(let channelWatchEvent) = watchEvent.event, channelWatchEvent.hasEvent else { return }
            let event = channelWatchEvent.event
            switch event.type {
            case .presence:
                if channel.updateSessionCount(Int(event.sessionCount), event.seq) {
                    channel.publish(ChannelPresenceEvent(type: .presenceChanged, count: Int(event.sessionCount)))
                }
            case .broadcast:
                let payload = Payload(jsonData: event.payload)
                channel.publish(
                    ChannelBroadcastEvent(
                        clientID: event.publisher,
                        topic: event.topic,
                        payload: payload,
                        options: nil
                    )
                )
            case .unspecified, .UNRECOGNIZED:
                break
            }
        case .heartbeat: break
        case .none:
            break
        }
    }

    func publishChannelAuthErrorIfNeeded(error: ConnectError?, channel: Channel, method: String) {
        guard let connectError = error else { return }
        let rawValue = errorCodeOf(error: connectError)
        guard let code = YorkieError.Code(rawValue: rawValue), code == .errUnauthenticated else {
            return
        }
        let reason = errorMetadataOf(error: connectError)["reason"] ?? ""
        channel.publish(ChannelAuthErrorEvent(reason: reason, method: method))
    }
}

// MARK: - Channel Methods

public extension Client {
    /**
     * `attachChannel` attaches the given channel to this client.
     *
     * The channel is registered locally and the server is notified on the first
     * ``refreshChannel(_:)`` (the "first-call", carrying `client_key` + `metadata`),
     * which attaches the session and returns its id. There is no longer a dedicated
     * AttachChannel RPC — the lifecycle is consolidated onto RefreshChannel
     * (yorkie 0.7.10). Detach likewise needs no RPC: the server reclaims the session
     * via TTL once heartbeats stop.
     */
    @discardableResult
    func attachChannel(_ channel: Channel) async throws -> Channel {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let clientID = self.id else {
            throw YorkieError(code: .errUnexpected, message: "Invalid client ID! [\(self.id ?? "nil")]")
        }

        guard channel.getStatus() == .detached else {
            throw YorkieError(code: .errNotDetached, message: "\(channel.getKey()) is not detached.")
        }

        channel.setActor(clientID)

        // Register the attachment locally with an empty session id; the first-call
        // refresh below populates it from the server response.
        let attachment = Attachment<Channel>(resource: channel, resourceID: "")
        self.setAttachment(attachment, for: channel.getKey())

        // Forward local broadcasts to the server. The Channel publishes a
        // local-broadcast event when its `broadcast` method is called; here we
        // bridge that event to the Broadcast RPC. `detachInternal` clears this
        // callback so a re-attach does not leave a stale forwarder installed.
        channel.subscribeLocalBroadcast { [weak self, weak channel] event in
            guard let channel else { return }
            let topic = event.topic
            let payload = event.payload
            let errorFn = event.options?.error
            let channelKey = channel.getKey()

            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.broadcast(channelKey, topic: topic, payload: payload, options: event.options)
                } catch {
                    errorFn?(error)
                }
            }
        }

        // Captured before the first suspension point: registering the channel on a client torn
        // down since this attach was requested would leave an attachment nothing detaches.
        let ownsSession = self.captureSession()
        var abandoned = false
        do {
            // First-call refresh attaches the session on the server and populates
            // the session id and session count.
            try await self.refreshChannel(channel)

            guard ownsSession() else {
                abandoned = true
                throw YorkieError(code: .errClientNotActivated,
                                  message: "\(self.key) lost its session while attaching \(channel.getKey())")
            }

            // Detached during the first-call refresh, and possibly attached again since: this
            // attempt no longer holds the key, so it must neither report success nor start a
            // watch loop for whichever attachment does.
            guard (self.attachmentMap[channel.getKey()] as AnyObject?) === attachment else {
                abandoned = true
                throw YorkieError(code: .errNotAttached,
                                  message: "\(channel.getKey()) was detached while attaching")
            }

            // A first-call refresh that returns without a session leaves the channel
            // `.detached`; treat that as a failed attach (the catch below rolls back)
            // so callers never receive a "successful" channel without an active session.
            guard channel.getStatus() == .attached, !(channel.getSessionID()?.isEmpty ?? true) else {
                throw YorkieError(code: .errUnexpected, message: "RefreshChannel did not establish a session for \(channel.getKey())")
            }

            try self.runWatchLoop(channel.getKey())

            // Start heartbeat timer if not already running
            self.startHeartbeatTimer()

            Logger.info("[AP] c:\"\(self.key)\" attaches p:\"\(channel.getKey())\"")

            return channel
        } catch {
            // Roll back the local registration if the first-call attach failed. Only this
            // attempt's attachment goes: a same-key channel attached while the first-call
            // refresh was suspended holds the key now and stays.
            // A newer attachment of this same Channel owns its status now.
            let reattached = self.isChannelReattached(channel.getKey(), replacing: attachment)
            try? self.detachInternal(channel.getKey(), attachment)
            if !reattached {
                channel.setStatus(.detached)
            }
            Logger.error("Failed to attach channel(\(channel.getKey())).", error: error)
            // An abandoned attach is a local lifecycle cancellation, not a server error requiring
            // connection recovery.
            if !abandoned {
                try await self.handleConnectError(error, ownsSession: ownsSession)
            }
            throw error
        }
    }

    /**
     * `detachChannel` detaches the given channel from this client.
     *
     * This is a local cleanup only: there is no DetachChannel RPC. The server
     * reclaims the session via TTL once heartbeats stop (RefreshChannel-only
     * lifecycle, yorkie 0.7.10).
     */
    @discardableResult
    func detachChannel(_ channel: Channel) async throws -> Channel {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        // The key alone is not enough: another Channel of the same key may hold it now
        // (attached again after this one was replaced), and detaching through a stale object
        // must not take that one down.
        guard let attachment = self.getChannelAttachment(channel.getKey()), attachment.resource === channel else {
            throw YorkieError(code: .errNotAttached, message: "\(channel.getKey()) is not attached when \(#function).")
        }

        // NOTE: JS awaits `attachment.waitForSyncComplete()` before tearing down so an
        // in-flight first-call refresh cannot re-create the session after detach. iOS
        // does not need that barrier: `Client`/`Channel` are `@MainActor`, and a refresh
        // suspended at its await re-checks `getChannelAttachment` after resuming (see
        // `refreshChannel`), so it cannot mutate channel state post-detach. The only
        // residue is a server session reclaimed by TTL if detach lands inside the
        // first-call window — heartbeats have already stopped, so it does expire.
        try self.detachInternal(channel.getKey(), attachment)
        channel.setStatus(.detached)

        Logger.info("[DP] c:\"\(self.key)\" detaches p:\"\(channel.getKey())\" (local)")

        return channel
    }

    /**
     * `refreshChannel` sends a heartbeat to keep the channel session alive, and on
     * the first call (when no session id is held yet) attaches the session on the
     * server by carrying `client_key` + `metadata`. It also recovers transparently
     * when the server has reclaimed the session.
     */
    private func refreshChannel(_ channel: Channel) async throws {
        guard let clientID = self.id else {
            return
        }

        guard let attachment = getChannelAttachment(channel.getKey()), attachment.resource === channel else {
            return
        }
        // Captured with the client id the request carries. Both the lifecycle and the attachment
        // are checked before a response is applied: a teardown, or a same-key channel attached
        // since, owns whatever state a late response would write.
        let ownsSession = self.captureSession()
        let ownsAttachment = { @MainActor [weak self] () -> Bool in
            ownsSession() && (self?.attachmentMap[channel.getKey()] as AnyObject?) === attachment
        }

        // First call: no session id yet, so carry `client_key` + `metadata` so the
        // server activates/attaches and returns a session id. The server ignores
        // these fields once a session id is established.
        let isFirstCall = attachment.resourceID.isEmpty

        var refreshRequest = RefreshChannelRequest()
        refreshRequest.clientID = clientID
        refreshRequest.channelKey = channel.getKey()
        refreshRequest.sessionID = attachment.resourceID
        if isFirstCall {
            refreshRequest.clientKey = self.key
            refreshRequest.metadata = self.metadata
        }

        let refreshResponse = await self.yorkieService.refreshChannel(request: refreshRequest, headers: self.authHeader.makeHeader(channel.getFirstKeyPath()))

        // A detach (or deactivate) may have run while the RPC was suspended at the
        // await. Drop late responses/errors so we don't resurrect events on a channel
        // the app considers gone. Mirrors the JS `!deactivating && !isDetaching` guard
        // around both the success and error publishes.
        let stillAttached = ownsAttachment()

        if let error = refreshResponse.error {
            // In particular, an expired old session must not clear the session of an attachment
            // that has since been torn down or replaced.
            guard stillAttached else {
                return
            }
            // The server reclaimed our session (TTL expiry, restart, etc.). Clear the
            // local session id so the next refresh re-enters the first-call branch and
            // re-attaches transparently; do not surface this to the caller.
            if isErrorCode(error, YorkieError.Code.errSessionNotFound.rawValue) {
                Logger.info("[RP] c:\"\(self.key)\" session expired for p:\"\(channel.getKey())\", re-attaching")
                channel.setSessionID("")
                attachment.resourceID = ""
                // Re-attach immediately rather than waiting for the next heartbeat. The
                // retry re-enters as a first-call (session id is now empty); only retry
                // from a heartbeat refresh (`!isFirstCall`) and while still attached, so a
                // failing first-call can't recurse and a detached channel is left alone.
                if !isFirstCall, stillAttached {
                    try await self.refreshChannel(channel)
                }
                return
            }
            // Surface non-recoverable sync errors to channel subscribers so a UI layer
            // can render an error state — but only while still attached, so a detach
            // mid-flight doesn't flash a spurious error. A later successful event
            // implies recovery (there is no separate "recovered" event).
            if stillAttached {
                channel.publish(ChannelSyncErrorEvent(error: error, method: "RefreshChannel"))
            }
            throw self.handleErrorResponse(error, defaultMessage: "Unknown refresh channel error")
        }

        // Tolerate an empty (non-error) heartbeat ack, and drop a late response whose
        // channel was detached while the RPC was in flight.
        guard stillAttached, let message = refreshResponse.message else {
            return
        }

        if isFirstCall, !message.sessionID.isEmpty {
            // Defer the Attached transition until a real session id arrives. An empty
            // one (protocol drift / partial response) leaves the channel Detached so
            // the next tick re-enters the first-call branch instead of flapping.
            channel.setSessionID(message.sessionID)
            attachment.resourceID = message.sessionID
            channel.setStatus(.attached)
        }

        let previousSessionCount = channel.getSessionCount()
        if channel.updateSessionCount(Int(message.sessionCount), 0), channel.getSessionCount() != previousSessionCount {
            channel.publish(ChannelPresenceEvent(type: .presenceChanged, count: channel.getSessionCount()))
        }
        attachment.lastHeartbeatTime = Date().timeIntervalSince1970
    }

    /**
     * `startHeartbeatTimer` starts the periodic heartbeat timer for all attached channels.
     */
    private func startHeartbeatTimer() {
        guard self.channelHeartbeatTimer == nil else {
            return // Timer already running
        }

        self.channelHeartbeatTimer = Timer.scheduledTimer(withTimeInterval: self.channelHeartbeatInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                await self.sendHeartbeats()
            }
        }
    }

    /**
     * `sendHeartbeats` sends heartbeats for all attached channels.
     */
    internal func sendHeartbeats() async {
        for (_, attachment) in self.attachmentMap {
            if let channelAttachment = attachment as? Attachment<Channel> {
                // Only send heartbeats for realtime channels
                if channelAttachment.resource.isRealtime() {
                    let now = Date().timeIntervalSince1970
                    if now - channelAttachment.lastHeartbeatTime >= self.channelHeartbeatInterval {
                        let ownsSession = self.captureSession()
                        do {
                            try await self.refreshChannel(channelAttachment.resource)
                        } catch {
                            Logger.error("Failed heartbeat for channel(\(channelAttachment.resource.getKey())).", error: error)
                            // A heartbeat sent before `deactivate()` can fail after a later `activate()`.
                            // Its error belongs to the old session: handling it could tear down the new
                            // one. yorkie-js-sdk runs the heartbeat in the sync loop, behind its
                            // `deactivating` guard; this timer has none, so check the session instead.
                            guard ownsSession() else {
                                continue
                            }
                            // The heartbeats are a retry loop of their own: in yorkie-js-sdk they run
                            // inside the sync loop, whose errors go through `handleConnectError` as a
                            // loop. Route them the same way, so a 401 refreshes the token (backing off
                            // while the refresh fails) instead of resending the refused token until
                            // the channel session lapses.
                            _ = await self.handleLoopConnectError(error, ownsSession: ownsSession)
                        }
                    }
                }
            }
        }
    }

    /**
     * `syncChannel` manually refreshes the channel count for manual mode channels.
     * Returns the updated count.
     */
    @discardableResult
    func syncChannel(_ channel: Channel) async throws -> Int {
        guard self.isActive else {
            throw YorkieError(code: .errClientNotActivated, message: "\(self.key) is not active")
        }

        guard let attachment = getChannelAttachment(channel.getKey()) else {
            throw YorkieError(code: .errNotAttached, message: "\(channel.getKey()) is not attached")
        }

        let ownsSession = self.captureSession()
        do {
            try await self.refreshChannel(attachment.resource)
        } catch {
            try await self.handleConnectError(error, ownsSession: ownsSession)
            throw error
        }
        return attachment.resource.getSessionCount()
    }
}

/// Tracks what the append-or-compact decision for one document is made from.
struct DocumentPersistState {
    /// Size of the stored snapshot the log is appended to.
    var snapshotBytes: Int
    /// Total size of the appended change log.
    var logBytes: Int
    /// Number of appended changes.
    var changeCount: Int
    /// The highest `clientSeq` already appended, so an edit appends only what is new.
    var lastAppendedClientSeq: UInt32
    /// Set when an append failed, leaving the log with a hole.
    ///
    /// A holed log cannot be replayed, so the next edit writes a fresh snapshot instead of
    /// appending into it. That loses nothing -- a snapshot embeds the whole pending queue --
    /// while appending into a holed log would lose the entire offline session at restore.
    var poisoned: Bool

    /// The subset ``shouldCompact(_:)`` decides from.
    var sizes: PersistState {
        PersistState(snapshotBytes: self.snapshotBytes, logBytes: self.logBytes, changeCount: self.changeCount)
    }
}

/// Offline persistence: the store, the single-active-session lease, and the resume paths
/// that reconcile a restored document with what the server still has.
///
/// Internal rather than private so the tests can drive the persistence chain directly. These
/// are not part of the public API.
extension Client {
    /// Returns the store key under which `docKey` is persisted.
    ///
    /// Scoped by `apiKey/clientKey/docKey` through ``namespaceOf(_:_:_:)``, so the scoping is
    /// injective: a store shared across identities (different apiKey/clientKey) cannot
    /// collide on the bare docKey and hand one identity another's persisted envelope.
    func storeKey(_ docKey: String) -> String {
        namespaceOf(self.apiKey, self.key, docKey)
    }

    /// Returns the session lease name guarding `docKey` for this client.
    func sessionLockName(_ docKey: String) -> String {
        "yorkie-session:" + namespaceOf(self.apiKey, self.key, docKey)
    }

    /// Drops a document's stale persisted state and re-stamps it with this client's actor.
    ///
    /// ``Document/resetForReanchor()`` resets the change id along with everything else, which
    /// clears the actor the attach already assigned. Re-stamping here keeps every reset site
    /// from having to remember that.
    ///
    /// - Parameter doc: The document to re-anchor.
    func reanchor(_ doc: Document) {
        doc.resetForReanchor()
        if let actor = self.actorID ?? self.id {
            doc.setActor(actor)
        }
    }

    /// Hands the session lease to the attachment and starts persisting the document.
    ///
    /// The lease then lives exactly as long as the attachment does. Persistence is driven off
    /// every local change rather than the sync round trip, because what offline persistence
    /// has to survive is precisely the case where no sync ever runs to completion.
    ///
    /// - Parameters:
    ///   - attachment: The attachment taking ownership of the lease.
    ///   - doc: The attached document.
    ///   - lease: The held session lease, if one was taken.
    func installOfflinePersistence(on attachment: Attachment<Document>,
                                   doc: Document,
                                   lease: SessionLockHandle?,
                                   persist: Bool)
    {
        attachment.sessionLockHandle = lease
        guard self.store != nil, persist else {
            return
        }
        attachment.persistsToStore = true

        // Seed the base snapshot now rather than on the first edit. `appendChange` and
        // `saveMeta` are both documented no-ops on a key the store holds nothing for, so a
        // document that is attached and synced but never edited would otherwise persist
        // nothing at all -- and the append path needs a base to append to.
        self.enqueueSnapshotPersist(doc)

        doc.onLocalChange = { [weak self, weak doc] in
            guard let self, let doc else {
                return
            }
            self.enqueuePersist(doc)
        }
    }

    /// Sends the attach request with the document's pack, under ``pushWithPresenceBase(_:build:send:)``.
    ///
    /// - Parameters:
    ///   - request: The attach request. Its change pack is set to the pack that was sent last.
    ///   - doc: The document being attached.
    /// - Returns: The response to the attach that was sent last.
    func sendAttach(_ request: inout Yorkie_V1_AttachDocumentRequest,
                    for doc: Document) async -> ResponseMessage<Yorkie_V1_AttachDocumentResponse>
    {
        let docKey = doc.getKey()
        return await self.pushWithPresenceBase(doc,
                                               build: { Converter.toChangePack(pack: doc.createChangePack()) },
                                               send: { pack in
                                                   request.changePack = pack
                                                   return await self.yorkieService.attachDocument(request: request,
                                                                                                  headers: self.authHeader.makeHeader(docKey))
                                               })
    }

    /// Throws when the session an attach was made in is no longer current.
    ///
    /// - Parameters:
    ///   - ownsSession: The attach's session check.
    ///   - doc: The document being attached.
    /// - Throws: ``YorkieError`` with `errClientNotActivated` when the session was lost.
    func assertOwnsSession(_ ownsSession: @MainActor () -> Bool, attaching doc: Document) throws {
        guard ownsSession() else {
            throw YorkieError(code: .errClientNotActivated,
                              message: "\(self.key) lost its session while attaching \(doc.getKey())")
        }
    }

    /// Re-anchors a document whose resume the server rejected for a stale epoch, and retries
    /// the attach once.
    ///
    /// A restored document whose epoch the server has since compacted past cannot be resumed:
    /// the un-acknowledged changes it carries are anchored to a state the server no longer
    /// has. The persisted state is dropped — surfaced as a data-loss event first, so the app
    /// can decide what to do about the discarded edits — and the retry goes out as a fresh
    /// attach the server can re-anchor from its current snapshot.
    ///
    /// - Parameters:
    ///   - doc: The resumed document the server rejected.
    ///   - request: The attach request, re-packed here with the re-anchored change pack.
    ///   - initialPresence: The presence to seed, since the re-anchor cleared the restored map.
    ///   - disablePresence: Whether presence is disabled, in which case nothing is seeded.
    ///   - ownsSession: Whether the attach's session is still current, checked after the store
    ///     removal suspends and before presence is seeded or the retry is sent.
    /// - Returns: The response to the retried attach.
    /// - Throws: `errClientNotActivated` when the session was lost during the store removal.
    func retryAttachAfterReanchor(doc: Document,
                                  request: inout Yorkie_V1_AttachDocumentRequest,
                                  initialPresence: InitialPresence,
                                  disablePresence: Bool,
                                  ownsSession: @MainActor () -> Bool = { true }) async throws
        -> ResponseMessage<Yorkie_V1_AttachDocumentResponse>
    {
        let docKey = doc.getKey()
        Logger.warning("[AD] c:\"\(self.key)\" stale epoch on resume of d:\"\(docKey)\"; re-anchoring")
        doc.publishLocalChangesDroppedEvent(reason: .epochReanchor, changes: doc.getPendingChangeStructs())
        self.reanchor(doc)
        try? await self.store?.remove(docKey: self.storeKey(docKey))
        // Seeding presence and the retry belong to the session the attach was made in.
        try self.assertOwnsSession(ownsSession, attaching: doc)

        // The retry is a fresh attach, so it needs the initial presence the resume path
        // skipped. Without this the client attaches with no presence entry at all: peers
        // never see it in `others` and its cursor is invisible until the app happens to set
        // presence again.
        if !disablePresence {
            do {
                try doc.update { _, presence in
                    initialPresence.apply(to: presence)
                }
            } catch {
                // Not fatal to the retry, but never silent: the same input fails loudly on a
                // normal attach, and a client that attaches with no presence entry is
                // invisible to its peers.
                Logger.warning("[AD] c:\"\(self.key)\" d:\"\(docKey)\" could not seed presence on re-anchor: \(error)")
            }
        }

        // Plain `sendAttach`, not the stale-releasing one: a response lost here leaves an orphan that the next attach heals.
        return await self.sendAttach(&request, for: doc)
    }

    /// Discards a resumed document's persisted state when the server purged the document
    /// it was anchored to.
    ///
    /// If the server collected or deleted the document while this client was offline, attach
    /// mints a fresh empty one under a new document id with the server sequence back at 0.
    /// Restoring the persisted snapshot on top of that would present un-pushed edits against
    /// an unrelated document, so the purge is detected — by a changed document id, or by a
    /// server sequence that regressed to 0 while the local snapshot was non-empty — and the
    /// persisted state is dropped instead, surfaced as a data-loss event rather than left to
    /// corrupt the attach.
    ///
    /// Call before ``Document/applyChangePack(_:)``, while the document still carries the
    /// restored checkpoint and document id this compares against.
    ///
    /// - Parameters:
    ///   - doc: The resumed document.
    ///   - pack: The change pack from the attach response, not yet applied.
    ///   - documentID: The document id the server returned for this attach.
    ///   - disableGC: The attach's garbage-collection opt-out, restated after a reset.
    ///   - disablePresence: The server-fixated presence gating, restated after a reset.
    ///   - ownsSession: Whether the attach's session is still current. Checked after the store
    ///     removal suspends; the document is already reset by then.
    /// - Throws: `errClientNotActivated` when the session was lost during the store removal.
    /// - Returns: `true` when the state was purged and dropped, `false` when it was left as it is.
    @discardableResult
    func dropPurgedOfflineState(doc: Document,
                                pack: ChangePack,
                                documentID: String,
                                disableGC: Bool,
                                disablePresence: Bool,
                                ownsSession: @MainActor () -> Bool = { true }) async throws -> Bool
    {
        let persistedDocID = doc.getDocID()
        let idChanged = persistedDocID.isEmpty == false && documentID != persistedDocID
        let seqRegressed = doc.checkpoint.getServerSeq() > 0 && pack.getCheckpoint().getServerSeq() == 0
        guard idChanged || seqRegressed else {
            return false
        }

        Logger.warning("[AD] c:\"\(self.key)\" server purged d:\"\(doc.getKey())\" " +
            "(document id or server seq reset); dropping persisted offline state")
        doc.publishLocalChangesDroppedEvent(reason: .documentPurged, changes: doc.getPendingChangeStructs())
        // Reset before the removal suspends, as `retryAttachAfterReanchor` does: once the
        // stored copy is gone and the drop is announced, the document must not keep the purged
        // state, or a later attach of it resumes from nothing and sends the dropped changes.
        self.reanchor(doc)
        // Restated because the reset cleared them along with the rest of the local state.
        doc.setDisableGC(disableGC)
        doc.setDisablePresence(disablePresence)
        try? await self.store?.remove(docKey: self.storeKey(doc.getKey()))
        // A teardown that finished during the removal owns the document now, so the lost
        // session's attach response must not be applied to it.
        try self.assertOwnsSession(ownsSession, attaching: doc)
        return true
    }

    /// Takes the session lease and restores any stored copy of `doc`, before its change pack
    /// is built.
    ///
    /// The lease is acquired before any restore or RPC, so a second session fails fast rather
    /// than driving sync against a shared checkpoint. A client without a store does none of
    /// this and keeps the previous behaviour entirely.
    ///
    /// - Parameter doc: The document being attached.
    /// - Returns: The held lease, and whether a stored copy was restored.
    /// - Throws: ``YorkieError`` with `errInvalidArgument` when another session holds the lease.
    func prepareOfflineResume(for doc: Document) async throws
        -> (handle: SessionLockHandle?, didRestore: Bool, canPersist: Bool)
    {
        var acquired: SessionLockHandle?
        var restored = false
        var canPersist = true
        if let store = self.store {
            guard let handle = await self.sessionLock.acquire(name: self.sessionLockName(doc.getKey())) else {
                throw YorkieError(
                    code: .errDocumentOpenElsewhere,
                    message: "document \"\(doc.getKey())\" is already open in another session under offline "
                        + "persistence; only one active session per document is allowed to avoid silent edit loss"
                )
            }
            acquired = handle

            // Restore the persisted document so its un-acknowledged local changes are
            // re-pushed by the attach below. A stored copy belonging to a different actor is
            // discarded rather than adopted, since its changes are not ours to re-push.
            // A read that fails is not the same as a key that is absent. Treating it as absent
            // would attach fresh and then let the first local change overwrite the very
            // envelope that could not be read -- destroying un-pushed edits because of a
            // transient storage error. The attach still proceeds, since failing it outright
            // would make a document unusable over a read glitch, but this session does not
            // persist, so whatever is stored survives for a session that can read it.
            var loaded: StoredDoc?
            do {
                loaded = try await store.load(docKey: self.storeKey(doc.getKey()))
            } catch {
                Logger.warning("[Store] could not read \(doc.getKey()) (\(error)); attaching fresh and not " +
                    "persisting this session, so the unreadable copy is left intact")
                canPersist = false
                loaded = nil
            }

            if let stored = loaded {
                let bytes = stored.snapshot
                do {
                    try doc.restoreFromBytes(bytes)
                    await self.replayAppendedLog(stored, into: doc, snapshot: bytes, store: store)
                    restored = true
                } catch {
                    // An envelope that cannot be restored is unusable, but it must never abort
                    // this attach or poison every later one: drop it and fall through to a fresh
                    // attach. Classified by error code, not by error type: every structural
                    // failure in the envelope decoder is a ``YorkieError`` too, so testing the
                    // type would report a truncated file as someone else's store.
                    let isActorMismatch = (error as? YorkieError)?.code == .errActorMismatch
                    let reason: LocalChangesDroppedValue.Reason = isActorMismatch ? .actorMismatch : .restoreFailed
                    Logger.warning("[Store] persisted state for \(doc.getKey()) unusable (\(reason.rawValue)): \(error)")
                    // Recovered from the stored bytes, not from `doc`: the restore failed, so
                    // `doc` never took on the persisted changes and would report none.
                    let dropped = (try? Document.fromBytes(key: doc.getKey(), bytes: bytes).getPendingChangeStructs()) ?? []
                    doc.publishLocalChangesDroppedEvent(reason: reason, changes: dropped)
                    // Deliberately no reset here. `restoreFromBytes` is all-or-nothing and
                    // threw before touching `doc`, so there is nothing of the stored copy to
                    // undo — and `doc` may carry the caller's own edits, made before attach,
                    // which a reset would destroy. Only the unusable stored entry goes.
                    try? await store.remove(docKey: self.storeKey(doc.getKey()))
                }
            }
        }

        return (acquired, restored, canPersist)
    }

    /// Replays the appended log onto a document just restored from its snapshot, after
    /// checking the log actually backs the header it is stored with.
    ///
    /// Deliberately non-throwing: see the note in the body.
    ///
    /// - Parameters:
    ///   - stored: The loaded entry.
    ///   - doc: The document, already restored from `snapshot`.
    ///   - snapshot: The snapshot bytes, used to undo the header if the log cannot back it.
    ///   - store: The configured store.
    private func replayAppendedLog(_ stored: StoredDoc,
                                   into doc: Document,
                                   snapshot: Data,
                                   store: DocStore) async
    {
        // Two watermarks, because the log answers two questions.
        //
        // The *snapshot* watermark says which entries the snapshot already contains, so
        // everything above it must be replayed to bring the root forward. It is read before
        // the header is applied, since the header describes the server's position and not
        // the snapshot's contents.
        //
        // The *ack* watermark says which of those the server has already taken, so only
        // entries above it are queued for push.
        // Nothing below may throw out of this function. By the time it runs, the snapshot has
        // already restored successfully and `doc` is about to be mutated; letting a failure
        // escape would reach the attach handler, which reports `restoreFailed` and DELETES
        // the stored entry -- destroying a snapshot that restored perfectly well, and the
        // un-pushed edits inside it, because one log entry was bad. A corrupt log says
        // nothing about the snapshot, so every failure below falls into the same
        // discontinuity repair: keep the snapshot, drop the log, say what was lost.
        //
        // The document's own counter joins the max, because it is the highest `clientSeq`
        // this client has MINTED -- and a minted sequence is never replayable, whether the
        // snapshot contains it or it was lost. It normally ties the other two (the counter
        // equals the last pending entry, or the checkpoint when the queue is empty), so it
        // only leads for a base a prior run of ``discardAppendedLog(for:snapshot:store:dropped:ackedWatermark:)``
        // rewrote: that repair persists the snapshot with the acked counter carried forward,
        // deliberately ahead of the snapshot's own checkpoint. Without it, the next edit
        // appended after such a repair starts above `watermark + 1` and the contiguity guard
        // below discards it (yorkie-js-sdk#1377).
        let carried = (try? doc.getPendingChangesAfter(0)) ?? []
        let snapshotWatermark = Swift.max(carried.last?.clientSeq ?? 0,
                                          doc.checkpoint.getClientSeq(),
                                          doc.changeID.getClientSeq())

        if let meta = stored.meta {
            do {
                try doc.restoreMetaFromBytes(meta)
            } catch {
                Logger.warning("[Store] persisted header for \(doc.getKey()) is unreadable (\(error)); " +
                    "keeping the snapshot")
                // The log is discarded with the header, so report what it held -- but only
                // the entries above the watermark. An unreadable header says nothing about
                // whether the entries decode, so an empty event would under-report; listing
                // the whole log would over-report, because everything at or below the
                // watermark survives inside the snapshot being kept, and an app re-applying
                // those would duplicate them.
                let lostEntries = stored.changes.filter { $0.clientSeq > snapshotWatermark }
                let lost = (try? Converter.fromChanges(lostEntries.map { try PbChange(serializedBytes: $0.bytes) })) ?? []
                // Meta never applied, so `doc`'s checkpoint is still exactly the snapshot's own --
                // the same position `snapshotWatermark` already reflects. Handing it over as the
                // acked watermark makes the repair's counter carry a no-op here, which is correct:
                // there is no acked header position beyond the snapshot to carry forward.
                await self.discardAppendedLog(for: doc, snapshot: snapshot, store: store, dropped: lost,
                                              ackedWatermark: doc.checkpoint.getClientSeq())
                return
            }
        }

        let ackedWatermark = doc.checkpoint.getClientSeq()
        let fresh = stored.changes.filter { $0.clientSeq > snapshotWatermark }

        // The header is only trustworthy as far as the log backs it. If the entries between
        // the snapshot and the acked checkpoint are missing -- an evicting store, a partial
        // quota failure, a lossy backend -- then restoring with that header yields a root
        // without those changes and a checkpoint that stops the server from ever resending
        // them. An empty log is the same case.
        //
        // The counter is the second position the header carries, and the log has to reach
        // *it*, not merely the checkpoint. The two differ whenever an edit is minted while a
        // sync is in flight: the response acks N while the header records a counter of N+1.
        // Losing only that trailing entry leaves the log reaching N -- enough to satisfy the
        // checkpoint -- while the replay keeps the counter at N+1 over a root that holds N.
        // The next edit then mints N+2, a gap the server rejects on every push from then on.
        // That is not `errEpochMismatch`, so nothing re-anchors and the document never syncs
        // again (yorkie-js-sdk#1355).
        //
        // Read after the header is applied, so it is the header's counter rather than the
        // snapshot's. With no header this cannot trip: the snapshot's own counter is already
        // folded into `snapshotWatermark` above, so `headerWatermark` never leads the
        // watermark the log is measured against.
        let headerWatermark = Swift.max(ackedWatermark, doc.changeID.getClientSeq())
        let lastReplayable = fresh.last?.clientSeq ?? snapshotWatermark
        let backsTheHeader = lastReplayable >= headerWatermark

        guard fresh.isEmpty == false || backsTheHeader == false else {
            return
        }

        // The run has to be contiguous. A hole -- a failed append -- cannot be pushed,
        // because the server rejects a `clientSeq` gap, so replaying it would produce a
        // document that never syncs again.
        // `&+` rather than `+`: these values come from an app-implemented `DocStore`, and a
        // store that breaks the ascending contract -- or a corrupted entry carrying
        // `UInt32.max` -- would trap on overflow and crash `attach()` instead of taking the
        // repair path below. A wrapped value simply fails the comparison, which is the
        // outcome the repair is for.
        let contiguous = fresh.enumerated().allSatisfy { index, change in
            index == 0 || change.clientSeq == fresh[index - 1].clientSeq &+ 1
        }
        let startsAtWatermark = fresh.isEmpty || fresh[0].clientSeq == snapshotWatermark &+ 1

        // Decoded in its own step: a corrupt log entry must take the same repair path as a
        // discontinuous one, not escape as a snapshot failure.
        let droppedChanges = (try? Converter.fromChanges(fresh.map { try PbChange(serializedBytes: $0.bytes) }))

        guard backsTheHeader, contiguous, startsAtWatermark, droppedChanges != nil else {
            Logger.warning("[Store] persisted change log for \(doc.getKey()) is not replayable from clientSeq " +
                "\(snapshotWatermark &+ 1); keeping the snapshot")
            await self.discardAppendedLog(for: doc, snapshot: snapshot, store: store,
                                          dropped: droppedChanges ?? [], ackedWatermark: ackedWatermark)
            return
        }

        do {
            try doc.restoreAppendedChanges(fresh, ackedClientSeq: ackedWatermark)
        } catch {
            // The replay itself failed partway, so `doc` may hold some of the log. The
            // snapshot re-restore below is what puts it back to a known state.
            Logger.warning("[Store] replaying the change log for \(doc.getKey()) failed (\(error)); " +
                "keeping the snapshot")
            await self.discardAppendedLog(for: doc, snapshot: snapshot, store: store,
                                          dropped: droppedChanges ?? [], ackedWatermark: ackedWatermark)
        }
    }

    /// Keeps the snapshot and throws the appended log away, reporting what was lost.
    ///
    /// Reported rather than thrown, because what is lost is the *log*, not the envelope --
    /// and the event exists to say so. Routing it through the generic restore failure would
    /// hand the app the snapshot's pending changes (often none), call it an actor mismatch,
    /// and delete a snapshot that restored perfectly well.
    ///
    /// - Parameters:
    ///   - doc: The document to repair.
    ///   - snapshot: The snapshot bytes to re-restore from.
    ///   - store: The configured store.
    ///   - dropped: The appended changes the repair is discarding, reported on the event.
    ///   - ackedWatermark: The header's acked checkpoint, read before this repair undid it --
    ///     the position to carry the `clientSeq` counter forward to.
    private func discardAppendedLog(for doc: Document,
                                    snapshot: Data,
                                    store: DocStore,
                                    dropped: [Change],
                                    ackedWatermark: UInt32) async
    {
        doc.publishLocalChangesDroppedEvent(reason: .logDiscontinuity, changes: dropped)

        // Undo the header. It described a position the log cannot back, so keeping it would
        // leave the document claiming content its root does not have -- and the server would
        // never resend it. Re-restoring from the snapshot bytes returns checkpoint, changeID
        // and epoch to what the snapshot itself carries, which the server *can* resume from.
        var rebased = snapshot
        do {
            try doc.restoreFromBytes(snapshot)

            // ...except the counter, which is not a claim about content. The header's
            // *checkpoint* names sequences the server has already taken, and the snapshot's
            // counter can be below it: a snapshot at counter 3 under a header that acked 7.
            // Minting 4..7 again gets them skipped as duplicates on push, and the next ack --
            // whose clientSeq covers them -- drops them from the pending queue as pushed. New
            // edits lost with no event, which is the one outcome this whole repair exists to
            // avoid.
            //
            // The acked checkpoint, not the header's counter. The server validates continuity
            // from the position it holds, so the next change has to be its clientSeq plus
            // one; the counter can lead that (an edit minted while a sync was in flight), and
            // it is exactly the entry that lead came from that the log has lost. Resuming at
            // the counter would mint past the server's position and wedge every later push on
            // `ErrInvalidClientSeq` (yorkie-js-sdk#1377).
            doc.advanceClientSeqTo(ackedWatermark)

            // Rewrite the base from the *repaired* document, which clears the log with it.
            // Re-serializing rather than writing `snapshot` straight back is what makes the
            // counter correction survive: `saveSnapshot` drops the meta blob that held the
            // acked position, and the original envelope's change id still carries the
            // snapshot's pre-ack counter -- so persisting it would reproduce this very repair
            // (and its silent clientSeq reuse) on the next reload.
            //
            // Re-serializing cannot smuggle the rejected header back in. `restoreFromBytes`
            // just above returned root, presences, checkpoint, epoch, docID and the pending
            // queue to what the snapshot carries, so `toBytes` re-emits that same envelope;
            // the counter is the one field that differs, and advancing it is the whole point.
            rebased = try doc.toBytes()
        } catch {
            // The document is now half-replayed under a header the log cannot back, while the
            // store is about to be re-based to the snapshot. Nothing here can put it right, so
            // say so loudly rather than leave the two silently disagreeing until the next
            // attach re-reads the store. `rebased` still holds the original snapshot bytes --
            // whichever step failed, `doc`'s in-memory state cannot be trusted enough to
            // re-serialize, so the store is re-based to what is known good instead.
            Logger.error("[Store] could not re-restore \(doc.getKey()) from its snapshot after discarding the " +
                "change log (\(error)); the in-memory document may disagree with the store until it is reattached")
        }

        // Removing the entry instead of rewriting it would discard a snapshot that restored
        // perfectly well.
        try? await store.saveSnapshot(docKey: self.storeKey(doc.getKey()), bytes: rebased)
    }

    /// Drops everything offline persistence held for a document that is no longer attached.
    ///
    /// The stored copy is removed before the lease is released, so no other session can
    /// resume a copy that is about to be deleted.
    ///
    /// - Parameters:
    ///   - doc: The document leaving this client.
    ///   - attachment: Its attachment, holding the session lease.
    func releasePersistence(for doc: Document, attachment: Attachment<Document>?) async {
        // Order matters in both directions. Quiescing first stops new writes and lets the
        // in-flight one finish, so the removal below cannot be undone by a save landing after
        // it -- detach queues one itself, by clearing presence. Releasing the lease last means
        // no other session can start resuming a copy that is about to be deleted.
        await self.quiescePersistence(for: doc)
        // Dropped with the stored entry: a later attach of the same key must start from a
        // fresh base write rather than appending against sizes that describe a snapshot the
        // store no longer holds.
        self.persistStates.removeValue(forKey: self.storeKey(doc.getKey()))
        if let store = self.store {
            do {
                try await store.remove(docKey: self.storeKey(doc.getKey()))
            } catch {
                // Logged rather than swallowed, but the lease is still released below. Holding
                // it until the removal succeeds would strand it -- ``SessionLock`` has no
                // recovery API, so a lease never released locks the document key out of every
                // later session for the lifetime of the process, which is strictly worse than
                // the envelope outliving the detach. A stale envelope is not silently trusted
                // either: the actor guard, the epoch check and the purge guard all screen it on
                // the next resume.
                Logger.warning("[Store] could not remove \(doc.getKey()) on release (\(error)); " +
                    "a later session may find a stale copy and will re-validate it")
            }
        }
        await self.releaseLease(of: attachment)
    }

    /// Resolves the polling interval for an attachment.
    ///
    /// - Parameters:
    ///   - requested: The caller's explicit interval, if any.
    ///   - syncMode: The attachment's sync mode.
    /// - Returns: The requested interval, else the default for polling mode and 0 otherwise.
    func resolvePollInterval(_ requested: TimeInterval?, _ syncMode: SyncMode) -> TimeInterval {
        if let requested {
            return requested
        }
        return syncMode == .polling ? self.defaultPollingInterval : 0
    }

    /// Seeds the initial presence on a document being attached.
    ///
    /// - Parameters:
    ///   - doc: The document to seed.
    ///   - presenceData: The presence to set.
    ///   - lease: The session lease already held for this attach, released if seeding fails.
    /// - Throws: Whatever the update throws, after letting the lease go.
    func seedInitialPresence(_ doc: Document, _ initialPresence: InitialPresence, lease: SessionLockHandle?) async throws {
        do {
            try doc.update { _, presence in
                initialPresence.apply(to: presence)
            }
        } catch {
            // Seeding can throw on schema validation or a size limit. The lease is already
            // held and nothing downstream will release it, so let it go here rather than
            // locking the document key out for the lifetime of the process.
            await lease?.release()
            throw error
        }
    }

    /// Releases every held session lease and stops persisting every attached document.
    ///
    /// Used on deactivate, which ends this client's claim on all of its documents at once.
    ///
    /// - Parameter ownsSession: Whether the session being ended is still the current one. Each
    ///   release can suspend, and once the client has been torn down and activated again, the
    ///   documents left in the snapshot may be attached to the new session, so the walk stops.
    func releaseAllSessions(ownsSession: @MainActor () -> Bool) async {
        // The same set teardown walks, so a document a same-key attach evicted from
        // `attachmentMap` still gives its lease back. Walked until a pass finds nothing new: an
        // attach can register, taking a lease, while a release suspends, and the teardown that
        // follows this call synchronously would otherwise drop it with the lease still held.
        var released = Set<ObjectIdentifier>()
        while true {
            let pending = self.attachmentsToTearDown().compactMap { $0.attachment as? Attachment<Document> }
                .filter { !released.contains(ObjectIdentifier($0)) }
            guard !pending.isEmpty else {
                return
            }
            for attachment in pending {
                guard ownsSession() else {
                    return
                }
                released.insert(ObjectIdentifier(attachment))
                await self.releaseSession(for: attachment.resource, attachment: attachment)
            }
        }
    }

    /// Stops persisting `doc` and releases its session lease, leaving the stored copy intact.
    ///
    /// The teardown for a document this client stops driving without giving it up — a
    /// deactivate, or a document the server reports as removed mid-sync. The stored copy
    /// stays: it holds un-pushed changes a later session is meant to resume, which is the
    /// whole point of persisting it. Only the paths that deliberately discard a document
    /// (``detach(_:)``, ``remove(_:)``) also drop the stored bytes.
    ///
    /// - Parameters:
    ///   - doc: The document this client stops persisting.
    ///   - attachment: Its attachment, holding the session lease.
    func releaseSession(for doc: Document, attachment: Attachment<Document>?) async {
        await self.quiescePersistence(for: doc)
        await self.releaseLease(of: attachment)
    }

    /// Tears down offline persistence for a document that stays attached: stops persisting it,
    /// waits for a write already queued, and removes the stored copy and its tracked state.
    ///
    /// The lease is kept. ``resync(_:discardLocalChanges:initialPresence:)`` calls this before it
    /// empties the queue, so no log keeps the refused changes to replay after the re-anchor.
    ///
    /// - Parameter doc: The document whose persisted state is dropped.
    func discardPersistedState(for doc: Document) async {
        await self.quiescePersistence(for: doc)
        let key = self.storeKey(doc.getKey())
        self.persistStates.removeValue(forKey: key)
        do {
            try await self.store?.remove(docKey: key)
        } catch {
            Logger.warning("[Store] could not remove \(doc.getKey()) before resync (\(error)); " +
                "the re-attach will re-validate whatever is left")
        }
    }

    /// Stops persisting `doc` and waits for any write already queued for it to finish.
    ///
    /// - Parameter doc: The document to stop persisting.
    func quiescePersistence(for doc: Document) async {
        doc.onLocalChange = nil
        let key = self.storeKey(doc.getKey())
        if let pending = self.persistTasks.removeValue(forKey: key) {
            await pending.value
        }
    }

    /// Releases an attachment's session lease, if it holds one.
    ///
    /// - Parameter attachment: The attachment giving up its lease.
    func releaseLease(of attachment: Attachment<Document>?) async {
        await attachment?.sessionLockHandle?.release()
        attachment?.sessionLockHandle = nil
    }

    /// Persists the document's restorable envelope, when a store is configured.
    ///
    /// Failures are logged rather than thrown: losing a persisted copy must not fail the edit
    /// that triggered it, and the next local change will try again.
    func persistToStore(_ doc: Document) async {
        guard let store = self.store else {
            return
        }
        let key = self.storeKey(doc.getKey())

        // No tracked state means the base snapshot was never written -- the attach path
        // seeds it. Writing one here rather than appending into a key the store holds
        // nothing for, which both shipped stores treat as a silent success.
        guard var state = self.persistStates[key] else {
            await self.writeBaseSnapshot(doc, key: key, store: store)
            return
        }

        // A previous append failed, so the log has a hole and cannot be replayed. A fresh
        // snapshot loses nothing -- it embeds the whole pending queue -- while appending
        // into a holed log would lose the entire offline session at restore.
        if state.poisoned {
            await self.writeBaseSnapshot(doc, key: key, store: store)
            return
        }

        do {
            // Driven off the pending queue rather than an event payload, so a coalesced or
            // missed notification cannot silently drop a change.
            let pending = try doc.getPendingChangesAfter(state.lastAppendedClientSeq)
            for change in pending {
                try await store.appendChange(docKey: key, change: change)
                state.lastAppendedClientSeq = change.clientSeq
                state.logBytes += change.bytes.count
                state.changeCount += 1
            }
            self.persistStates[key] = state
        } catch {
            state.poisoned = true
            self.persistStates[key] = state
            Logger.warning("[Store] failed to append a change for \(doc.getKey()) (\(error)); the log now has a " +
                "hole, so the next local change re-snapshots instead of appending into it")
            return
        }

        if shouldCompact(state.sizes) {
            await self.writeBaseSnapshot(doc, key: key, store: store)
        }
    }

    /// Writes a full snapshot and resets the log accounting for `key`.
    ///
    /// This is both the base write and the repair: `saveSnapshot` drops the appended log
    /// and the stored header atomically, so the snapshot it leaves is self-contained.
    ///
    /// - Parameters:
    ///   - doc: The document to serialize.
    ///   - key: Its store key.
    ///   - store: The configured store.
    func writeBaseSnapshot(_ doc: Document, key: String, store: DocStore) async {
        do {
            // Both reads happen before the write is awaited, so they describe the same
            // instant. Reading `carried` afterwards would let a change minted while the
            // store was writing be counted as already embedded in a snapshot taken before
            // it -- and it would then never be appended, losing that edit outright.
            // The watermark is resolved HERE, with the snapshot, not after the write. The
            // empty-queue fallback reads the checkpoint, and a sync can advance that while
            // the store write is suspended: a snapshot taken at cp=N, an edit N+1 pushed and
            // acked mid-write, and the watermark would come back N+1 for a snapshot that
            // does not contain N+1. The append then finds nothing after it, `logIsBehind` is
            // false because they are equal, and the edit is in neither place. `client.ts`
            // builds this state synchronously, before the write, for the same reason.
            let snapshot = try doc.toBytes()
            let carried = try doc.getPendingChangesAfter(0)
            let watermark = carried.last?.clientSeq ?? doc.checkpoint.getClientSeq()
            try await store.saveSnapshot(docKey: key, bytes: snapshot)
            // Anchored at the highest pending `clientSeq` the snapshot already embeds:
            // appending those again would restore them twice, once from the envelope and
            // once from the log.
            self.persistStates[key] = DocumentPersistState(
                snapshotBytes: snapshot.count,
                logBytes: 0,
                changeCount: 0,
                lastAppendedClientSeq: watermark,
                poisoned: false
            )
        } catch {
            // Leave the state poisoned rather than absent, so the next local change tries a
            // snapshot again instead of appending into a key whose base write never landed.
            var state = self.persistStates[key] ?? DocumentPersistState(
                snapshotBytes: 0, logBytes: 0, changeCount: 0, lastAppendedClientSeq: 0, poisoned: true
            )
            state.poisoned = true
            self.persistStates[key] = state
            Logger.warning("[Store] failed to persist \(doc.getKey()): \(error)")
        }
    }

    /// Records the post-sync header, leaving the snapshot and the appended log alone.
    ///
    /// The log is deliberately not trimmed here. It does two jobs: it holds un-pushed
    /// changes so they survive a reload, and it is the delta between the snapshot and the
    /// document's current content. Dropping acknowledged entries serves the first and
    /// destroys the second, because nothing brings the snapshot forward on a push-ack -- the
    /// content would then exist in neither place while the persisted `serverSeq` claims the
    /// server has it.
    ///
    /// - Parameter doc: The document whose header to record.
    func saveMetaToStore(_ doc: Document) async {
        guard let store = self.store else {
            return
        }
        do {
            try await store.saveMeta(docKey: self.storeKey(doc.getKey()), bytes: doc.metaToBytes())
        } catch {
            Logger.warning("[Store] failed to record the header for \(doc.getKey()): \(error)")
        }
    }

    /// Undoes the attachment state an attach had set up before it failed.
    ///
    /// The setup after the RPC can still throw — the watch loop, the initialization wait timing
    /// out, the `initialRoot` update — and by then the attachment owns the session lease and the
    /// document is persisting. Left in place behind a thrown attach, that holds the lease for the
    /// process lifetime and keeps writing for a document the caller believes is not attached.
    ///
    /// The attachment is the one the attempt registered, not whatever the key holds: a same-key
    /// resource may have taken the key since, and that one stays.
    ///
    /// - Parameters:
    ///   - doc: The document whose attach failed.
    ///   - attachment: The attachment the attempt registered, or `nil` if it failed before that.
    func rollBackFailedAttach(_ doc: Document, attachment: Attachment<Document>?) async {
        guard let attachment else {
            return
        }
        // A teardown that already cancelled the attachment has stopped its persistence, and the
        // document's persistence hook may belong to an attach made since, possibly by another
        // client. Only this attachment's own lease is left to give back.
        if attachment.cancelled {
            await self.releaseLease(of: attachment)
        } else {
            await self.releaseSession(for: doc, attachment: attachment)
        }
        // Releasing the session can suspend. A teardown, or a detach, that ran meanwhile has
        // already detached the document (cancelling this attachment), and the status may since
        // belong to an attach by another client. Until then the document is still this
        // attempt's, even when a same-key resource has taken the key.
        let stillOwned = !attachment.cancelled
        try? self.detachInternal(doc.getKey(), attachment, resetsDocument: stillOwned)
        // The attach may have published `.attached` before the step that failed. A caller that
        // retries must find the document detached, not rejected with `errNotDetached`.
        if stillOwned, doc.status == .attached {
            doc.applyStatus(.detached)
        }
    }

    /// Waits for every queued persist to finish.
    ///
    /// Exists for tests, which otherwise have no way to observe the end of a chain that is
    /// deliberately fire-and-forget on the editing path.
    func drainPersists() async {
        for task in self.persistTasks.values {
            await task.value
        }
    }

    /// Queues a persist of `doc`, behind any persist of the same document already in flight.
    ///
    /// Writes for one document are chained rather than fired independently. A caller's
    /// ``DocStore`` may do real I/O, so two unordered writes can complete out of order and
    /// leave the store holding the older envelope — losing exactly the edits persistence
    /// exists to keep. Serializing per key makes the last write win the way it reads.
    ///
    /// - Parameter doc: The document to persist.
    /// Queues a header write of `doc`, behind any persist of the same document already in
    /// flight.
    ///
    /// Shares ``enqueuePersist(_:)``'s per-key chain: a header write and a snapshot write
    /// race the same entry, so they have to be ordered against each other and not merely
    /// against their own kind.
    ///
    /// - Parameter doc: The document whose header to record.
    func enqueueMetaPersist(_ doc: Document) {
        self.enqueueStoreWrite(doc) { client, doc in
            // `poisoned` is re-read here rather than at the call site: an append already
            // queued can fail after the sync chose this branch but before this write runs,
            // and a header landing over a holed log costs the un-pushed edits their pending
            // status until the server resends them.
            let key = client.storeKey(doc.getKey())
            let state = client.persistStates[key]

            // A header write is only safe while the log actually holds everything the
            // checkpoint covers. Two ways it does not:
            //
            // - the log has a hole, so the change that failed to append lives only in memory;
            // - an append was still queued when the sync drained the change it was going to
            //   read. `persistToStore` reads the pending queue when its chained task runs,
            //   not when the edit happened, so a sync completing first leaves the change in
            //   neither the snapshot nor the log while `lastAppendedClientSeq` stays behind.
            //
            // Writing the header either way records a `serverSeq` past content the store does
            // not hold, and the server will not resend a change it has already taken. The
            // restore guard does catch it and falls back to the snapshot, but that costs the
            // un-pushed edits their pending status -- a snapshot here avoids it entirely.
            //
            // In healthy operation `lastAppendedClientSeq` is never below the checkpoint, so
            // this is an invariant check rather than a live branch.
            let logIsBehind = (state?.lastAppendedClientSeq ?? 0) < doc.checkpoint.getClientSeq()
            if state?.poisoned == true || logIsBehind, let store = client.store {
                await client.writeBaseSnapshot(doc, key: key, store: store)
            } else {
                await client.saveMetaToStore(doc)
            }
        }
    }

    /// Queues a full snapshot write of `doc`, bypassing the append path.
    ///
    /// Used where the log cannot represent what has to be persisted: a pull, whose remote
    /// content never enters the local-only log, and a push-ack on a holed log.
    ///
    /// - Parameter doc: The document to snapshot.
    func enqueueSnapshotPersist(_ doc: Document) {
        self.enqueueStoreWrite(doc) { client, doc in
            guard let store = client.store else {
                return
            }
            await client.writeBaseSnapshot(doc, key: client.storeKey(doc.getKey()), store: store)
        }
    }

    func enqueuePersist(_ doc: Document) {
        self.enqueueStoreWrite(doc) { await $0.persistToStore($1) }
    }

    /// Chains one store write for `doc` behind any write of the same document already in
    /// flight.
    ///
    /// - Parameters:
    ///   - doc: The document being written.
    ///   - write: The write to run once the chain reaches it.
    private func enqueueStoreWrite(_ doc: Document, _ write: @escaping (Client, Document) async -> Void) {
        let key = self.storeKey(doc.getKey())
        let previous = self.persistTasks[key]
        let task = Task { [weak self] in
            await previous?.value
            guard let self else {
                return
            }
            await write(self, doc)
        }
        self.persistTasks[key] = task
        Task { [weak self] in
            await task.value
            guard let self, self.persistTasks[key] == task else {
                return
            }
            self.persistTasks.removeValue(forKey: key)
        }
    }
}

// MARK: - Unregistered attachments

extension Client {
    fileprivate static let alreadyAttachedMessage = try? NSRegularExpression(pattern: "try attaching ([0-9a-fA-F]+) to ([0-9a-fA-F]+)")

    /// The document id of the attachment the server refused to duplicate, or `nil` when `refusal`
    /// is not that refusal, cannot be parsed, or names another client.
    ///
    /// The refusal reads `try attaching <documentId> to <clientId>: document already attached` and
    /// carries no structured id, so the message is the only source. It is trusted only when it
    /// names `clientID`, and no id is ever guessed: anything else (including the
    /// `client(<id>) attaches <id>: ...` variant) surfaces the original error.
    func staleAttachmentDocumentID(refusal: Error?, clientID: String) -> String? {
        guard let error = refusal as? ConnectError,
              errorCodeOf(error: error) == YorkieError.Code.errDocumentAlreadyAttached.rawValue
        else {
            return nil
        }
        let message = error.message ?? ""
        let range = NSRange(message.startIndex..., in: message)
        guard let match = Self.alreadyAttachedMessage?.firstMatch(in: message, range: range),
              let docRange = Range(match.range(at: 1), in: message),
              let clientRange = Range(match.range(at: 2), in: message)
        else {
            Logger.debug("Cannot read the document id from the already-attached refusal: \(message)")
            return nil
        }
        guard String(message[clientRange]) == clientID else {
            Logger.debug("The already-attached refusal names another client: \(message)")
            return nil
        }
        return String(message[docRange])
    }

    /// Best-effort detach of an attachment the server holds for this client while the client has
    /// no registration for it: no presence clear, no changes, `removeIfNotAttached` off.
    ///
    /// The pack carries `serverSeq` (the attach response's when it arrived, else the initial
    /// checkpoint, which makes the server pull from the start for nothing) and the initial version
    /// vector, which the server drops with the client's row on detach. The key stays in
    /// `orphanDetachingDocs` until the request settles, even when this call gave up on it at the
    /// timeout. Never throws, never deactivates the client, and is skipped when the session it
    /// belongs to is gone (a deactivation detached everything it held). It also runs for a
    /// cancelled attach: the request is made by a task the cancellation does not reach.
    ///
    /// - Returns: `true` when the server no longer holds the attachment (detached, or already
    ///   not attached).
    @discardableResult
    func detachUnregisteredAttachment(docKey: String,
                                      clientID: String,
                                      documentID: String,
                                      serverSeq: Int64,
                                      ownsSession: @MainActor () -> Bool) async -> Bool
    {
        guard ownsSession() else {
            return false
        }

        var request = DetachDocumentRequest()
        request.clientID = clientID
        request.documentID = documentID
        request.removeIfNotAttached = false
        request.changePack = Converter.toChangePack(pack: ChangePack(
            key: docKey,
            checkpoint: Checkpoint(serverSeq: serverSeq, clientSeq: 0),
            isRemoved: false,
            changes: [],
            versionVector: VersionVector.initial
        ))
        let headers = self.authHeader.makeHeader(docKey)

        self.orphanDetachingDocs.insert(docKey)
        let race = OrphanDetachRace()
        return await withCheckedContinuation { continuation in
            race.continuation = continuation
            race.rpc = Task { @MainActor in
                let response = await self.yorkieService.detachDocument(request: request, headers: headers)
                self.orphanDetachingDocs.remove(docKey)
                var released = response.error == nil
                if let error = response.error {
                    released = errorCodeOf(error: error) == "ErrDocumentNotAttached"
                    Logger.debug("Releasing the unregistered attachment of \(docKey) failed: \(error)")
                }
                race.finish(released)
            }
            race.timer = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(self.orphanDetachTimeout * 1_000_000_000))
                guard !Task.isCancelled else {
                    return
                }
                // Gives up waiting; the request keeps the key guarded until it settles.
                race.finish(false)
            }
        }
    }

    /// Sets the `initialRoot` keys the document does not have yet, then clears the undo/redo
    /// stacks so that those setup operations are not reachable via undo.
    func seedInitialRoot(_ doc: Document, _ initialRoot: [String: JSONValuable?]?) throws {
        let crdtObject = doc.getRootObject()
        if let initialRoot {
            try doc.update { root, _ in
                for key in initialRoot.keys where !crdtObject.has(key: key) {
                    root.set(key: key, value: initialRoot[key])
                }
            }
        }
        doc.clearHistory()
    }

    /// Whether an attach, or the cleanup detach of one, holds `key`.
    func isAttachInFlight(_ key: String) -> Bool {
        self.attachingDocs.contains(key) || self.orphanDetachingDocs.contains(key)
    }

    /// Sends the attach. When it is refused because the server still holds an attachment of the key
    /// for this client, detaches that one and sends the attach again -- once, so a second refusal
    /// surfaces as it is. (An older server answers a duplicate attach with `ErrClientNotFound`
    /// instead, so this does not apply there.) Any other response, and a session that ended
    /// meanwhile, is returned as it is.
    func sendAttachReleasingStale(_ request: inout Yorkie_V1_AttachDocumentRequest,
                                  for doc: Document,
                                  clientID: String,
                                  ownsSession: @MainActor () -> Bool) async -> ResponseMessage<Yorkie_V1_AttachDocumentResponse>
    {
        let response = await self.sendAttach(&request, for: doc)
        guard let documentID = self.staleAttachmentDocumentID(refusal: response.error, clientID: clientID),
              await self.detachUnregisteredAttachment(docKey: doc.getKey(), clientID: clientID,
                                                      documentID: documentID, serverSeq: 0, ownsSession: ownsSession),
              ownsSession()
        else {
            return response
        }
        return await self.sendAttach(&request, for: doc)
    }

    /// Detaches what the server registered for an attach that then failed on the client, when its
    /// response had arrived (`attachment` is `nil` otherwise). Nothing else would ever detach it,
    /// and every later attach of the key by this client would be refused. Sent while the key is
    /// still marked in flight, so no attach of it can interleave.
    func releaseOrphanedAttachment(_ attachment: (documentID: String, serverSeq: Int64)?, docKey: String,
                                   clientID: String, ownsSession: @MainActor () -> Bool) async
    {
        guard let attachment else {
            return
        }
        await self.detachUnregisteredAttachment(docKey: docKey, clientID: clientID,
                                                documentID: attachment.documentID,
                                                serverSeq: attachment.serverSeq, ownsSession: ownsSession)
    }
}

/// Resolves a cleanup detach for whichever comes first, the response or the timeout.
@MainActor
private final class OrphanDetachRace {
    var continuation: CheckedContinuation<Bool, Never>?
    var rpc: Task<Void, Never>?
    var timer: Task<Void, Never>?

    func finish(_ value: Bool) {
        guard let continuation else {
            return
        }
        self.continuation = nil
        self.timer?.cancel()
        continuation.resume(returning: value)
    }
}
