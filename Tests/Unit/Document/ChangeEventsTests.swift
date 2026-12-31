/*
 * Copyright 2026 The Yorkie Authors. All rights reserved.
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

import XCTest
@testable import Yorkie
#if SWIFT_TEST
@testable import YorkieTestHelper
#endif

/// Ports `packages/sdk/test/unit/document/change_events_test.ts` from yorkie-js-sdk v0.7.33
/// (yorkie-js-sdk#1599 "Attach app-defined events to a change in Document.update").
///
/// Not ported, because the Swift types rule the input out at compile time: events that are not an
/// array, an event that is not an object or is null, a sparse array, a type that is not a string, a
/// missing payload, and `null` in place of the options.
@MainActor
final class ChangeEventsTests: XCTestCase {
    private let mention = ChangeEventInput(type: "comment.mention",
                                           payload: ["threadId": "t1", "recipientUserIds": ["u2"]] as [String: Any])
    /// `mention` as it travels. This SDK sorts the keys of a payload, so its text is stable.
    private let mentionEvent = AttachedChangeEvent(type: "comment.mention", payload: #"{"recipientUserIds":["u2"],"threadId":"t1"}"#)

    // MARK: Helpers

    private func makeDoc() -> Document {
        let doc = Document(key: "change-events-test")
        doc.setActor("000000000000000000000001")
        return doc
    }

    private func pack(_ doc: Document, clientSeq: UInt32 = 0, changes: [Change] = [], _ capabilities: [String]) -> ChangePack {
        ChangePack(key: doc.getKey(),
                   checkpoint: Checkpoint(serverSeq: 0, clientSeq: clientSeq),
                   isRemoved: false,
                   changes: changes,
                   versionVector: nil,
                   capabilities: capabilities)
    }

    /// Hands the document a server pack that acknowledges everything pushed so far and advertises the
    /// given capabilities.
    private func ack(_ doc: Document, _ capabilities: [String]) throws {
        let lastSeq = self.pendingChanges(doc).last?.id.getClientSeq() ?? 0
        try doc.applyChangePack(self.pack(doc, clientSeq: lastSeq, capabilities))
    }

    /// Returns a document attached to a server that advertises the given capabilities.
    private func attachedDoc(_ capabilities: [String] = [changeEventsCapability]) throws -> Document {
        let doc = self.makeDoc()
        try self.ack(doc, capabilities)
        doc.applyStatus(.attached)
        return doc
    }

    private func pendingChanges(_ doc: Document) -> [Change] {
        doc.createChangePack().getChanges()
    }

    /// Asserts that an update with `events` is refused with `code` before the updater runs, and that it
    /// leaves the document untouched.
    private func assertRefused(_ doc: Document,
                               _ events: [ChangeEventInput],
                               _ code: YorkieError.Code,
                               _ name: String = "",
                               file: StaticString = #filePath,
                               line: UInt = #line)
    {
        var ran = false
        XCTAssertThrowsError(try doc.update({ root, _ in
            ran = true
            root.k = "v"
        }, UpdateOptions(events: events)), name, file: file, line: line) {
            XCTAssertEqual(($0 as? YorkieError)?.code, code, name, file: file, line: line)
        }
        XCTAssertFalse(ran, name, file: file, line: line)
        XCTAssertTrue(self.pendingChanges(doc).isEmpty, name, file: file, line: line)
        XCTAssertEqual(doc.toJSON(), "{}", name, file: file, line: line)
    }

    // MARK: Arguments

    func test_keeps_a_string_second_argument_as_the_message() throws {
        let doc = self.makeDoc()
        try doc.update({ root, _ in root.k = "v" }, "set k")

        let change = try XCTUnwrap(self.pendingChanges(doc).first)
        XCTAssertEqual(change.message, "set k")
        XCTAssertEqual(change.events, [])
        XCTAssertEqual(Converter.toChangePack(pack: doc.createChangePack()).changes[0].events, [])
    }

    func test_takes_a_message_and_events_from_an_options_object() throws {
        let doc = try self.attachedDoc()
        XCTAssertTrue(doc.supportsChangeEvents)

        try doc.update({ root, _ in root.k = "v" }, UpdateOptions(message: "mention", events: [self.mention]))

        let change = try XCTUnwrap(self.pendingChanges(doc).first)
        XCTAssertEqual(change.message, "mention")
        XCTAssertEqual(change.events, [self.mentionEvent])
        XCTAssertEqual(doc.toJSON(), #"{"k":"v"}"#)
    }

    func test_treats_an_options_object_without_events_as_a_plain_update() throws {
        // Not attached and with no capability known: neither is needed without events.
        let doc = self.makeDoc()
        try doc.update({ root, _ in root.k = "v" }, UpdateOptions(message: "only a message"))
        try doc.update({ root, _ in root.n = Int64(1) }, UpdateOptions(events: []))

        let changes = self.pendingChanges(doc)
        XCTAssertEqual(changes.map(\.message), ["only a message", nil])
        XCTAssertEqual(changes.map(\.events), [[], []])
    }

    // MARK: Validation

    func test_rejects_an_invalid_event_before_running_the_updater() throws {
        let cases: [(String, [ChangeEventInput])] = [
            ("more than 10 events", Array(repeating: ChangeEventInput(type: "a", payload: 1), count: 11)),
            ("an empty type", [ChangeEventInput(type: "", payload: 1)]),
            ("a type longer than 64", [ChangeEventInput(type: String(repeating: "a", count: 65), payload: 1)]),
            ("an uppercase type", [ChangeEventInput(type: "Comment.mention", payload: 1)]),
            ("a type starting with a dot", [ChangeEventInput(type: ".mention", payload: 1)]),
            ("a type with a space", [ChangeEventInput(type: "comment mention", payload: 1)]),
            ("a type ending with a newline", [ChangeEventInput(type: "mention\n", payload: 1)]),
            ("a type outside ASCII", [ChangeEventInput(type: "é", payload: 1)]),
            ("a function payload", [ChangeEventInput(type: "a", payload: { 1 })]),
            ("a payload that is not JSON", [ChangeEventInput(type: "a", payload: ["at": Date()])]),
            ("a NaN payload", [ChangeEventInput(type: "a", payload: Double.nan)]),
            ("a payload over 4096 bytes", [ChangeEventInput(type: "a", payload: String(repeating: "x", count: 4095))]),
            // 1366 three-byte characters plus the quotes are 4100 bytes, though only 1368 characters.
            ("a payload over 4096 bytes in UTF-8", [ChangeEventInput(type: "a", payload: String(repeating: "가", count: 1366))]),
            ("an invalid event after a valid one", [self.mention, ChangeEventInput(type: "", payload: 1)])
        ]
        for (name, events) in cases {
            try self.assertRefused(self.attachedDoc(), events, .errInvalidArgument, name)
        }
    }

    func test_accepts_the_limits_exactly() throws {
        let doc = try self.attachedDoc()
        var events = (0 ..< 10).map { ChangeEventInput(type: "a\($0)._-", payload: $0) }
        // A string of 4094 characters serializes to exactly 4096 bytes.
        events[0] = ChangeEventInput(type: String(repeating: "a", count: 64), payload: String(repeating: "x", count: 4094))
        events[1] = ChangeEventInput(type: "0", payload: NSNull())
        events[2] = ChangeEventInput(type: "b", payload: [String: Any]())
        events[3] = ChangeEventInput(type: "c", payload: "a/b")
        events[4] = ChangeEventInput(type: "d", payload: true)
        try doc.update({ root, _ in root.k = "v" }, UpdateOptions(events: events))

        let attached = try XCTUnwrap(self.pendingChanges(doc).first).events
        XCTAssertEqual(attached.count, 10)
        XCTAssertEqual(attached[0].payload.utf8.count, 4096)
        XCTAssertEqual(attached[1 ... 5].map(\.payload), ["null", "{}", #""a/b""#, "true", "5"])
    }

    func test_rejects_events_when_the_updater_records_no_change() throws {
        let doc = try self.attachedDoc()
        XCTAssertThrowsError(try doc.update({ _, _ in }, UpdateOptions(events: [self.mention]))) {
            XCTAssertEqual(($0 as? YorkieError)?.code, .errInvalidArgument)
        }
        XCTAssertTrue(self.pendingChanges(doc).isEmpty)
    }

    func test_rejects_events_when_only_a_dropped_presence_was_recorded() throws {
        let doc = Document(key: "change-events-test", opts: DocumentOptions(disableGC: false, disablePresence: true))
        doc.setActor("000000000000000000000001")
        try self.ack(doc, [changeEventsCapability])
        doc.applyStatus(.attached)

        XCTAssertThrowsError(try doc.update({ _, presence in presence.set(["c": 1]) }, UpdateOptions(events: [self.mention]))) {
            XCTAssertEqual(($0 as? YorkieError)?.code, .errInvalidArgument)
        }
        XCTAssertTrue(self.pendingChanges(doc).isEmpty)
    }

    // MARK: Capability

    func test_throws_errNotAttached_while_the_capability_is_unknown() {
        let doc = self.makeDoc()
        XCTAssertFalse(doc.supportsChangeEvents)
        self.assertRefused(doc, [self.mention], .errNotAttached)
    }

    func test_throws_errUnimplemented_when_the_server_lacks_the_capability() throws {
        let doc = try self.attachedDoc([presencePatchCapability])
        XCTAssertFalse(doc.supportsChangeEvents)
        self.assertRefused(doc, [self.mention], .errUnimplemented)
    }

    func test_follows_the_latest_pack_the_server_returned() throws {
        let doc = try self.attachedDoc()
        XCTAssertTrue(doc.supportsChangeEvents)

        // A reply from a server without the capability (a rolling downgrade) turns it off.
        try self.ack(doc, [])
        XCTAssertFalse(doc.supportsChangeEvents)

        try self.ack(doc, [changeEventsCapability])
        XCTAssertTrue(doc.supportsChangeEvents)

        doc.applyStatus(.detached)
        XCTAssertFalse(doc.supportsChangeEvents)
    }

    func test_shows_a_packs_capability_to_subscribers_notified_while_applying_it() throws {
        let doc = try self.attachedDoc([])
        let peer = Document(key: "change-events-test")
        peer.setActor("0123456789abcdef01234567")
        try peer.update { root, _ in root.k = "v" }

        var seen: Bool?
        doc.subscribe { event, document in
            if event is RemoteChangeEvent {
                seen = document.supportsChangeEvents
            }
        }
        try doc.applyChangePack(self.pack(doc, changes: self.pendingChanges(peer), [changeEventsCapability]))
        XCTAssertEqual(seen, true)
    }

    func test_keeps_the_previous_capability_when_a_pack_fails_to_apply() throws {
        let doc = try self.attachedDoc([])
        let peer = Document(key: "change-events-test")
        peer.setActor("0123456789abcdef01234567")
        try peer.update { root, _ in root.obj = [String: Any]() }
        try peer.update { root, _ in (root.obj as? JSONObject)?.k = "v" }

        // The second change alone: its parent was never created here.
        let orphan = try XCTUnwrap(self.pendingChanges(peer).last)
        XCTAssertThrowsError(try doc.applyChangePack(self.pack(doc, changes: [orphan], [changeEventsCapability])))
        XCTAssertFalse(doc.supportsChangeEvents)
    }

    func test_learns_the_capability_from_an_acknowledged_push_too() throws {
        let doc = try self.attachedDoc([])
        XCTAssertFalse(doc.supportsChangeEvents)

        doc.acknowledgePushedChanges(self.pack(doc, [changeEventsCapability]))
        XCTAssertTrue(doc.supportsChangeEvents)
        doc.acknowledgePushedChanges(self.pack(doc, []))
        XCTAssertFalse(doc.supportsChangeEvents)
    }

    func test_forgets_the_capability_on_an_in_place_restore() throws {
        let doc = try self.attachedDoc()
        try doc.restoreFromBytes(doc.toBytes())
        XCTAssertEqual(doc.getStatus(), .attached)
        XCTAssertFalse(doc.supportsChangeEvents)
    }

    func test_forgets_the_capability_when_appended_changes_are_restored() throws {
        let source = self.makeDoc()
        try source.update { root, _ in root.k = "v" }
        let doc = try self.attachedDoc()
        try doc.restoreAppendedChanges(source.getPendingChangesAfter(0), ackedClientSeq: 0)
        XCTAssertEqual(doc.getStatus(), .attached)
        XCTAssertFalse(doc.supportsChangeEvents)
    }

    func test_forgets_the_capability_on_a_re_anchor() throws {
        let doc = try self.attachedDoc()
        doc.resetForReanchor()
        XCTAssertEqual(doc.getStatus(), .attached)
        XCTAssertFalse(doc.supportsChangeEvents)
    }

    // MARK: Encoding

    func test_encodes_events_on_push_and_leaves_them_out_on_pull() throws {
        let doc = try self.attachedDoc()
        try doc.update({ root, _ in root.k = "v" },
                       UpdateOptions(message: "m", events: [self.mention, ChangeEventInput(type: "thread.resolved", payload: "x")]))

        let pbPack = Converter.toChangePack(pack: doc.createChangePack())
        XCTAssertEqual(pbPack.changes[0].events.map(\.type), ["comment.mention", "thread.resolved"])
        XCTAssertEqual(pbPack.changes[0].events.map(\.payload), [self.mentionEvent.payload, #""x""#])

        // A pulled change never exposes events, even if a server sent some.
        let decoded = try XCTUnwrap(Converter.fromChangePack(pbPack).getChanges().first)
        XCTAssertEqual(decoded.message, "m")
        XCTAssertEqual(decoded.events, [])
    }

    func test_keeps_events_on_a_pending_change_across_offline_persistence() throws {
        let doc = try self.attachedDoc()
        try doc.update({ root, _ in root.k = "v" }, UpdateOptions(events: [self.mention]))

        // The per-change log path.
        let replayed = self.makeDoc()
        try replayed.restoreAppendedChanges(doc.getPendingChangesAfter(0), ackedClientSeq: 0)
        XCTAssertEqual(self.pendingChanges(replayed).map(\.events), [[self.mentionEvent]])

        // The whole-document envelope path.
        let restored = try Document.fromBytes(key: doc.getKey(), bytes: doc.toBytes())
        XCTAssertEqual(self.pendingChanges(restored).map(\.events), [[self.mentionEvent]])
        XCTAssertEqual(Converter.toChangePack(pack: restored.createChangePack()).changes[0].events.map(\.payload), [self.mentionEvent.payload])

        // The capability is not persisted: it is learned again on attach.
        XCTAssertFalse(restored.supportsChangeEvents)
    }

    func test_keeps_events_when_a_never_synced_document_re_issues_its_actor() throws {
        // A never-synced document is detached, but events need an attached one with the capability, so
        // reach in for both.
        let doc = Document(key: "change-events-test")
        doc.applyStatus(.attached)
        doc.changeEventsSupported = true
        try doc.update({ root, _ in root.k = "v" }, UpdateOptions(events: [self.mention]))
        doc.applyStatus(.detached)

        let actor = "000000000000000000000009"
        XCTAssertTrue(try doc.setActor(actor, reissue: true))
        let change = try XCTUnwrap(self.pendingChanges(doc).first)
        XCTAssertEqual(change.id.getActorID(), actor)
        XCTAssertEqual(change.events, [self.mentionEvent])
    }

    func test_does_not_re_emit_events_on_undo_or_redo() throws {
        let doc = try self.attachedDoc()
        try doc.update({ root, _ in root.k = "v" }, UpdateOptions(events: [self.mention]))
        try doc.undo()
        try doc.redo()

        XCTAssertEqual(self.pendingChanges(doc).map(\.events), [[self.mentionEvent], [], []])
        XCTAssertEqual(Converter.toChangePack(pack: doc.createChangePack()).changes.map(\.events.count), [1, 0, 0])
    }
}
