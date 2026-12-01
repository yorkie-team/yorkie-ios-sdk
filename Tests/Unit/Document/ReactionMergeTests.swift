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

// Ported from yorkie-js-sdk v0.7.29: `examples/react-chat/src/merge.test.ts`
// (yorkie-js-sdk#1557, "Add a React chat example"). The chat example stores a reaction as the
// key `reactions[emoji][userId]` and creates one empty object per emoji with the message, so two
// people reacting at once write different keys inside an object that already exists. These
// tests pin that data-shape rule at the SDK level, with two in-process replicas and no server.

import XCTest
@testable import Yorkie

@MainActor
final class ReactionMergeTests: XCTestCase {
    /// Two replicas that exchange changes directly, as the JS test does with
    /// `createChangePack` / `applyChanges`.
    @MainActor
    private final class Replicas {
        let docA = Document(key: "reaction-merge")
        let docB = Document(key: "reaction-merge")
        private var sentByA = 0
        private var sentByB = 0

        init() {
            self.docA.setActor("000000000000000000000001")
            self.docB.setActor("000000000000000000000002")
        }

        func sync() throws {
            let fromA = self.docA.createChangePack().getChanges()
            try self.docB.applyChanges(Array(fromA.dropFirst(self.sentByA)), source: .remote)
            self.sentByA = fromA.count
            let fromB = self.docB.createChangePack().getChanges()
            try self.docA.applyChanges(Array(fromB.dropFirst(self.sentByB)), source: .remote)
            self.sentByB = fromB.count
        }
    }

    /// The people who reacted with 👍 on the first message, from the document's JSON.
    private func thumbsUp(_ doc: Document) throws -> Set<String> {
        let data = try XCTUnwrap(doc.toJSON().data(using: .utf8))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(root["messages"] as? [[String: Any]])
        let reactions = try XCTUnwrap(messages[0]["reactions"] as? [String: Any])
        let people = try XCTUnwrap(reactions["👍"] as? [String: Any])
        return Set(people.keys)
    }

    /// A message the way the chat example creates it: one empty object per emoji.
    private func createMessage(on replicas: Replicas, preCreated: Bool) throws {
        try replicas.docA.update { root, _ in
            let reactions: [String: JSONValuable] = preCreated ? ["👍": [String: JSONValuable]()] : [:]
            root.messages = [["id": "seed", "reactions": reactions] as [String: JSONValuable]] as [JSONValuable]
        }
        try replicas.sync()
    }

    private func toggle(_ doc: Document, user: String) throws {
        try doc.update { root, _ in
            let messages = root.messages as? JSONArray
            let message = messages?[0] as? JSONObject
            let reactions = message?.get(key: "reactions") as? JSONObject
            if let people = reactions?.get(key: "👍") as? JSONObject {
                if people.get(key: user) != nil {
                    people.remove(key: user)
                } else {
                    people.set(key: user, value: true)
                }
            } else {
                reactions?.set(key: "👍", value: [user: true])
            }
        }
    }

    func test_an_empty_nested_object_is_kept_as_an_empty_object() throws {
        let replicas = Replicas()
        try self.createMessage(on: replicas, preCreated: true)

        XCTAssertEqual(try self.thumbsUp(replicas.docA), [])
        XCTAssertEqual(try self.thumbsUp(replicas.docB), [])
    }

    func test_two_first_reactions_made_at_the_same_time_both_count() throws {
        let replicas = Replicas()
        try self.createMessage(on: replicas, preCreated: true)

        try self.toggle(replicas.docA, user: "ari")
        try self.toggle(replicas.docB, user: "ben")
        try replicas.sync()

        XCTAssertEqual(try self.thumbsUp(replicas.docA), ["ari", "ben"])
        XCTAssertEqual(try self.thumbsUp(replicas.docB), ["ari", "ben"])
    }

    func test_a_reaction_added_while_another_is_removed_is_kept() throws {
        let replicas = Replicas()
        try self.createMessage(on: replicas, preCreated: true)
        try self.toggle(replicas.docA, user: "ari")
        try replicas.sync()

        try self.toggle(replicas.docA, user: "ari")
        try self.toggle(replicas.docB, user: "ben")
        try replicas.sync()

        XCTAssertEqual(try self.thumbsUp(replicas.docA), ["ben"])
        XCTAssertEqual(try self.thumbsUp(replicas.docB), ["ben"])
    }

    /// Why the example creates the per-emoji objects up front: if the first reaction created
    /// `reactions[emoji]`, two concurrent first reactions would both set that same key and only
    /// one would survive.
    func test_two_first_reactions_lose_one_when_the_emoji_object_is_not_pre_created() throws {
        let replicas = Replicas()
        try self.createMessage(on: replicas, preCreated: false)

        try self.toggle(replicas.docA, user: "ari")
        try self.toggle(replicas.docB, user: "ben")
        try replicas.sync()

        let onA = try self.thumbsUp(replicas.docA)
        XCTAssertEqual(onA.count, 1)
        XCTAssertEqual(try self.thumbsUp(replicas.docB), onA)
    }
}
