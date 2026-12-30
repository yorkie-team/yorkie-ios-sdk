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

/// Ports `packages/sdk/test/integration/change_events_test.ts` from yorkie-js-sdk v0.7.33
/// (yorkie-js-sdk#1599). It needs a server that advertises the `change-events` capability (v0.7.33).
final class ChangeEventsIntegrationTests: XCTestCase {
    private static let rpcAddress = "http://localhost:8080"

    private var webhookServer: WebhookServer!
    private var apiKey = ""

    override func setUp() async throws {
        self.webhookServer = WebhookServer(port: 3006)
        try self.webhookServer.start()

        let token = try await YorkieProjectHelper.logIn(rpcAddress: Self.rpcAddress, username: "admin", password: "admin")
        let project = try await YorkieProjectHelper.createProject(rpcAddress: Self.rpcAddress,
                                                                  token: token,
                                                                  name: "events-\(Int(Date().timeIntervalSince1970 * 1000))")
        self.apiKey = project.publicKey
        try await YorkieProjectHelper.updateProjectWebhook(rpcAddress: Self.rpcAddress,
                                                           token: token,
                                                           projectID: project.id,
                                                           webhookURL: "",
                                                           customFields: [
                                                               "event_webhook_url": self.webhookServer.eventWebhookUrl,
                                                               "event_webhook_events": ["events": ["DocumentChangeEvent"]],
                                                               "event_webhook_max_retries": 0
                                                           ])
    }

    override func tearDown() async throws {
        self.webhookServer.stop()
    }

    private func delivered(_ docKey: String) -> [[String: Any]] {
        EventWebhookLog.shared.attributes(ofType: "DocumentChangeEvent", documentKey: docKey)
    }

    /// JS: `delivers each event of a pushed change through the event webhook`
    @MainActor
    func test_delivers_each_event_of_a_pushed_change_through_the_event_webhook() async throws {
        let client = Client(Self.rpcAddress, ClientOptions(apiKey: self.apiKey))
        try await client.activate()
        let docKey = "\(Date().timeIntervalSince1970)-change-events".toDocKey
        let doc = Document(key: docKey)
        try await client.attach(doc, [:], .manual)
        XCTAssertTrue(doc.supportsChangeEvents)

        let mention = ChangeEventInput(type: "comment.mention",
                                       payload: ["threadId": "t1", "recipientUserIds": ["u2"]] as [String: Any])
        try doc.update({ root, _ in root.k = "v" },
                       UpdateOptions(message: "mention",
                                     events: [mention, ChangeEventInput(type: "thread.resolved", payload: ["threadId": "t1"])]))
        let changeID = try XCTUnwrap(doc.createChangePack().getChanges().last).id
        try await client.sync(doc)

        for _ in 0 ..< 100 where self.delivered(docKey).count < 2 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        let events = self.delivered(docKey)
        XCTAssertEqual(events.count, 2)
        // The actor stamped on the change, which is not necessarily the client id.
        let actor = try XCTUnwrap(changeID.getActorID())
        let clientSeq = changeID.getClientSeq()
        XCTAssertEqual(events.map { $0["id"] as? String }, (0 ..< 2).map { "\(docKey):\(actor):\(clientSeq):\($0)" })
        XCTAssertEqual(events.map { $0["actor"] as? String }, [actor, actor])
        XCTAssertEqual(events.map { $0["clientSeq"] as? Int }, [Int(clientSeq), Int(clientSeq)])
        XCTAssertEqual(events.map { $0["event"] as? NSDictionary }, [
            ["type": "comment.mention", "payload": ["threadId": "t1", "recipientUserIds": ["u2"]] as [String: Any]] as NSDictionary,
            ["type": "thread.resolved", "payload": ["threadId": "t1"]] as NSDictionary
        ])
        // No auth webhook is registered, so there is no subject.
        XCTAssertNil(events.first?["subject"])
        XCTAssertGreaterThan(events.first?["serverSeq"] as? Int ?? 0, 0)

        // An undo is a change of its own and carries no events.
        try doc.undo()
        try await client.sync(doc)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(self.delivered(docKey).count, 2)

        try await client.detach(doc)
        try await client.deactivate()
    }
}
