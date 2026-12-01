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

import Connect
import XCTest
@testable import Yorkie

/// An attach the server registered but the client never did (a lost response, or a failure after
/// it) leaves the server refusing every later attach of the key with `ErrDocumentAlreadyAttached`
/// (yorkie-team/yorkie-js-sdk#1569). The server is scripted: no network is involved.
@MainActor
final class OrphanAttachTests: XCTestCase {
    private let actor = "0000000000000000000000a1"
    private let otherActor = "0000000000000000000000b2"
    private let docID = "0000000000000000000000d1"
    private let docKey = "orphan-doc"

    private var attachMethod: Connect.MethodSpec { YorkieServiceClient.Metadata.Methods.attachDocument }
    private var detachMethod: Connect.MethodSpec { YorkieServiceClient.Metadata.Methods.detachDocument }

    private func makeClient() throws -> Client {
        let client = Client("http://localhost:1", ClientOptions(), isMockingEnabled: true)
        // An activated client, without a server.
        let scaffold = Attachment(resource: Document(key: "scaffold"), resourceID: "r", syncMode: .manual)
        client.adoptAttachment(scaffold, key: "scaffold", actorID: self.actor)
        try client.detachInternal("scaffold")
        return client
    }

    private func error(_ code: Connect.Code, yorkie: String, _ message: String) -> ConnectError {
        var info = Google_Rpc_ErrorInfo()
        info.metadata = ["code": yorkie]
        let payload = (try? info.serializedData()) ?? Data()
        return ConnectError(code: code, message: message,
                            details: [ConnectError.Detail(type: "google.rpc.ErrorInfo", payload: payload)])
    }

    private func refusal(client: String? = nil, docID: String? = nil) -> ConnectError {
        self.error(.failedPrecondition, yorkie: "ErrDocumentAlreadyAttached",
                   "try attaching \(docID ?? self.docID) to \(client ?? self.actor): document already attached")
    }

    private var lostResponse: ConnectError {
        ConnectError(code: .unavailable, message: "response lost", exception: nil, details: [], metadata: [:])
    }

    private func attachResponse(serverSeq: Int64 = 0, snapshot: Data? = nil) -> Yorkie_V1_AttachDocumentResponse {
        var response = Yorkie_V1_AttachDocumentResponse()
        response.documentID = self.docID
        response.disablePresence = true
        var pack = Converter.toChangePack(pack: ChangePack(key: self.docKey,
                                                           checkpoint: Checkpoint(serverSeq: serverSeq, clientSeq: 0),
                                                           isRemoved: false,
                                                           changes: [],
                                                           versionVector: VersionVector.initial))
        if let snapshot {
            pack.snapshot = snapshot
        }
        response.changePack = pack
        return response
    }

    /// Counts the requests of both methods the client sends.
    private final class Recorder: @unchecked Sendable {
        var attaches = 0
        var detaches: [Yorkie_V1_DetachDocumentRequest] = []
    }

    private func record(_ client: Client) -> Recorder {
        let recorder = Recorder()
        client.observeRequests(for: self.attachMethod) { _ in recorder.attaches += 1 }
        client.observeRequests(for: self.detachMethod) { request in
            if let request = request as? Yorkie_V1_DetachDocumentRequest {
                recorder.detaches.append(request)
            }
        }
        return recorder
    }

    private func attach(_ client: Client, _ doc: Document) async throws {
        try await client.attachInternal(doc, presence: .values([:]), syncMode: .manual, disablePresence: true)
    }

    // MARK: - Doc id unknown: the response was lost

    func test_an_attach_refused_for_a_lost_response_detaches_the_stale_attachment_and_retries_once() async throws {
        let client = try self.makeClient()
        let recorder = self.record(client)
        client.scriptResults(for: self.attachMethod, [.failure(self.lostResponse),
                                                      .failure(self.refusal()),
                                                      .success(self.attachResponse())])
        client.scriptResults(for: self.detachMethod, [.success(Yorkie_V1_DetachDocumentResponse())])
        let doc = Document(key: self.docKey)

        // the lost response surfaces as the attach failing
        do {
            try await self.attach(client, doc)
            XCTFail("the first attach must fail")
        } catch {}

        // the next attach is refused, released and sent again
        try await self.attach(client, doc)

        XCTAssertEqual(recorder.attaches, 3)
        XCTAssertEqual(recorder.detaches.count, 1)
        XCTAssertEqual(recorder.detaches.first?.documentID, self.docID)
        XCTAssertEqual(recorder.detaches.first?.clientID, self.actor)
        XCTAssertFalse(recorder.detaches.first?.removeIfNotAttached ?? true)
        XCTAssertEqual(recorder.detaches.first?.changePack.changes.count, 0, "no presence clear, no changes")
        XCTAssertTrue(client.has(self.docKey))
        XCTAssertEqual(doc.status, .attached)
    }

    func test_a_second_refusal_after_the_detach_is_surfaced_and_does_not_loop() async throws {
        let client = try self.makeClient()
        let recorder = self.record(client)
        client.scriptResults(for: self.attachMethod, [.failure(self.refusal()), .failure(self.refusal())])
        client.scriptResults(for: self.detachMethod, [.success(Yorkie_V1_DetachDocumentResponse())])

        do {
            try await self.attach(client, Document(key: self.docKey))
            XCTFail("the attach must fail")
        } catch let error as ConnectError {
            XCTAssertEqual(errorCodeOf(error: error), YorkieError.Code.errDocumentAlreadyAttached.rawValue)
        }

        XCTAssertEqual(recorder.attaches, 2)
        XCTAssertEqual(recorder.detaches.count, 1)
    }

    // MARK: - Doc id known: the attach failed after its response

    func test_a_failure_after_the_response_detaches_with_the_doc_id_and_the_responses_server_seq() async throws {
        let client = try self.makeClient()
        let recorder = self.record(client)
        // A snapshot that cannot be applied: the response arrived, the attach then throws.
        client.scriptResults(for: self.attachMethod, [.success(self.attachResponse(serverSeq: 7, snapshot: Data([1, 2, 3])))])
        client.scriptResults(for: self.detachMethod, [.success(Yorkie_V1_DetachDocumentResponse())])

        do {
            try await self.attach(client, Document(key: self.docKey))
            XCTFail("the attach must fail")
        } catch {}

        XCTAssertEqual(recorder.attaches, 1)
        XCTAssertEqual(recorder.detaches.count, 1)
        XCTAssertEqual(recorder.detaches.first?.documentID, self.docID)
        XCTAssertEqual(recorder.detaches.first?.changePack.checkpoint.serverSeq, 7)
        XCTAssertFalse(client.has(self.docKey))
    }

    func test_a_failed_cleanup_detach_gives_up_and_frees_the_key() async throws {
        let client = try self.makeClient()
        let started = expectation(description: "detach sent")
        client.observeRequests(for: self.detachMethod) { _ in started.fulfill() }
        // The real RPC goes to a port nothing listens on and fails: the cleanup reports it did not
        // release the attachment, and the key is usable again.
        let released = await client.detachUnregisteredAttachment(docKey: self.docKey, clientID: self.actor,
                                                                 documentID: self.docID, serverSeq: 0,
                                                                 ownsSession: { true })
        await fulfillment(of: [started], timeout: 5)
        XCTAssertFalse(released)
        // settled, so the key is free again
        client.scriptResults(for: self.attachMethod, [.success(self.attachResponse())])
        try await self.attach(client, Document(key: self.docKey))
        XCTAssertTrue(client.has(self.docKey))
    }

    // MARK: - Guards: no detach, no retry

    private func assertRefusedAlone(_ refusal: ConnectError, file: StaticString = #filePath, line: UInt = #line) async throws {
        let client = try self.makeClient()
        let recorder = self.record(client)
        client.scriptResults(for: self.attachMethod, [.failure(refusal), .success(self.attachResponse())])

        do {
            try await self.attach(client, Document(key: self.docKey))
            XCTFail("the attach must fail", file: file, line: line)
        } catch let error as ConnectError {
            XCTAssertEqual(error.message, refusal.message, "the original error surfaces", file: file, line: line)
        }

        XCTAssertEqual(recorder.attaches, 1, "no retry", file: file, line: line)
        XCTAssertEqual(recorder.detaches.count, 0, "no detach", file: file, line: line)
    }

    func test_an_unparseable_refusal_is_surfaced_without_a_detach() async throws {
        try await self.assertRefusedAlone(self.error(.failedPrecondition, yorkie: "ErrDocumentAlreadyAttached",
                                                     "document already attached"))
    }

    func test_the_refusal_variant_without_ids_is_surfaced_without_a_detach() async throws {
        try await self.assertRefusedAlone(self.error(.failedPrecondition, yorkie: "ErrDocumentAlreadyAttached",
                                                     "client(\(self.actor)) attaches \(self.docID): document already attached"))
    }

    func test_a_refusal_naming_another_client_is_surfaced_without_a_detach() async throws {
        try await self.assertRefusedAlone(self.refusal(client: self.otherActor))
    }

    func test_another_error_is_surfaced_without_a_detach() async throws {
        try await self.assertRefusedAlone(self.error(.failedPrecondition, yorkie: "ErrDocumentNotDetached",
                                                     "try attaching \(self.docID) to \(self.actor): other"))
    }

    func test_a_replaced_session_sends_no_detach() async throws {
        let client = try self.makeClient()
        let recorder = self.record(client)

        let released = await client.detachUnregisteredAttachment(docKey: self.docKey, clientID: self.actor,
                                                                 documentID: self.docID, serverSeq: 0,
                                                                 ownsSession: { false })

        XCTAssertFalse(released)
        XCTAssertEqual(recorder.detaches.count, 0)
    }

    func test_a_successful_attach_sends_no_detach() async throws {
        let client = try self.makeClient()
        let recorder = self.record(client)
        client.scriptResults(for: self.attachMethod, [.success(self.attachResponse())])

        try await self.attach(client, Document(key: self.docKey))

        XCTAssertEqual(recorder.detaches.count, 0)
    }

    // MARK: - The key stays refused until the cleanup detach settles

    /// Holds a hook until `release()`.
    private final class Gate: @unchecked Sendable {
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false

        func wait() async {
            await withCheckedContinuation { continuation in
                if self.released {
                    continuation.resume()
                } else {
                    self.continuation = continuation
                }
            }
        }

        func release() {
            self.released = true
            self.continuation?.resume()
            self.continuation = nil
        }
    }

    func test_the_key_stays_refused_after_the_timeout_until_the_cleanup_detach_settles() async throws {
        let client = try self.makeClient()
        client.orphanDetachTimeout = 0.05
        let recorder = self.record(client)
        let gate = Gate()
        client.scriptResults(for: self.detachMethod, [.success(Yorkie_V1_DetachDocumentResponse())])
        client.setResponseHook(for: self.detachMethod) { _ in await gate.wait() }

        // the detach is held past the timeout: the call gives up
        let released = await client.detachUnregisteredAttachment(docKey: self.docKey, clientID: self.actor,
                                                                 documentID: self.docID, serverSeq: 0,
                                                                 ownsSession: { true })
        XCTAssertFalse(released)
        XCTAssertEqual(recorder.detaches.count, 1)

        // an attach of the key meanwhile is refused locally and never reaches the server
        do {
            try await self.attach(client, Document(key: self.docKey))
            XCTFail("the attach must be refused while the cleanup detach is out")
        } catch {
            XCTAssertEqual((error as? YorkieError)?.code, .errAlreadyAttached)
        }
        XCTAssertEqual(recorder.attaches, 0)

        // once the detach settles the key is free
        gate.release()
        for _ in 0 ..< 100 where client.isAttachInFlight(self.docKey) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        client.scriptResults(for: self.attachMethod, [.success(self.attachResponse())])
        try await self.attach(client, Document(key: self.docKey))
        XCTAssertEqual(recorder.attaches, 1)
        XCTAssertTrue(client.has(self.docKey))
    }
}
