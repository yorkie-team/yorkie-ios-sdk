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

// Ported from yorkie-js-sdk v0.7.29: `examples/react-chat/src/model.test.ts`
// (yorkie-js-sdk#1557, "Add a React chat example").

@testable import Chat
import XCTest
import Yorkie

@MainActor
final class ChatModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_000_000) // 2026-11-18T11:06:40Z

    private func message(_ id: String, text: String? = nil) -> Reply {
        Reply(id: id, userId: "u1", name: "Ari", color: .blue, text: text ?? id, at: isoString(self.now))
    }

    /// A document with one message, built through the same value helpers the app writes with.
    private func channelDoc() throws -> Document {
        let doc = Document(key: "test-channel")
        try doc.update { root, _ in
            root.messages = [newMessageValue(self.message("m1"))] as [JSONValuable]
        }
        return doc
    }

    // MARK: - cleanText

    func test_cleanText_strips_control_characters_and_collapses_blanks() {
        XCTAssertEqual(cleanText("  a\u{0}b   c "), "ab c")
    }

    func test_cleanText_counts_what_would_be_sent_before_cutting() {
        let raw = String(repeating: " ", count: 400) + "a" + String(repeating: " \n", count: 300)
        XCTAssertEqual(normalizeText(raw).unicodeScalars.count, 1)
    }

    func test_cleanText_turns_tabs_into_spaces() {
        XCTAssertEqual(cleanText("a\tb"), "a b")
    }

    func test_cleanText_keeps_compound_emoji_whole() {
        XCTAssertEqual(cleanText("👩‍💻 🏳️‍🌈"), "👩‍💻 🏳️‍🌈")
    }

    func test_cleanText_keeps_line_breaks_at_most_one_blank_line() {
        XCTAssertEqual(cleanText("a \n b\n\n\n\nc"), "a\nb\n\nc")
        XCTAssertEqual(cleanText("a\r\nb\rc"), "a\nb\nc")
    }

    func test_cleanText_strips_direction_overrides() {
        XCTAssertEqual(cleanText("\u{202E}x"), "x")
    }

    func test_cleanText_returns_nil_for_blank_input() {
        XCTAssertNil(cleanText("   "))
    }

    func test_cleanText_keeps_at_most_500_code_points() {
        XCTAssertEqual(cleanText(String(repeating: "가", count: 600))?.unicodeScalars.count, 500)
        XCTAssertEqual(cleanText(String(repeating: "😀", count: 600))?.unicodeScalars.count, 500)
    }

    // MARK: - keys

    func test_roomPrefix_uses_the_UTC_date_by_default() {
        XCTAssertEqual(roomPrefix(roomKey: nil, now: self.now), "react-chat-20261118")
        XCTAssertEqual(roomPrefix(roomKey: "", now: self.now), "react-chat-20261118")
    }

    func test_roomPrefix_lets_the_room_key_override_the_prefix() {
        XCTAssertEqual(roomPrefix(roomKey: "team", now: self.now), "team")
    }

    func test_channelKey_suffixes_the_channel_id() {
        XCTAssertEqual(channelKey("team", "design"), "team-design")
    }

    func test_isoString_matches_the_JS_toISOString_shape() {
        XCTAssertEqual(isoString(self.now), "2026-11-18T11:06:40.000Z")
    }

    // MARK: - identity

    func test_makeUser_picks_from_the_person_colors_and_never_orange() {
        XCTAssertEqual(makeUser(random: { 0 }).color, .blue)
        for _ in 0 ..< 100 {
            XCTAssertNotEqual(makeUser().color, .orange)
        }
    }

    private func person(_ userId: String, _ name: String, _ color: ChatColor, joinedAt: String = "2026-11-18T10:00:00.000Z") -> ChatPresence {
        ChatPresence(userId: userId, name: name, color: color, joinedAt: joinedAt, channelId: "general", typing: false)
    }

    func test_resolveIdentity_keeps_a_free_name_and_color() {
        let me = self.person("b", "Ben", .green)
        let resolved = resolveIdentity(me, [self.person("a", "Ari", .blue)])
        XCTAssertEqual(resolved.name, "Ben")
        XCTAssertEqual(resolved.color, .green)
    }

    func test_resolveIdentity_moves_the_later_joiner_off_a_clash() {
        let early = self.person("a", "Ari", .blue, joinedAt: "2026-11-18T10:00:00.000Z")
        let late = self.person("b", "Ari", .blue, joinedAt: "2026-11-18T10:00:05.000Z")
        let moved = resolveIdentity(late, [early])
        XCTAssertNotEqual(moved.name, "Ari")
        XCTAssertNotEqual(moved.color, .blue)
        let kept = resolveIdentity(early, [late])
        XCTAssertEqual(kept.name, "Ari")
        XCTAssertEqual(kept.color, .blue)
    }

    func test_resolveIdentity_breaks_a_tie_by_userId_so_both_agree() {
        let first = self.person("a", "Ari", .blue)
        let second = self.person("b", "Ari", .blue)
        XCTAssertEqual(resolveIdentity(first, [second]).name, "Ari")
        XCTAssertNotEqual(resolveIdentity(second, [first]).name, "Ari")
    }

    func test_resolveIdentity_keeps_its_color_when_every_color_is_taken() {
        let early = peerColors.enumerated().map { self.person("a\($0.offset)", "N\($0.offset)", $0.element) }
        let me = self.person("z", "Zed", .red, joinedAt: "2026-11-18T10:00:09.000Z")
        XCTAssertEqual(resolveIdentity(me, early).color, .red)
    }

    // MARK: - reading a public room

    func test_readMessage_passes_a_well_formed_message_through() throws {
        let doc = try self.channelDoc()
        let messages = readMessages(rootValue(of: doc)["messages"])
        XCTAssertEqual(messages.map(\.id), ["m1"])
        XCTAssertEqual(messages[0].text, "m1")
        XCTAssertEqual(messages[0].reactions.keys.sorted(), emojis.sorted())
        XCTAssertEqual(messages[0].replies, [])
    }

    func test_readMessage_drops_what_cannot_be_drawn() {
        XCTAssertNil(readMessage(nil))
        XCTAssertNil(readMessage("text"))
        XCTAssertNil(readMessage([Any]()))
        XCTAssertNil(readMessage(["text": "no id"]))
        XCTAssertNil(readMessage(["id": 5]))
    }

    func test_readMessage_fills_in_missing_or_broken_fields() throws {
        let message = try XCTUnwrap(readMessage(["id": "x", "name": 5, "color": "pink", "at": "not a date", "text": 1, "reactions": "no", "replies": 2]))
        XCTAssertEqual(message.name, "Someone")
        XCTAssertEqual(message.color, .blue)
        XCTAssertEqual(message.at, "")
        XCTAssertEqual(message.text, "")
        XCTAssertEqual(message.reactions, [:])
        XCTAssertEqual(message.replies, [])
    }

    func test_remote_text_is_cleaned_and_capped() throws {
        let message = try XCTUnwrap(readMessage(["id": "x", "name": "\u{202E}" + String(repeating: "n", count: 40), "text": "\u{0}a  b" + String(repeating: "c", count: 600)]))
        XCTAssertEqual(message.name.unicodeScalars.count, nameMax)
        XCTAssertTrue(message.text.hasPrefix("a b"))
        XCTAssertEqual(message.text.unicodeScalars.count, textMax)
    }

    func test_readMessages_skips_bad_entries_and_treats_anything_but_a_list_as_empty() {
        let list: [Any] = [["id": "a", "text": "ok"], "junk", ["text": "no id"], ["id": "b", "text": "ok"]]
        XCTAssertEqual(readMessages(list).map(\.id), ["a", "b"])
        XCTAssertEqual(readMessages(nil), [])
        XCTAssertEqual(readMessages(["id": "a"]), [])
    }

    func test_reading_keeps_only_the_fixed_emoji_set() throws {
        let message = try XCTUnwrap(readMessage(["id": "a", "reactions": ["👍": ["ari": true], "<script>": ["x": true], "🎉": "bad"]]))
        XCTAssertEqual(message.reactions, ["👍": ["ari"]])
    }

    func test_reading_drops_messages_and_replies_with_a_repeated_id() {
        let list: [Any] = [
            ["id": "a", "text": "first", "replies": [["id": "r", "text": "one"], ["id": "r", "text": "two"]]],
            ["id": "a", "text": "second"]
        ]
        let messages = readMessages(list)
        XCTAssertEqual(messages.map(\.text), ["first"])
        XCTAssertEqual(messages[0].replies.map(\.text), ["one"])
    }

    func test_readChannels_keeps_usable_channels_drops_unsafe_ids_and_falls_back() {
        XCTAssertEqual(readChannels([["id": "ops", "name": "Ops"]]), [ChannelInfo(id: "ops", name: "Ops")])
        let mixed: [Any] = [["id": "a b"], ["id": "ok"], ["id": "ok", "name": "dup"], ["id": String(repeating: "x", count: 33)], ["id": "UP"]]
        XCTAssertEqual(readChannels(mixed), [ChannelInfo(id: "ok", name: "ok")])
        XCTAssertEqual(readChannels(nil), defaultChannels)
        XCTAssertEqual(readChannels([Any]()), defaultChannels)
        XCTAssertEqual(readChannels([["id": "../x"]]), defaultChannels)
    }

    func test_readPresence_casts_each_field_and_drops_an_entry_without_a_userId() throws {
        XCTAssertNil(readPresence(["name": "Ari"]))
        let presence = try XCTUnwrap(readPresence(["userId": "u", "name": 123, "color": "orange", "joinedAt": 5, "channelId": ["x"], "typing": 1]))
        XCTAssertEqual(presence.name, "Someone")
        XCTAssertEqual(presence.color, .blue)
        XCTAssertEqual(presence.joinedAt, "")
        XCTAssertEqual(presence.channelId, "")
        XCTAssertFalse(presence.typing)
        XCTAssertTrue(try XCTUnwrap(readPresence(["userId": "u", "typing": true])).typing)
    }

    // MARK: - seed

    /// The seed texts are shared data (the first client to create the day's document wins), so
    /// they stay byte-identical to `seedText` in the JS example's `model.ts`.
    func test_seed_texts_match_the_JS_example_byte_for_byte() {
        XCTAssertEqual(seedText["general"], "Welcome! Open this page in another tab to chat with yourself, react to this message from both at once, then take one tab offline and keep typing.")
        XCTAssertEqual(seedText["design"], "Share mockups and feedback here.")
        XCTAssertEqual(seedText["random"], "Anything goes.")
        XCTAssertEqual(seedText.count, 3)
    }

    func test_seedRoot_starts_every_message_with_an_empty_object_per_emoji() throws {
        let doc = Document(key: "seed")
        try doc.update { root, _ in
            for (key, value) in seedRoot(channelId: "general", now: self.now) { root.set(key: key, value: value) }
        }
        let messages = readMessages(rootValue(of: doc)["messages"])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].id, "seed-general")
        XCTAssertEqual(messages[0].userId, "yorkie")
        XCTAssertEqual(messages[0].name, "Yorkie")
        XCTAssertEqual(messages[0].color, .orange)
        XCTAssertEqual(messages[0].text, seedText["general"])
        XCTAssertEqual(messages[0].reactions.keys.sorted(), emojis.sorted())
        XCTAssertTrue(messages[0].reactions.values.allSatisfy(\.isEmpty))
    }

    // MARK: - writing

    func test_addMessage_keeps_the_newest_messagesMax_messages() throws {
        let doc = try self.channelDoc()
        for index in 0 ..< (messagesMax + 5) {
            try doc.update { root, _ in addMessage(root, self.message("n\(index)")) }
        }
        let messages = readMessages(rootValue(of: doc)["messages"])
        XCTAssertEqual(messages.count, messagesMax)
        XCTAssertEqual(messages.last?.id, "n\(messagesMax + 4)")
        XCTAssertFalse(messages.contains { $0.id == "m1" })
    }

    func test_toggleReaction_counts_each_person_once_and_keeps_an_emptied_emoji() throws {
        let doc = try self.channelDoc()
        func people() -> Set<String>? { readMessages(rootValue(of: doc)["messages"])[0].reactions["👍"] }
        try doc.update { root, _ in toggleReaction(root, messageId: "m1", emoji: "👍", userId: "ari") }
        try doc.update { root, _ in toggleReaction(root, messageId: "m1", emoji: "👍", userId: "ben") }
        XCTAssertEqual(people(), ["ari", "ben"])
        try doc.update { root, _ in toggleReaction(root, messageId: "m1", emoji: "👍", userId: "ari") }
        try doc.update { root, _ in toggleReaction(root, messageId: "m1", emoji: "👍", userId: "ben") }
        XCTAssertEqual(people(), [])
    }

    func test_toggleReaction_ignores_an_emoji_outside_the_set() throws {
        let doc = try self.channelDoc()
        try doc.update { root, _ in toggleReaction(root, messageId: "m1", emoji: "🙈", userId: "ari") }
        XCTAssertEqual(readMessages(rootValue(of: doc)["messages"])[0].reactions.keys.sorted(), emojis.sorted())
    }

    func test_addReply_appends_to_the_matching_message_only() throws {
        let doc = try self.channelDoc()
        try doc.update { root, _ in addMessage(root, self.message("m2")) }
        try doc.update { root, _ in addReply(root, messageId: "m2", self.message("r1", text: "hi")) }
        try doc.update { root, _ in addReply(root, messageId: "gone", self.message("r2")) }
        let messages = readMessages(rootValue(of: doc)["messages"])
        XCTAssertEqual(messages[0].replies, [])
        XCTAssertEqual(messages[1].replies.map(\.id), ["r1"])
    }

    func test_writes_skip_a_malformed_message_instead_of_failing() throws {
        let doc = Document(key: "malformed")
        try doc.update { root, _ in
            root.messages = [["id": "bad", "reactions": "no", "replies": "no"] as [String: JSONValuable], "junk"] as [JSONValuable]
        }
        try doc.update { root, _ in
            toggleReaction(root, messageId: "bad", emoji: "👍", userId: "ari")
            addReply(root, messageId: "bad", self.message("r"))
            addMessage(root, self.message("ok"))
        }
        XCTAssertEqual(readMessages(rootValue(of: doc)["messages"]).map(\.id), ["bad", "ok"])
    }

    func test_an_apostrophe_survives_addMessage_rootValue_readMessages() throws {
        let doc = try self.channelDoc()
        try doc.update { root, _ in addMessage(root, self.message("m2", text: "don't")) }
        try doc.update { root, _ in addReply(root, messageId: "m2", self.message("r1", text: "it's \"fine\"\\")) }

        let root = try XCTUnwrap(parseRoot(of: doc), "toJSON must parse: \(doc.toJSON())")
        let messages = readMessages(root["messages"])
        XCTAssertEqual(messages.map(\.text), ["m1", "don't"])
        XCTAssertEqual(messages[1].replies.map(\.text), ["it's \"fine\"\\"])
    }

    func test_readPresence_keeps_only_a_channel_id_a_key_can_hold() throws {
        XCTAssertEqual(try XCTUnwrap(readPresence(["userId": "u", "channelId": "design"])).channelId, "design")
        XCTAssertEqual(try XCTUnwrap(readPresence(["userId": "u", "channelId": "../x"])).channelId, "")
        XCTAssertEqual(try XCTUnwrap(readPresence(["userId": "u", "channelId": String(repeating: "a", count: 40)])).channelId, "")
    }

    func test_uniquePeople_keeps_the_first_presence_of_each_userId() {
        let first = self.person("u", "Ari", .blue)
        var second = self.person("u", "Ben", .red)
        second.name = "Ben"
        XCTAssertEqual(uniquePeople([first, second, self.person("v", "Cleo", .green)]).map(\.name), ["Ari", "Cleo"])
    }

    func test_typingLine() {
        XCTAssertEqual(typingLine(["Ari"]), "Ari is typing…")
        XCTAssertEqual(typingLine(["Ari", "Ben"]), "Ari and Ben are typing…")
        XCTAssertEqual(typingLine(["Ari", "Ben", "Cleo"]), "Several people are typing…")
    }
}
