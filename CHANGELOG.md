# Changelog

All notable changes to Yorkie iOS SDK will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), and Yorkie iOS SDK adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

This file was reconstructed from the project's [GitHub Releases](https://github.com/yorkie-team/yorkie-ios-sdk/releases).

## [v0.7.33] - 2026-12-30

> **Behavioural change — `activate()` recovers from a refused token by itself.** When the server refuses the token, `activate()` now asks `authTokenInjector` for a new one and sends the request once more, as `attach` has done since 0.7.30. A second refusal, or an error from the injector, is thrown, and so is any other failure of either request, such as a lost connection. An app that called `activate()` again after a 401 can drop that.

> **Not ported.** The React provider recovery of yorkie-js-sdk#1595, the `<yorkie-presence>` icons (yorkie-js-sdk#1591) and the examples (yorkie-js-sdk#1590) are JS-only and touch no SDK source. The devtools changes (yorkie-js-sdk#1592, yorkie-js-sdk#1597) are not ported either: they rework the browser panel and how the JS SDK records for it, and the iOS recorder keeps its current behaviour, dropping the oldest events once a recording is full.

### Added

- Attach app-defined events to a change in `Document.update`. `update(_:_:)` takes `UpdateOptions(message:events:)`, and a server with the `change-events` capability (yorkie v0.7.33) delivers each event through the project's `DocumentChangeEvent` event webhook once it stores the change. Check `Document.supportsChangeEvents` first: without the capability the update is refused. Delivery is best effort, and an undo or a redo does not send the events again in https://github.com/yorkie-team/yorkie-ios-sdk/pull/288
- Export `isRetryableError(_:)`, which tells whether a failed one-shot call such as `activate()` or `attach(_:_:_:)` may succeed if the app calls it again later (yorkie-js-sdk#1595) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/288

### Fixed

- Refresh the auth token and resend `ActivateClient` once when the server refuses it (yorkie-js-sdk#1595) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/288
- Keep the sync loop running after a request times out. It used to stop while the client stayed active, so later edits were no longer pushed on their own. A broadcast that times out is now retried too, up to its `maxRetries` in https://github.com/yorkie-team/yorkie-ios-sdk/pull/288
- Keep the live session when two `activate()` calls overlap. The one that answered last used to replace the client id, and documents attached in between stopped syncing in https://github.com/yorkie-team/yorkie-ios-sdk/pull/288

## [v0.7.32] - 2026-12-30

> **Not ported.** The `@yorkie-js/widgets` `<yorkie-counter>` (yorkie-js-sdk#1584) and `<yorkie-presence>` (yorkie-js-sdk#1587) elements are browser Custom Elements in a JS-only package and touch no SDK source.

### Added

- Expose `serverSeq` and `epoch` on `RevisionSummary`. They locate the state a revision was taken at (yorkie#2450 in yorkie v0.7.32), so a server can pass them to the Admin API `ListChanges` to list the changes made since. Both are `0` for revisions created by servers before v0.7.32, which means no anchor in https://github.com/yorkie-team/yorkie-ios-sdk/pull/287

## [v0.7.31] - 2026-12-24

> **Behavioural change — append order after a removed tail.** An `append` (and `moveLast`) made after this replica has seen the tail of an array removed now anchors on the last live element instead of on the removed one, so it lands before a concurrent, older insert at that slot: `["a", "b", "e", "y"]` instead of `["a", "b", "y", "e"]`. Where such an append lands next to a concurrent insert therefore depends on the version of the client that made it (the JS SDK and the Go server and SDK order it like this from 0.7.31). Replicas still converge on one order.

> **Behavioural change — stale by-ID calls.** `moveBefore`, `moveAfter`, `moveFront` and `moveLast` of an element this replica has seen removed, and a repeated `remove(byID:)` of one, now produce nothing instead of an operation that a peer which already collected the element cannot apply. `remove(byID:)` still returns the element it holds. A previous element that was seen removed, passed to `insertAfter` or `moveAfter`, now resolves to the nearest live element before it, and `insertAfter`, `insertIntegerAfter` and `splice` now anchor a previous element that was moved on its current slot instead of its first, dead, slot.

> **Not ported.** The `@yorkie-js/widgets` `<yorkie-comments>` element (yorkie-js-sdk#1581) is a browser Custom Element in a JS-only package and touches no SDK source.

### Fixed

- Do not anchor `append`, `moveLast`, `insertAfter`, `insertIntegerAfter`, `splice` and the moves on slots this replica has seen removed. `append` and `moveLast` anchored on the last node, which can be a tombstone or a dead position slot; a peer or the server that had already collected it failed with `child not found` (yorkie#2443). `setValue` (`ArraySet`) on a moved element still names the element's first slot, as in yorkie-js-sdk, so yorkie#2443 is not fully resolved. A move of a concurrent loser now stamps its dead slot with the winning move, so every replica agrees on when it may be collected. Behaves as yorkie-js-sdk 0.7.31 (yorkie-js-sdk#1580) and server 0.7.31 (yorkie#2445); the wire format is unchanged in https://github.com/yorkie-team/yorkie-ios-sdk/pull/286

## [v0.7.30] - 2026-12-08

> **Not ported.** Sending the last local change before a keepalive deactivate (yorkie-js-sdk#1572) is not applicable: iOS has no keepalive `deactivate` or `detach` (a browser `fetch` option for `pagehide` and the back/forward cache), so there is no teardown that races the last detach.

### Fixed

- Retry attach once after refreshing an expired auth token. A long-lived client replaces its token only when a request is refused, so an idle client, or one whose device slept, used to fail its next attach with the 401 and leave the retry to the app. `attach` now resends its RPC once under the new token. The injector's rejection and a second 401 are thrown as before. `detach`, `remove`, `sync` and `deactivate` still rethrow in https://github.com/yorkie-team/yorkie-ios-sdk/pull/284

## [v0.7.29] - 2026-11-27

> **Behavioural change — remote Increase.** A pulled change whose Increase carries a value that is not a primitive, or a delta the counter refuses (for example a string), is now skipped with a warning instead of failing the whole pack and holding the checkpoint, as the Go server and the JS SDK do. A local `update`, undo and redo still throw, and an Increase whose target is missing or is not a counter still fails for every source. A non-primitive value in a local `update` or undo now throws `errInvalidArgument` instead of `errUnexpected`.

> **Behavioural change — Double counter delta.** A counter now applies a Double delta that a JS peer sends (for example `increase(1.5)`): it is truncated toward zero and wrapped at the counter width, as Go and JS do, and a NaN or infinite delta is a no-op. Before, such a change failed the pack. `IncreaseOpInfo.value` is the delta truncated toward zero and wrapped to 64 bits; for an Int32 counter given a delta outside the int32 range it is not the change in the counter's value, so read the counter. `JSONCounter.increase(value:)` with a Double no longer crashes the process for a NaN, an infinity or a value outside the counter's range: a finite value is truncated toward zero and wrapped at the counter width, as Go does, and a NaN or an infinite value is logged and ignored (Go panics, JS throws).

> **Not ported.** The devtools `activeTab` fix (#1558) touches no SDK source. A presence value that is not JSON (#1559) needs no change: iOS keeps presence values as raw wire strings and decodes them lazily with a raw-text fallback, so this release only adds tests that pin it.

### Added

- Add a SwiftUI Chat example ported from the JS React chat example (yorkie-js-sdk#1557): channels, messages, emoji reactions, threads, presence with typing, and an offline switch using `SyncMode.manual`, in a room that an iOS and a JS client can share in https://github.com/yorkie-team/yorkie-ios-sdk/pull/283

### Fixed

- Make `Document.toJSON()` return valid JSON for any document: an apostrophe is no longer written as `\'`, other control characters are written as `\u00XX`, object keys are escaped, and a NaN or infinite Double is written as `null`. A text with `'` (for example "don't") could not be parsed by a JSON parser before in https://github.com/yorkie-team/yorkie-ios-sdk/pull/283
- Stop `JSONArray.elements()` from ending at a counter, text or tree element, which it now yields as its wrapper (`JSONCounter`, `JSONText`, `JSONTree`), and stop plain iteration of a `JSONArray` from ending at a null element, which it now yields as `NSNull()`, so the elements after them are visited in https://github.com/yorkie-team/yorkie-ios-sdk/pull/283
- A document attached again under a key the client attached before (and a restored document the server purged) now keeps its own presence (the iOS part of yorkie-team/yorkie-js-sdk#1568) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/283
- Skip a remote Increase that cannot apply, with a warning, instead of failing the pack in https://github.com/yorkie-team/yorkie-ios-sdk/pull/283
- Apply a Double delta to a plain counter as the Go and JS SDKs do in https://github.com/yorkie-team/yorkie-ios-sdk/pull/283
- Stop `JSONCounter.increase(value:)` from crashing on a NaN, infinite or out-of-range Double in https://github.com/yorkie-team/yorkie-ios-sdk/pull/283

## [v0.7.28] - 2026-11-26

> **Behavioural change — YSON reserved keys.** A document whose data holds an object key in the `__yson_` namespace (for example `__yson_type`) now parses as plain data and keeps that key, instead of being read as a type marker (mis-typed, or rejected with `invalid YSON <marker> format`). Hand-written JSON in the marker shape, with no `Int(...)`-style constructor behind it, is therefore plain data too.

> **Behavioural change — YSON attrs and duplicate keys.** The YSON parser now matches the JS SDK in two places it used to differ. (1) A Tree node's `attrs` with non-string values, and an array-valued `attrs` on a Text or Tree node, are kept instead of dropped; read them from the new `rawAttrs` property of `YSONTextNode` and `YSONTreeNode`. `attrs` is unchanged for string-only attrs, but a Tree node whose attrs hold any non-string value now gives the string-valued subset (possibly empty, `[:]`) instead of `nil` (`rawAttrs` has everything). In Tree attrs and array-valued Text attrs, a constructor that is valid is typed and one that is invalid (for example `Int(1.5)`) keeps its raw value instead of failing the parse, without untyping its valid siblings. `treeToXML` skips attributes that are not strings. (2) A key that is repeated in one object now keeps its LAST value, as `JSON.parse` does; it used to keep the first.

> **Not ported.** The example apps, pointer-ink and agent-harness changes, and the JS CI hardening in 0.7.28 touch no SDK source. The JS `__proto__` hardening has no Swift counterpart: a Swift dictionary has no prototype, so `__proto__` is already an ordinary key.

### Fixed

- Keep an object key in YSON's `__yson_` namespace from being read as a type marker in https://github.com/yorkie-team/yorkie-ios-sdk/pull/282
- Keep Tree attrs with non-string values and array-valued Text and Tree attrs when parsing YSON, and add `rawAttrs` to read them in https://github.com/yorkie-team/yorkie-ios-sdk/pull/282
- Keep the last value of a key that is repeated in a YSON object in https://github.com/yorkie-team/yorkie-ios-sdk/pull/282

## [v0.7.27] - 2026-11-18

> **Behavioural change — channel detach.** Detaching through a `Channel` object that a newer `Channel` of the same key has replaced now throws `errNotAttached` instead of detaching the newer one, as the Go and JS SDKs do. `deactivate()` also tears down an attachment that a same-key attach displaced, so its Watch stream no longer outlives the client.

> **Not ported.** `deactivate({ keepalive: true })` is a browser-only option (fetch `keepalive` for `pagehide` / back-forward cache) and has no iOS counterpart; the session and attachment ownership guards that change introduced are ported. The restored default export of `@yorkie-js/sdk` is JS packaging only.

### Fixed

- Keep a channel that is re-attached while an earlier detach of its key is still pending in https://github.com/yorkie-team/yorkie-ios-sdk/pull/281
- Let a late `errClientNotFound` or `errClientNotActivated` deactivate only the session its request belonged to, and fail an attach that loses its session with `errClientNotActivated` (the iOS part of yorkie-team/yorkie-js-sdk#1522) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/281
- Reject `styleByPath(path)` for a path that names no node in https://github.com/yorkie-team/yorkie-ios-sdk/pull/281
- Stop a torn-down attachment's watch stream from reconnecting under a same-key successor in https://github.com/yorkie-team/yorkie-ios-sdk/pull/281

## [v0.7.26] - 2026-11-05

> Requires a Yorkie server v0.7.26 or later (one that includes yorkie-team/yorkie#2310). Upgrade every server node first, and do not roll the server back once clients of this SDK are connected: an older server drops the removal ledger these clients rely on when it re-encodes a document. Clients of earlier releases can still disagree with this one when an undo meets a concurrent deletion of the same text, or when an undo reverses a Tree style that both overwrote and added attributes.

> **Behavioural change — token refresh.** When `authTokenInjector` throws after a 401, the sync loop, Watch streams and broadcast retries keep the previous token and back off (1s doubling to 30s, jittered; a loop's retry waits at most 5s for it) instead of retrying at once. One-shot calls (`attach`, `detach`, `remove`, `sync`, the first `broadcast` try, ...) now throw the injector's error, where iOS used to swallow it and throw the original `errUnauthenticated`. `deactivate()` refused with a 401 whose refresh also fails stops the client locally and throws the injector's error. Channel heartbeats and `syncChannel(_:)` now refresh the token on a 401 as well.

> **Behavioural change — malformed restore spans.** A Text restore span without `created_at`, or whose range does not cover its content, is now rejected when decoded (as the JS SDK and the server do) instead of being clamped. The server has rejected such a span on push since restore spans were introduced (v0.7.13), so a stored change never carries one.

> **Storage note.** Snapshots gain `TextNode.removal_events`. A piece of text removed by two concurrent deletions that nobody undoes is no longer collected, and counts toward the document size checked against its limit.

### Changed

- Keep syncing through a failed token refresh, backing off while it fails in https://github.com/yorkie-team/yorkie-ios-sdk/pull/280

### Fixed

- Keep Text undo converging through GC with a smaller ledger protocol in https://github.com/yorkie-team/yorkie-ios-sdk/pull/280
- Keep attributes on the span a reversed insertion records in https://github.com/yorkie-team/yorkie-ios-sdk/pull/280
- Keep both halves of a combined Tree style on the wire in https://github.com/yorkie-team/yorkie-ios-sdk/pull/280
- Skip a remote change this SDK cannot apply, as Go does in https://github.com/yorkie-team/yorkie-ios-sdk/pull/280
- Keep a peer's presence when its watch stream unwatches in https://github.com/yorkie-team/yorkie-ios-sdk/pull/280
- Qualify `Document` in `YorkieDevtoolsUI` so the package builds with the Xcode 27 SDK in https://github.com/yorkie-team/yorkie-ios-sdk/pull/280

## [v0.7.25] - 2026-10-14

> Requires a Yorkie server v0.7.25 or later. Upgrade every server node first, and do not roll the server back below v0.7.25 once clients of this SDK are connected: a presence patch stored by an older server is served as an unspecified change, and every client fails the pulls that include it.

> **New public API (additive).** `Client.resync(_:discardLocalChanges:initialPresence:)`, `Document.isMintable`, `ClientOptions.watchHeartbeatInterval`, `WriteRejectedEvent` / `WriteRejectedValue` with `Document.subscribeWriteRejected(_:)`, `DocEventType.writeRejected` and `LocalChangesDroppedValue.Reason.writeDenied`. The new enum cases break an app that switches exhaustively over `DocEventType` or `LocalChangesDroppedValue.Reason`; add a `default` branch.

> **Behavioural change — refused writes.** A push the server refuses with `ErrDocumentSizeExceedsLimit` or `ErrChangeTooLarge` is no longer retried: the document is parked, other documents keep syncing, and a `WriteRejectedEvent` is published. An `ErrPermissionDenied` on PushPull now also publishes an `AuthErrorEvent`. Use `Client.resync` to discard the refused changes and re-anchor the document in place.

> **Behavioural change — pre-attach edits.** With a generated client key, edits made before `attach` are re-issued to the client's actor on attach, so positions or element ids taken before attach no longer resolve afterwards.

> **Behavioural change — Watch heartbeats.** The client asks the server for a heartbeat every 20 seconds on an idle Watch stream, and reconnects a stream that stays silent for three advertised intervals.

> **Storage note.** Offline persistence stores a pending presence patch as a full presence, and keeps the undo/redo mark of a queued change as a local-only field of its stored bytes. Neither reaches the wire.

### Added

- Recover a document in place after the server refuses its writes in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Reconnect a Watch stream that goes silent past the server heartbeat in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Ask the server for Watch heartbeats at a chosen interval in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279

### Changed

- Send presence as a patch when the server advertises presence-patch in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279

### Fixed

- Re-issue pre-attach tickets to the client's actor on attach in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Drop a pull already in flight when switching to push-only in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Report a remote split where it landed, not where it was asked for in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Stop the split-sibling cascade at a sibling the editor saw alive in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Identify the local user with `getActorID()` in the examples in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Stop retrying a push the server will never accept in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Skip a Tree restore span with a text parent in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Refuse a merge that would move a node under itself in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Resolve the index before a text that follows an element in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Send the content of an Object or Array value set or added by an operation, so an undo that restores one reaches peers intact in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Do not send the session id as the Watch actor, and send no actor on a channel Watch, as the JS SDK does in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Push a copy of an appended Text, Counter or Tree, so edits made through its handle in the same update no longer diverge from peers or count twice in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279
- Keep syncing the other documents when one explicit `Client.sync()` fails in https://github.com/yorkie-team/yorkie-ios-sdk/pull/279

## [v0.7.24] - 2026-10-08

> Requires a Yorkie server v0.7.24 or later: the protos are synced with Go (new schema-only fields: `ChangePack.capabilities`, `restore_mode` on Set/Add/ArraySet, `revived_at` on every element, `channel_session_ttl`), and several tree and GC fixes mirror the server's.

> **Behavioural change — `Document.update` surfaces a failed root pass.** When applying a local change to the root threw, the error was swallowed (`try?`) and the change ID advanced anyway. It now throws, as the JS SDK does, and the burned lamport is never reissued.

> **Behavioural change — UTF-16 surrogate pairs.** `JSONText` and `JSONTree` edit and style calls reject an index that splits a surrogate pair (`errInvalidArgument`). `JSONTree` methods throw; `JSONText.edit`/`setStyle` keep their non-throwing style and return `nil`/`false`. Tree `toXML` now quotes every attribute value (`bold="true"`) and escapes keys and values.

> **Behavioural change — GC waits for the successor.** A tombstone is kept until the node after it is causally stable (the successor barrier), so `garbageLength` can stay higher for a while after a sync.

> **Behavioural change — events and errors.** A local change or undo/redo now publishes its `LocalChangeEvent` whenever an operation ran, even when it reports no position (a style over text only, a remove of an absent attribute), as the JS SDK does. A remote change that cannot be applied now surfaces as `errChangeApplyFailed`, naming the document, the change and the operation, with the original error's code and message.

> **Storage note.** The offline-persistence store key and session-lock name now escape `/` and `%` in the API key, client key and document key, so two identities can no longer collide. Documents stored under a key containing those characters are not found after upgrading.

### Added

- Warn when offline persistence is used without a client key in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Report where Tree undo and redo landed in their OpInfo in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Let a document choose its undo/redo depth (`DocumentOptions.maxUndoDepth`, default 50; a value below 1 falls back to the default) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278

### Changed

- Name the change and operation that cannot be applied in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Sync the protos with Go and harden crafted tree payloads in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Reject indexes that split a UTF-16 surrogate pair in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278

### Fixed

- Order concurrent splits of one boundary by ticket in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Make docSize agree with a rebuild (issue #1383, part 3) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Guard empty-text anchors and reset the clone on failed applies in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Fix clientSeq rewind, leaked sizeInGC record, tombstone removedAt in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Burn the lamport when a change's root pass throws in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Fix losing ElementRHT values against tombstones in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Drop snapshots in push-only mode but keep the push ack in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Take a push-only response as a push ack only, so GC does not purge tombstones unpulled changes anchor on in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Port three tree convergence fixes from the Go SDK in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Port three GC correctness fixes from the Go SDK in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Read a double without writing to the buffer it shares, and read a short fixed-width or boolean payload as JS does instead of crashing; a dedup counter keeps its wire value when its HLL payload is rejected in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Re-point operations at the elements a redo split re-creates in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Read Text.normalizePos from the index tree instead of the chain in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Make `setActor` overridable through an `Operation` existential, so a TreeEdit operation re-stamps its split tickets in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278
- Snapshot a restored Tree node for its OpInfo when the edit is made, so a restored subtree reports each node once in https://github.com/yorkie-team/yorkie-ios-sdk/pull/278

## [v0.7.23] - 2026-10-01

> Requires a Yorkie server v0.7.23 or later: six of these mirror [yorkie v0.7.23](https://github.com/yorkie-team/yorkie/releases/tag/v0.7.23) one for one, because the defects were in shared CRDT logic.

> **Wire change — string attributes are stored as themselves.** A style value that is an ordinary string is now stored and sent raw (`color="red"` sends `red`, as the server stores it) instead of JSON-encoded. A string that is itself a JSON document (`"1"`, `"true"`) keeps its quotes. Apps reading attribute values (`StyleOpInfo`/`EditOpInfo.attributes`, `JSONTreeElementNode.attributes`, `CRDTTextValue.getAttributes()`) now receive `red` where they received `"red"`; booleans and numbers are unchanged. An iOS client older than this release drops such a value when it renders the document, so upgrade every client together.

> **Behavioural change — a style lands on concurrently deleted text.** `canStyle` no longer reads removal state, so a style concurrent with a deletion is applied on every replica. Undoing the style and then the deletion brings the text back without the attributes it carried. The server and every SDK have to be on v0.7.23 for replicas to agree.

> **Behavioural change — attribute sizes.** An attribute is charged for its logical value in UTF-8 bytes, matching the server, so documents with string or non-ASCII attributes measure differently against `maxSizeLimit`.

### Fixed

- Stop splitByPath and mergeByPath from duplicating content in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Charge live only for the tree sizes it was actually holding in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Report a split's boundary growth to undo/redo reconciliation in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Give a split's copied tree attribute tombstone its own place in GC in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Recreate a restored node tombstoned, and carry a text attribute's removal flag in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Charge an attribute to live only while it is the live value in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Stop canStyle reading removal state, and charge a tombstone's style in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Keep the newer tombstone when a tree node is removed twice, as the JS SDK and server do in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Stop encoding the text head sentinel into a snapshot, which added an empty node on every offline-persistence round trip in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Measure the mergeByPath boundary in UTF-16 units, so a merge after an emoji no longer cuts the left text in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277
- Read an empty version vector as local when deleting text, as the JS SDK and server do, so such a deletion is no longer dropped in https://github.com/yorkie-team/yorkie-ios-sdk/pull/277

## [v0.7.22] - 2026-09-22

> Requires a Yorkie server v0.7.22 or later: three of these are the client halves of fixes shipping with [yorkie v0.7.22](https://github.com/yorkie-team/yorkie/releases/tag/v0.7.22).

> **Behavioural change — documents measure larger.** `ElementRHT.set` now stamps `movedAt` on the member it stores, as the JS SDK has always done. `getMetaUsage` counts `movedAt`, so every object member had been costing one `timeTicketSize` (24 bytes) less than in the JS SDK. `docSize` is what `Document.update` measures against `maxSizeLimit`, so iOS was accepting documents the JS SDK rejects; an app sitting close to the limit may begin to hit it.

> **Known gap — the persist budget is not ported.** Upstream guards every snapshot write with `maxPersistBytes`/`maxPersistMillis` and disables persistence with an event when a document exceeds them. iOS has no such guard, so a sync that pulls re-serializes the whole document with no ceiling and no way for an app to opt out. That is a stall proportional to document size on each pulling sync of a large document, not a correctness problem, and it is tracked separately.

> **Breaking — a new `LocalChangesDroppedValue.Reason` case.** `logDiscontinuity` is added to that public enum, so an app with an exhaustive `switch` over `Reason` will no longer compile until it handles the new case. It is reported when a restore keeps the snapshot but cannot replay the appended change log.
>
> **Breaking — `DocStore` changed shape.** Offline persistence is now a snapshot plus an append-only change log rather than one opaque blob. `load` returns `StoredDoc?` instead of `Data?`, `save` becomes `saveSnapshot`, and `appendChange` and `saveMeta` are new. Apps using the default `MemoryDocStore` are unaffected; an app with its own `DocStore` must be updated.

### Changed

- Persist offline changes incrementally instead of re-snapshotting in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Bump dependencies to fix 79 Dependabot security alerts (JS-only; npm packages have no iOS counterpart) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276

### Fixed

- Validate the restore log against meta's counter, not its checkpoint in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Reject malformed YSON constructor argument lists in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Fix docSize accounting for elements removed before registration in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Anchor ElementRHT.set eviction on the occupant's positionedAt in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Accept an object literal when inserting into an array, which previously threw `errUnimplemented` in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Register the position node an array move abandons on the clone as well as the root, so their `docSize` agree in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Restore correctly when an object is removed and undone after a garbage collection has run in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Stop `CRDTText` counting the sentinel head node, which made an empty Text measure 24 bytes larger than in the JS SDK in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276
- Drop changes the restored header says the server already has, so a resume cannot re-push an acknowledged `clientSeq` in https://github.com/yorkie-team/yorkie-ios-sdk/pull/276

## [v0.7.21] - 2026-09-21

> Pairs with [yorkie v0.7.21](https://github.com/yorkie-team/yorkie/releases/tag/v0.7.21), which fixes the server half of the same element-identity problem (yorkie#1978, yorkie#1980). A document already carrying an unresolvable collection entry keeps its size charged to `gc` until it is deregistered: the guard skips such a member rather than dropping it.

### Fixed

- Keep a client syncing when a restore duplicates an element identity, and stop `arr[i] = x` from growing the document without bound in https://github.com/yorkie-team/yorkie-ios-sdk/pull/275

## [v0.7.20] - 2026-09-18

> Requires a Yorkie server v0.7.20 or later. Offline resume depends on the server accepting a re-pushed change pack against a persisted checkpoint and epoch, and on stable-actor watch (yorkie#1969, yorkie#1970).

> **Behavioural change.** A document's actor is now the server-supplied stable actor rather than the client's session id, so peers in `Document.getPresences()` and the client ids in watched/unwatched events are keyed by it. An app that used `Client.id` to identify itself among peers must use `Client.getActorID()`. Because the actor also breaks ties between concurrent edits, and a stable actor is derived from the client key rather than being time-ordered, the winner of a tie no longer follows client creation order.

### Added

- Add offline local persistence (serialize, store, resume, multi-tab) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/274

### Fixed

- Reject duplicate attach of the same key on one client in https://github.com/yorkie-team/yorkie-ios-sdk/pull/274

## [v0.7.19] - 2026-09-15

- Replace YSON regex preprocessor with a string-aware scanner in https://github.com/yorkie-team/yorkie-ios-sdk/pull/273

## [v0.7.18] - 2026-09-15

- Anchor RGATreeList.insert on the last node's position identity (no-op on iOS; `insert` already anchors on `positionCreatedAt`, guarded by a parity test) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/272
- Recover style ranges collapsed by a merge at the from anchor in https://github.com/yorkie-team/yorkie-ios-sdk/pull/272
- Relink insertion chain when restore recreates a purged fragment in https://github.com/yorkie-team/yorkie-ios-sdk/pull/272
- Reject integers outside the int64 range (no-op on iOS; `PrimitiveValue` typing makes the JS bug unrepresentable, guarded by a parity test) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/272

## [v0.7.17] - 2026-09-14

- Count a removed container's descendants in the GC total in https://github.com/yorkie-team/yorkie-ios-sdk/pull/271

## [v0.7.16] - 2026-08-25

> Requires a Yorkie server v0.7.16 or later. The tree node identity rules below are a wire contract shared with the server (yorkie#1927, yorkie#1929); against an older server a tree undo/redo can abort a sync with `ErrInvalidArgument: offset out of range` instead of degrading.

- Keep a tree position resolvable when two nodes claim one ID in https://github.com/yorkie-team/yorkie-ios-sdk/pull/270
- Stamp merge-bound inserts and filter style-range interlopers in https://github.com/yorkie-team/yorkie-ios-sdk/pull/270
- Stop undo and element splits from reusing a node's identity in https://github.com/yorkie-team/yorkie-ios-sdk/pull/270

## [v0.7.15] - 2026-08-21

- Make Tree restore split-aware for concurrent overlapping undo in https://github.com/yorkie-team/yorkie-ios-sdk/pull/269
- Wrap Int counter result in both increase branches in https://github.com/yorkie-team/yorkie-ios-sdk/pull/269

## [v0.7.14] - 2026-08-19

- Add identity-preserving restore for Tree undo/redo in https://github.com/yorkie-team/yorkie-ios-sdk/pull/268
- Recreate purged text runs in order on restore, not reversed in https://github.com/yorkie-team/yorkie-ios-sdk/pull/268
- Keep style ranges from crossing a concurrent merge anchor in https://github.com/yorkie-team/yorkie-ios-sdk/pull/268
- Flatten chained merge to converge an anchored concurrent insert in https://github.com/yorkie-team/yorkie-ios-sdk/pull/268
- Move tombstones with merge to preserve tree RGA anchors in https://github.com/yorkie-team/yorkie-ios-sdk/pull/268
- Promote out-of-int32 integers to Long in Primitive (no-op on iOS; `Int32` typing makes the JS bug unrepresentable, guarded by a parity test) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/268

## [v0.7.13] - 2026-08-18

- Identity-preserving restore for Text undo/redo in https://github.com/yorkie-team/yorkie-ios-sdk/pull/267
- Register GC pairs for pieces split off tombstoned nodes in https://github.com/yorkie-team/yorkie-ios-sdk/pull/267
- Prevent panic when splitLevel walks past the tree root in https://github.com/yorkie-team/yorkie-ios-sdk/pull/267

## [v0.7.12] - 2026-07-09

- Add disablePresence option for presence-free Documents in https://github.com/yorkie-team/yorkie-ios-sdk/pull/266

## [v0.7.11] - 2026-07-07

- Introduce treelist to optimize random access in Array in https://github.com/yorkie-team/yorkie-ios-sdk/pull/265
- Stop accumulating per-Change VV under disableGC in https://github.com/yorkie-team/yorkie-ios-sdk/pull/265
- Skip bare position nodes in RGATreeList.getLast in https://github.com/yorkie-team/yorkie-ios-sdk/pull/265

## [v0.7.10] - 2026-06-26

- Add disableGC attach option in https://github.com/yorkie-team/yorkie-ios-sdk/pull/263
- Channel lifecycle via RefreshChannel only in https://github.com/yorkie-team/yorkie-ios-sdk/pull/263

## [v0.7.9] - 2026-06-23

- Add PeekChannel client in https://github.com/yorkie-team/yorkie-ios-sdk/pull/262
- Fix Polling channel subscriber notification in https://github.com/yorkie-team/yorkie-ios-sdk/pull/262

## [v0.7.8] - 2026-06-19

- Add SyncMode.Polling for Document in https://github.com/yorkie-team/yorkie-ios-sdk/pull/260
- Filter pre-tombstoned descendants in tree reverseOp in https://github.com/yorkie-team/yorkie-ios-sdk/pull/260
- Clear history after attach and make undo/redo no-op on empty stack in https://github.com/yorkie-team/yorkie-ios-sdk/pull/260
- Fix editByPath split-then-merge and cross-boundary merge undo in https://github.com/yorkie-team/yorkie-ios-sdk/pull/260

## [v0.7.7] - 2026-06-19

- Support splitLevel>=2 undo/redo with multi-client convergence in https://github.com/yorkie-team/yorkie-ios-sdk/pull/259
- Add DedupCounter parse support in YSON in https://github.com/yorkie-team/yorkie-ios-sdk/pull/259
- Port splitLevel>=2 convergence fixes from Go server in https://github.com/yorkie-team/yorkie-ios-sdk/pull/259

## [v0.7.6] - 2026-06-18

- Implement toJSON for Bytes and Date primitive types in https://github.com/yorkie-team/yorkie-ios-sdk/pull/258
- Unify presence event emission with reconcilePresence in https://github.com/yorkie-team/yorkie-ios-sdk/pull/258
- Copy attributes to split node in cloneElement in https://github.com/yorkie-team/yorkie-ios-sdk/pull/258
- Apply array-move-convergence with LWW position register in https://github.com/yorkie-team/yorkie-ios-sdk/pull/258
- Register LWW-losing element in GC set on Set conflict in https://github.com/yorkie-team/yorkie-ios-sdk/pull/258

## [v0.7.5] - 2026-06-17

- Add Counter dedup mode with HyperLogLog for UV measurement in https://github.com/yorkie-team/yorkie-ios-sdk/pull/257
- Enable splitLevel=1 concurrent tests and add split undo/redo in https://github.com/yorkie-team/yorkie-ios-sdk/pull/257
- Add undo/redo support for TreeStyleOperation in https://github.com/yorkie-team/yorkie-ios-sdk/pull/257
- Add content correctness tests for overlapping undo in https://github.com/yorkie-team/yorkie-ios-sdk/pull/257
- Simplify Counter interface and replace long with bigint in https://github.com/yorkie-team/yorkie-ios-sdk/pull/257

## [v0.7.4] - 2026-06-17

- Fix tree style divergence on concurrent split via End-token guard in https://github.com/yorkie-team/yorkie-ios-sdk/pull/256
- Mirror tree merge snapshot encoding fix from Go SDK in https://github.com/yorkie-team/yorkie-ios-sdk/pull/256
- Fix SplitElement divergence on concurrent split inside merge range in https://github.com/yorkie-team/yorkie-ios-sdk/pull/256
- Fix split + delete divergence and splitElement tombstone handling in https://github.com/yorkie-team/yorkie-ios-sdk/pull/256
- Fix multi-level split + merge divergence via mergedFrom in https://github.com/yorkie-team/yorkie-ios-sdk/pull/256
- Fix split sibling convergence via position forwarding in https://github.com/yorkie-team/yorkie-ios-sdk/pull/256
- Fix convergence bugs in concurrent tree merge/split in https://github.com/yorkie-team/yorkie-ios-sdk/pull/256

## [v0.7.3] - 2026-06-16

- Add range-based styleByPath and removeStyleByPath for Tree in https://github.com/yorkie-team/yorkie-ios-sdk/pull/255
- Add epoch mismatch event for compaction recovery in https://github.com/yorkie-team/yorkie-ios-sdk/pull/255

## [v0.7.2] - 2026-06-16

- Fix ElementRHT.set() producing duplicate ownKeys on timestamp reversal in https://github.com/yorkie-team/yorkie-ios-sdk/pull/254

## [v0.7.1] - 2026-06-15

- Add tree-level schema validation in https://github.com/yorkie-team/yorkie-ios-sdk/pull/253
- Retain peer presence across watch stream reconnections in https://github.com/yorkie-team/yorkie-ios-sdk/pull/253

## [v0.7.0] - 2026-06-15

- Add undo/redo support for Tree.Edit operations (Phase 1) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/252

## [v0.6.49] - 2026-06-12

- Add undo/redo support for Text.Style operations in https://github.com/yorkie-team/yorkie-ios-sdk/pull/251
- Return unwrapped primitive values from Array iterator in https://github.com/yorkie-team/yorkie-ios-sdk/pull/251

## [v0.6.48] - 2026-06-12

- Replace WatchDocument and WatchChannel with unified Watch RPC in https://github.com/yorkie-team/yorkie-ios-sdk/pull/250
- Extract shared watch stream lifecycle into runWatchStream helper in https://github.com/yorkie-team/yorkie-ios-sdk/pull/250
- Remove --backend-disable-webhook-validation from docker-compose in https://github.com/yorkie-team/yorkie-ios-sdk/pull/250

## [v0.6.47] - 2026-06-11

- Refactor channel terminology from presence to session in https://github.com/yorkie-team/yorkie-ios-sdk/pull/249
- Add backend-disable-webhook-validation to CI in https://github.com/yorkie-team/yorkie-ios-sdk/pull/249

## [v0.6.44] - 2026-06-11

- Fix SplayTree Find semantics for CRDT Array in https://github.com/yorkie-team/yorkie-ios-sdk/pull/248

## [v0.6.43] - 2026-06-10

- Refactor room management with categories in https://github.com/yorkie-team/yorkie-ios-sdk/pull/247
- Remove RemoveIfNotAttached option from SDK in https://github.com/yorkie-team/yorkie-ios-sdk/pull/247

## [v0.6.42] - 2026-06-10

- Rename presence_count to session_count in https://github.com/yorkie-team/yorkie-ios-sdk/pull/246

## [v0.6.41] - 2026-06-04

- Implement YSON module with parser and types in https://github.com/yorkie-team/yorkie-ios-sdk/pull/244
- Add GetRevision for retrieving specific revisions in https://github.com/yorkie-team/yorkie-ios-sdk/pull/244
- Implement reverse EditOperation for Text (undo/redo) in https://github.com/yorkie-team/yorkie-ios-sdk/pull/244

## [v0.6.40] - 2026-06-02

- Implement revision management in https://github.com/yorkie-team/yorkie-ios-sdk/pull/243

## [v0.6.39] - 2026-06-02

- Apply updates from yorkie-js-sdk 0.6.39 in https://github.com/yorkie-team/yorkie-ios-sdk/pull/242

## [v0.6.37] - 2026-06-02

- Apply updates from yorkie-js-sdk 0.6.37 by @longhoang-lewy in https://github.com/yorkie-team/yorkie-ios-sdk/pull/241

## [v0.6.36] - 2026-06-01

- Apply updates from yorkie-js-sdk 0.6.36 by @longhoang-lewy in https://github.com/yorkie-team/yorkie-ios-sdk/pull/240
- @longhoang-lewy made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/240

## [v0.6.35] - 2026-01-12

- Add Sample Todo MVC by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/226
- Lack of conversion from JS to CRDTArray and CRDTObject in Converter by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/227
- Add Example Simutaneous cursors by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/228
- Add Example Scheduler by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/229
- Add Example Rich Text Editor by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/230
- Sync code for QA Process by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/231
- Fix typo of SimultaneousCursors Example by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/232
- Update swift connect to 1.2.0 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/233
- Remove api key by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/234
- Apply updates from yorkie-js-sdk 0.6.26 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/235
- Apply updates from yorkie-js-sdk 0.6.28 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/236
- Apply updates from yorkie-js-sdk 0.6.29 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/237
- Apply updates from yorkie-js-sdk 0.6.34 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/238
- Apply updates from yorkie-js-sdk 0.6.35 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/239

## [v0.6.25] - 2025-09-30

- Apply updates from yorkie-js-sdk 0.6.25 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/225

## [v0.6.24] - 2025-09-29

- Apply updates from yorkie-js-sdk 0.6.24 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/224

## [v0.6.23] - 2025-09-25

- Apply updates from yorkie-js-sdk 0.6.23 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/223

## [v0.6.22] - 2025-09-25

- Apply updates from yorkie-js-sdk 0.6.22 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/222

## [v0.6.21] - 2025-09-25

- _No release notes provided._ ([release](https://github.com/yorkie-team/yorkie-ios-sdk/releases/tag/0.6.21))

## [v0.6.20] - 2025-09-25

- _No release notes provided._ ([release](https://github.com/yorkie-team/yorkie-ios-sdk/releases/tag/0.6.20))

## [v0.6.18] - 2025-09-16

- Apply updates from yorkie-js-sdk 0.6.18 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/219

## [v0.6.15] - 2025-09-11

- Configure Code coverage for iOS CI/CD by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/217
- Apply updates from yorkie-js-sdk 0.6.15 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/218

## [v0.6.14] - 2025-08-29

- Apply updates from yorkie-js-sdk 0.6.14 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/216

## [v0.6.13] - 2025-08-29

- Apply updates from yorkie-js-sdk 0.6.13 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/215

## [v0.6.12] - 2025-08-15

- Apply updates from yorkie-js-sdk 0.6.12 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/214

## [v0.6.10] - 2025-08-11

- Apply updates from yorkie-js-sdk 0.6.10 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/213

## [v0.6.9] - 2025-08-04

- Apply updates from yorkie-js-sdk 0.6.9 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/212

## [v0.6.8] - 2025-07-30

- Apply updates from yorkie-js-sdk 0.6.8 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/211

## [v0.6.3] - 2025-07-23

- Apply updates from yorkie-js-sdk 0.6.3 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/210

## [v0.6.2] - 2025-07-18

- Apply updates from yorkie-js-sdk 0.6.2 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/208

## [v0.6.1] - 2025-07-18

- Convert TransactionEvent to DocEvent by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/209

## [v0.6.0] - 2025-07-16

- Apply updates from yorkie-js-sdk 0.6.0 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/206

## [v0.5.7] - 2025-07-11

- Apply updates from yorkie-js-sdk 0.5.7 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/205

## [v0.5.6] - 2025-07-09

- Apply updates from yorkie-js-sdk 0.5.6 by @donhatkha in https://github.com/yorkie-team/yorkie-ios-sdk/pull/204
- @donhatkha made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/204

## [v0.5.5] - 2025-06-02

- Handle retry for syncLoop and watchLoop by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/192
- Improve performance for creating crdt.TreeNode by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/193
- Unify error throwing methods by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/194
- Introduce broadcast API for event sharing by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/195
- Add configurable retry mechanism to broadcast interface by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/196
- Add support for a new operation type ArraySet in the protocol by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/197
- Introducing version vector to solve GC problem by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/199
- Implement InitialRoot option for Document attachment by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/201
- Add dynamic token refresh and authentication error handling by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/202
- Fix build error in TextEditorApp example on Xcode 16.3 by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/203

## [v0.4.26] - 2024-11-04

- Add subscribeStatus(callback) function to Document by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/190
- Remove node from indexes during GC by @hiddenviewer in https://github.com/yorkie-team/yorkie-ios-sdk/pull/191
- @hiddenviewer made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/190

## [v0.4.24] - 2024-08-28

- Remove warnings and set public event values. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/189

## [v0.4.23] - 2024-08-12

- Fix invalid error message in CRDTTreePos by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/178
- Add ServerSeq into ChangeInfo by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/179
- Fix incorrect tree snapshot encoding/decoding by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/180
- Fix incorrect indexes in TreeChange by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/181
- Add RHTNode removal to converter for consistency by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/182
- Fix miscalculation of tree size in concurrent editing by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/183
- Lock local changes to assert transactions by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/184
- Add lock by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/185
- Handle local changes correctly when receiving snapshot by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/186
- Change Client, Document actor to class by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/187
- Modifying the slowdown caused by logging by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/188

## [v0.4.20] - 2024-06-10

- Implement RHT.GC by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/172
- Avoid unnecessary syncs in push-only syncmode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/173
- Apply GCPair to TreeNode, TextNode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/174
- Migrate RPC to ConnectRPC by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/175
- Prevent remote-change events in RealtimeSyncOff mode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/176
- Remove skip from style-style-test by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/177

## [v0.4.19] - 2024-05-27

- Fix presence issues. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/163
- Remove Client eventStream by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/164
- Reset online clients when stream is disconnected by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/165
- Handle concurrent editing and styling in Tree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/166
- Fix invalid tree style changes by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/167
- Fix inconsistent garbage collection for multiple nodes in text and tree type by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/168
- Add Tree concurrency tests by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/169
- Fix process of tree style change by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/170
- Increase GRPC max Receive message length by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/171

## [v0.4.17] - 2024-04-19

- Add RealtimeSyncOff and refactor interface of SyncMode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/160
- Reverse TreeChanges when Deleting in Tree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/161
- Add Client constructor support URL address by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/162

## [v0.4.16] - 2024-04-16

- Provide CODECOV_TOKEN to codecov-action by @hackerwins in https://github.com/yorkie-team/yorkie-ios-sdk/pull/159
- Implement Tree.RemoveStyle by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/158

## [v0.4.15] - 2024-04-12

- Fix incorrect index returned when using posRangeToIndexRange by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/149
- Fix incorrect calculation in indexTree.treePosToPath operation by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/150
- Change actorID to be non-optional by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/151
- Fix errors when editing Tree due to missing insPrevID in CRDTTree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/153
- Prevent remote-change events from occurring in push-only mode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/154
- Fix string style value error of Tree Node attributes  by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/152
- Modified to enable async closure in Subscription callback. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/155
- remove async call of subscribe callbacks by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/156
- Fix Tree to support emoji chracters. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/157

## [v0.4.14] - 2024-02-15

- Fix invalid TreeChanges in concurrent Tree.Style by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/146
- Fix llrb tree error by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/147
- Restore interface changes due to server DB sharding by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/148

## [v0.4.13] - 2024-01-25

- Reflect interface changes of server DB sharding by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/145

## [v0.4.12] - 2024-01-22

- Fix missing collection of removed elements from the root by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/125
- Add toJSONString to JSONTreeNode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/126
- Escape the string during toJSON. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/128
- Prevent escaping slash of URL by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/127
- Remove unused @MainActor by @wi-seong-cheol in https://github.com/yorkie-team/yorkie-ios-sdk/pull/129
- Fix the Incorrectly generated attributes for toJsonString  of Tree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/131
- remove envoy docker settings by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/132
- Open clear function of Presence by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/133
- Fix CI error script by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/135
- Add missing removedAt during Primitive deepcopy by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/136
- Add forced sync when switching to realtime mode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/134
- Add more GC tests to reflect current server modifications by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/130
- Fix getGarbageLen to retrun correct size  by @myupage in https://github.com/yorkie-team/yorkie-ios-sdk/pull/143
- Refactor Tree codes by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/137
- Implement splitLevel of Tree.Edit by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/139
- Address duplicate node IDs in Tree.Split by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/138
- Support concurrent insertion and splitting in Tree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/140
- Generate correct TreeChange in concurrent edits by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/141
- Bump to 0.4.12 by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/144
- @wi-seong-cheol made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/129

## [v0.4.7] - 2023-10-19

- Remove SelectOpInfo by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/112
- Add Tree.Edit benchmark and improve performance by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/113
- Fix converter to get tree from snapshot by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/114
- Add toJS to return TreeNode of Tree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/115
- Remove strong reference cycle by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/118
- Modify the JSON tree to allow Any dictionaries for the attributes by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/119
- Add DisableGC option to document by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/117
- Remove unused trie by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/120
- Support concurrent formatting of Text by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/116
- Remove TreeNode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/121
- Fix generic warning at Xcode 15 by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/122
- Fix the conversion for attribute of Tree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/123

## [v0.4.6] - 2023-08-31

- Implement yorkie.Tree for text editors using tree model by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/90
- memory leak fixed for TextEditorViewController in TextEditorSample by @myupage in https://github.com/yorkie-team/yorkie-ios-sdk/pull/89
- Expose pathToIndex API by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/91
- Fix gc to remove all removed nodes by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/92
- Allow multi tree nodes when edit by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/93
- Move Presence from Client to Document by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/94
- Update Tree.edit to allow insertion of multiple contents at once by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/95
- Replace selection with presence by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/96
- Rename TextRangeStruct to TextPosStructRange by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/97
- Clean up methods related to presence by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/98
- Add presence.get() to get presence value in doc.update() by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/99
- Change 'Documents' from plural to singular in DocEvent by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/100
- Cleanup proto by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/101
- Concurrent case handling for Yorkie.tree by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/102
- Change TreeNode to have IDs instead of insPrev, insNext by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/103
- Remove select operation from text by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/104
- Adds more TCs for Tree test by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/105
- Support multi-level and parital element selection by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/106
- Fix presence to support JSONObject by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/107
- Apply SDK 0.4.6 to Examples by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/110
- Prepare 0.4.6 by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/111
- @myupage made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/89

## [v0.3.6] - 2023-07-13

- Add getValueByPath() to the document  by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/86

## [v0.3.5] - 2023-07-11

- Apply Integration of SDK and Admin RPC Server by @krapie in https://github.com/yorkie-team/yorkie-ios-sdk/pull/69
- Add x-shard-key to APIs by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/72
- Add Client sync mode by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/65
- Fix when searching for presence of non-existent peer by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/77
- Allow specifying a topic when subscribing to a document by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/78
- Replace Text event Stream with Document.subscribe by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/83
- Change the value of XXXChange to Change in Document.subscribe by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/84
- @krapie made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/69

## [v0.3.3] - 2023-03-30

- Update toJson() of Text to match results with JS by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/57
- Remove delays for sync by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/58
- Add toDocKey to convert to a valid key in tests by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/60
- Implement the select feature in the Text Editor by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/61
- Implement the pause/resume by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/62
- Add RemoveDocument API by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/64
- Add x-yorkie-user-agent by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/67

## [v0.3.0] - 2023-02-21

- Implement Text Element by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/50
- Remove duplicated key from TextNodeAttr by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/52
- Change Counter increase() to accept any numeric value by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/51
- Let Client.attach wait until stream initialization is finished by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/53
- Implement authentication of the client by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/55
- feat: remove priority queue from RHTPQMap and entire project by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/56
- Implement Text editor sample by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/54

## [v0.2.20] - 2022-12-29

- Prepare Multi examples. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/45
- Apply swift-log package. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/46
- Implements the TLS connection. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/47
- Change the client relate code in the Example. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/48

## [v0.2.19] - 2022-12-09

- Initial project setup by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/2
- Create swift.yml by @hackerwins in https://github.com/yorkie-team/yorkie-ios-sdk/pull/3
- Add PR and issue templates by @hackerwins in https://github.com/yorkie-team/yorkie-ios-sdk/pull/4
- Update swift.yml to use SwiftLint by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/5
- Create folders based on yorkie-js-sdk by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/6
- Add client activate/deactivate by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/7
- Add heap, RedBlack Tree by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/8
- Add Splay Tree by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/9
- Add TimeTicket, ActorId, CRDTElement, Primitive, GRPCTypeAlias, YorkieError and related Tests by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/10
- Add RGATreeList by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/11
- Add CRDTArray by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/12
- Add RHTPQMap and Change CRDTElement type from class to protocol by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/13
- Report the code coverage to codecov by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/14
- Add CRDTObject by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/15
- Support Network byte order for Primitive values by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/16
- Add RHT by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/17
- Hyeongsik won fix/remove docker by @hackerwins in https://github.com/yorkie-team/yorkie-ios-sdk/pull/20
- Add CRDTRoot, Operation, SetOperation and RemoveOepration by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/19
- Add AddOperation and MoveOperation by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/21
- Modify escaping string by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/22
- Add ChangeID, Change, ChangeContext, CheckPoint and ChangePack by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/23
- Add Trie, JsonObject, and Document by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/25
- Initial implementation of the Converter between SDK structures and Protobuf Structures. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/24
- Remove features for dynamicMemberLookup from JSONObject by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/26
- Add JSONArrays and unit tests for Document by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/27
- Create ExampleApp and fix some bugs by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/28
- Change Document from class to actor for concurrent access to it by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/29
- Add Kanban board to ExampleApp & Improve the interfaces of JSONObject and JSONArray by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/30
- Implement Client functions. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/31
- Sync Kanban app with a local server and fix some bugs by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/32
- Change some types from class to struct to avoid data racing by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/33
- Apply styles for Swift by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/35
- Convert Client from class to actor for concurrency. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/34
- Change endian of Primitive values to little endian by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/36
- Improve Document sync Test. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/37
- Add get(keyPath:) to JSONObject by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/38
- Setup for integration tests by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/39
- Implement the Counter. by @humdrum in https://github.com/yorkie-team/yorkie-ios-sdk/pull/40
- Add a github action to publish API reference docs by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/41
- Apply changed comments of JS-SDK by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/42
- Change eventStream of Client from Error to Never by @hyeongsik-won in https://github.com/yorkie-team/yorkie-ios-sdk/pull/43
- Create MAINTAINING.md for v0.2.19 by @hackerwins in https://github.com/yorkie-team/yorkie-ios-sdk/pull/44
- @hyeongsik-won made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/2
- @hackerwins made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/3
- @humdrum made their first contribution in https://github.com/yorkie-team/yorkie-ios-sdk/pull/16
