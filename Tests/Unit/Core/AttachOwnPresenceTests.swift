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

/// A key this client attached and detached before comes back with that session's own-actor
/// history in the attach response: the detach's presence Clear, and no seed Put, since the seed
/// is already acknowledged by the same response. These tests feed `applyAttachResponse` such a
/// response, as the server sends it, without a server.
@MainActor
final class AttachOwnPresenceTests: XCTestCase {
    private let actor = "000000000000000000000001"
    private let docKey = "own-presence"

    private func changeID(clientSeq: UInt32, lamport: Int64) -> ChangeID {
        ChangeID(clientSeq: clientSeq, lamport: lamport, actor: self.actor,
                 versionVector: VersionVector(vector: [self.actor: lamport]))
    }

    private func response(changes: [Change], ackedClientSeq: UInt32, disablePresence: Bool = false) -> Yorkie_V1_AttachDocumentResponse {
        var response = Yorkie_V1_AttachDocumentResponse()
        response.documentID = "doc-1"
        response.disablePresence = disablePresence
        response.changePack = Converter.toChangePack(pack: ChangePack(
            key: self.docKey,
            checkpoint: Checkpoint(serverSeq: 3, clientSeq: ackedClientSeq),
            isRemoved: false,
            changes: changes,
            versionVector: VersionVector.initial
        ))
        return response
    }

    /// A document with the initial presence seeded, as `attach` leaves it before the request.
    private func seededDocument(_ client: Client) async throws -> Document {
        let doc = Document(key: self.docKey)
        doc.setActor(self.actor)
        try await client.seedInitialPresence(doc, .values(["name": "b"]), lease: nil)
        return doc
    }

    private func seed(_ presence: PresenceData = ["name": "b"], requestedDisable: Bool = false, resumed: Bool = false) -> Client.AttachPresenceSeed {
        Client.AttachPresenceSeed(.values(presence), requestedDisable, resumed)
    }

    private func earlierSession() -> [Change] {
        // The earlier session: Put(old) with cseq 1, then the detach's Clear with cseq 2.
        [Change(id: self.changeID(clientSeq: 1, lamport: 1), operations: [],
                presenceChange: .put(presence: ["name": "\"a\""])),
         Change(id: self.changeID(clientSeq: 2, lamport: 2), operations: [], presenceChange: .clear)]
    }

    func test_a_clear_from_an_earlier_session_does_not_leave_the_document_without_presence() async throws {
        let client = Client("http://localhost:1")
        let doc = try await self.seededDocument(client)
        try await client.applyAttachResponse(self.response(changes: self.earlierSession(), ackedClientSeq: 1),
                                             to: doc, seed: self.seed(),
                                             disableGC: false, ownsSession: { true })

        XCTAssertTrue(doc.hasPresence(self.actor))
        XCTAssertEqual(doc.getPresenceForTest(self.actor)?["name"] as? String, "b")
        // It is a local change for the next sync to push, and not an undo step.
        let hasLocalChanges = await doc.hasLocalChanges()
        XCTAssertTrue(hasLocalChanges)
        XCTAssertFalse(doc.canUndo)
    }

    func test_a_document_that_kept_its_presence_gets_no_extra_change() async throws {
        let client = Client("http://localhost:1")
        let doc = try await self.seededDocument(client)

        // Nothing from an earlier session: the response only acknowledges the seed.
        try await client.applyAttachResponse(self.response(changes: [], ackedClientSeq: 1),
                                             to: doc, seed: self.seed(),
                                             disableGC: false, ownsSession: { true })

        XCTAssertTrue(doc.hasPresence(self.actor))
        XCTAssertEqual(doc.getPresenceForTest(self.actor)?["name"] as? String, "b")
        let hasLocalChanges = await doc.hasLocalChanges()
        XCTAssertFalse(hasLocalChanges)
        XCTAssertEqual(doc.getPendingChangeStructs().count, 0)
    }

    func test_an_explicit_empty_initial_presence_is_seeded_again() async throws {
        let client = Client("http://localhost:1")
        let doc = Document(key: self.docKey)
        doc.setActor(self.actor)
        try await client.seedInitialPresence(doc, .values([:]), lease: nil)

        try await client.applyAttachResponse(self.response(changes: self.earlierSession(), ackedClientSeq: 1),
                                             to: doc, seed: self.seed([:]),
                                             disableGC: false, ownsSession: { true })

        XCTAssertTrue(doc.hasPresence(self.actor))
        let hasLocalChanges = await doc.hasLocalChanges()
        XCTAssertTrue(hasLocalChanges)
        XCTAssertFalse(doc.canUndo)
    }

    func test_presence_the_server_disabled_is_not_seeded() async throws {
        let client = Client("http://localhost:1")
        let doc = Document(key: self.docKey)
        doc.setActor(self.actor)

        try await client.applyAttachResponse(self.response(changes: self.earlierSession(), ackedClientSeq: 0, disablePresence: true),
                                             to: doc, seed: self.seed(),
                                             disableGC: false, ownsSession: { true })

        XCTAssertFalse(doc.hasPresence(self.actor))
        let hasLocalChanges = await doc.hasLocalChanges()
        XCTAssertFalse(hasLocalChanges)
        XCTAssertEqual(doc.getPendingChangeStructs().count, 0)
    }

    func test_presence_the_request_disabled_is_not_seeded() async throws {
        let client = Client("http://localhost:1")
        let doc = Document(key: self.docKey)
        doc.setActor(self.actor)

        try await client.applyAttachResponse(self.response(changes: self.earlierSession(), ackedClientSeq: 0),
                                             to: doc, seed: self.seed(requestedDisable: true),
                                             disableGC: false, ownsSession: { true })

        XCTAssertFalse(doc.hasPresence(self.actor))
        XCTAssertEqual(doc.getPendingChangeStructs().count, 0)
    }

    func test_a_restored_document_is_not_seeded_again() async throws {
        let client = Client("http://localhost:1")
        let doc = try await self.seededDocument(client)

        // Restored (not purged: no persisted document id, no server sequence to regress).
        try await client.applyAttachResponse(self.response(changes: self.earlierSession(), ackedClientSeq: 1),
                                             to: doc, seed: self.seed(resumed: true),
                                             disableGC: false, ownsSession: { true })

        XCTAssertFalse(doc.hasPresence(self.actor))
        XCTAssertEqual(doc.getPendingChangeStructs().count, 0)
    }

    func test_a_restored_document_the_server_purged_is_seeded_again() async throws {
        let client = Client("http://localhost:1")
        let doc = try await self.seededDocument(client)
        doc.setDocID("persisted-id") // the response carries "doc-1": the server purged it

        try await client.applyAttachResponse(self.response(changes: self.earlierSession(), ackedClientSeq: 0),
                                             to: doc, seed: self.seed(resumed: true),
                                             disableGC: false, ownsSession: { true })

        // The purge reset the document and gave it an actor again. The client was never activated
        // here, so that is not the actor of the test's earlier session: read it from the document.
        let actor = try XCTUnwrap(doc.actorID)
        XCTAssertTrue(doc.hasPresence(actor))
        XCTAssertEqual(doc.getPresenceForTest(actor)?["name"] as? String, "b")
        XCTAssertFalse(doc.canUndo)
    }

    func test_a_document_seeded_by_the_epoch_reanchor_retry_is_not_seeded_a_second_time() async throws {
        let client = Client("http://localhost:1")
        let doc = try await self.seededDocument(client)
        // The retry after a stale epoch: re-anchor, then seed the initial presence itself.
        client.reanchor(doc)
        try await client.seedInitialPresence(doc, .values(["name": "b"]), lease: nil)
        let pendingBefore = doc.getPendingChangeStructs().count

        // Its response is a fresh attach (`resumed` is false after the retry), acknowledging that seed.
        try await client.applyAttachResponse(self.response(changes: [], ackedClientSeq: 1),
                                             to: doc, seed: self.seed(resumed: false),
                                             disableGC: false, ownsSession: { true })

        let actor = try XCTUnwrap(doc.actorID)
        XCTAssertTrue(doc.hasPresence(actor))
        XCTAssertEqual(pendingBefore, 1)
        // Acknowledged, and not seeded a second time.
        XCTAssertEqual(doc.getPendingChangeStructs().count, 0)
    }
}
