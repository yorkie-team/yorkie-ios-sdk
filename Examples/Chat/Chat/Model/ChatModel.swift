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

import Foundation
import Yorkie

// The data model of the Chat example. It mirrors the JS React chat example
// (yorkie-js-sdk v0.7.29, `examples/react-chat/src/model.ts`) key for key, so an iOS
// client and the JS example can share one room:
//
// - workspace document `react-chat-<YYYYMMDD>` (UTC): root `{ channels: [{ id, name }] }`,
//   presence `{ userId, name, color, joinedAt, channelId, typing }`.
// - channel document `react-chat-<YYYYMMDD>-<channelId>`: root `{ messages: [Message] }`.
//
// The room is public and any client can write any shape, so everything read from a
// document goes through the `read...` functions, which drop or repair malformed entries
// instead of trusting them.

/// The colors a person can have. Orange is the brand's, used only by the `Yorkie` author.
enum ChatColor: String {
    case blue, green, purple, yellow, red, orange
}

let peerColors: [ChatColor] = [.blue, .green, .purple, .yellow, .red]

struct Reply: Equatable {
    var id: String
    var userId: String
    var name: String
    var color: ChatColor
    var text: String
    /// The sender's clock as an ISO-8601 string, for display only: order is the array order.
    var at: String
}

/// A reaction is the key `reactions[emoji][userId]`, so two people reacting at the same
/// instant write different keys and both count, and one person counts once.
struct Message: Equatable {
    var id: String
    var userId: String
    var name: String
    var color: ChatColor
    var text: String
    var at: String
    var reactions: [String: Set<String>]
    var replies: [Reply]

    var asReply: Reply {
        Reply(id: self.id, userId: self.userId, name: self.name, color: self.color, text: self.text, at: self.at)
    }
}

struct ChannelInfo: Equatable, Identifiable {
    var id: String
    var name: String
}

struct ChatPresence: Equatable {
    var userId: String
    var name: String
    var color: ChatColor
    /// When this client joined (ISO). On a name or color clash, the earlier keeps it.
    var joinedAt: String
    var channelId: String
    var typing: Bool

    var data: PresenceData {
        [
            "userId": self.userId,
            "name": self.name,
            "color": self.color.rawValue,
            "joinedAt": self.joinedAt,
            "channelId": self.channelId,
            "typing": self.typing
        ]
    }
}

let defaultChannels: [ChannelInfo] = [
    ChannelInfo(id: "general", name: "general"),
    ChannelInfo(id: "design", name: "design"),
    ChannelInfo(id: "random", name: "random")
]

let textMax = 500
let messagesMax = 200
let nameMax = 24
let emojis = ["👍", "🎉", "👀", "❤️", "😂"]

let names = ["Ari", "Ben", "Cleo", "Dana", "Eli", "Fern", "Gus", "Hana", "Ivo", "June"]

// MARK: - Text

// Control characters, the zero-width space, direction marks, line/paragraph separators, bidi
// embeddings and isolates, and the BOM. Kept: line breaks, tabs (turned into spaces by the
// blank collapse), and the zero-width (non-)joiners that compound emoji and some scripts need.
private func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x00 ... 0x08, 0x0B ... 0x1F, 0x7F ... 0x9F, 0x200B, 0x200E, 0x200F, 0x2028 ... 0x202E, 0x2066 ... 0x2069, 0xFEFF:
        return true
    default:
        return false
    }
}

private func isBlank(_ scalar: Unicode.Scalar) -> Bool {
    scalar != "\n" && scalar.properties.isWhitespace
}

/// `normalizeText` is `raw` with unsafe characters removed, runs of blanks collapsed (line
/// breaks kept, at most one blank line in a row), and trimmed.
func normalizeText(_ raw: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in raw.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n").unicodeScalars where !isUnsafe(scalar)
    {
        scalars.append(scalar)
    }

    var lines = [String]()
    var blankLines = 0
    for line in String(scalars).split(separator: "\n", omittingEmptySubsequences: false) {
        var collapsed = String.UnicodeScalarView()
        var inBlank = false
        for scalar in line.unicodeScalars {
            if isBlank(scalar) {
                if !inBlank { collapsed.append(" ") }
                inBlank = true
            } else {
                collapsed.append(scalar)
                inBlank = false
            }
        }
        let trimmed = String(collapsed).trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            blankLines += 1
            if blankLines > 1 { continue }
        } else {
            blankLines = 0
        }
        lines.append(trimmed)
    }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// `toSendable` cuts already normalized text to `textMax` code points. `nil` means there is
/// nothing to send.
func toSendable(_ normalized: String) -> String? {
    var cut = String.UnicodeScalarView()
    cut.append(contentsOf: normalized.unicodeScalars.prefix(textMax))
    let out = String(cut).trimmingCharacters(in: .whitespacesAndNewlines)
    return out.isEmpty ? nil : out
}

/// `cleanText` returns `raw` as it may be sent: normalized and cut to `textMax` code points.
func cleanText(_ raw: String) -> String? {
    toSendable(normalizeText(raw))
}

private func cut(_ text: String, to count: Int) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: text.unicodeScalars.prefix(count))
    return String(scalars)
}

// MARK: - Room

/// `roomPrefix` is the key every document of this room starts with: `roomKey` when given
/// (the `-roomKey` launch argument), else `react-chat-<YYYYMMDD>` (UTC), so everyone opening
/// the example on the same day shares one workspace.
func roomPrefix(roomKey: String?, now: Date) -> String {
    if let roomKey, !roomKey.isEmpty { return roomKey }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    let parts = calendar.dateComponents([.year, .month, .day], from: now)
    return String(format: "react-chat-%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
}

func channelKey(_ prefix: String, _ channelId: String) -> String {
    "\(prefix)-\(channelId)"
}

func newId() -> String {
    UUID().uuidString.lowercased()
}

/// `isoString` formats like JS `Date.toISOString()`: `2026-11-30T01:02:03.456Z`.
func isoString(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

func parseISO(_ string: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: string) { return date }
    return ISO8601DateFormatter().date(from: string)
}

// MARK: - Identity

struct ChatUser: Equatable {
    var userId: String
    var name: String
    var color: ChatColor
    var joinedAt: String
}

/// `makeUser` makes a new person for this launch. It is kept in memory only, so two
/// simulators are two people.
func makeUser(now: Date = Date(), random: () -> Double = { Double.random(in: 0 ..< 1) }) -> ChatUser {
    func pick<T>(_ list: [T]) -> T {
        list[Int(random() * Double(list.count)) % list.count]
    }
    return ChatUser(userId: newId(), name: pick(names), color: pick(peerColors), joinedAt: isoString(now))
}

/// Whether `other` keeps its name and color when it collides with `me`.
private func outranks(_ other: ChatPresence, _ me: ChatPresence) -> Bool {
    if other.joinedAt != me.joinedAt { return other.joinedAt < me.joinedAt }
    return other.userId < me.userId
}

/// `resolveIdentity` returns the name and color `me` should have among `others`. Random picks
/// can collide, and clients that open together cannot see each other yet when they pick, so
/// every client checks again as people arrive: on a collision the one who joined later moves to
/// a name or color nobody has (ties go by `userId`), so all clients settle the same way.
func resolveIdentity(_ me: ChatPresence, _ others: [ChatPresence]) -> (name: String, color: ChatColor) {
    let seniors = others.filter { outranks($0, me) }
    let usedNames = Set(others.map(\.name))
    let usedColors = Set(others.map(\.color))
    let name = seniors.contains { $0.name == me.name }
        ? (names.first { !usedNames.contains($0) } ?? me.name)
        : me.name
    let color = seniors.contains { $0.color == me.color }
        ? (peerColors.first { !usedColors.contains($0) } ?? me.color)
        : me.color
    return (name, color)
}

// MARK: - Writing

// These texts are shared data (the first client to create the day's document wins), so they
// stay byte-identical to `seedText` in the JS example.
let seedText: [String: String] = [
    "general": "Welcome! Open this page in another tab to chat with yourself, react to this message from both at once, then take one tab offline and keep typing.",
    "design": "Share mockups and feedback here.",
    "random": "Anything goes."
]

/// `emptyReactions` is a new message's reactions: one empty object per emoji, made up front.
/// If the first reaction created `reactions[emoji]`, two people reacting at once would both
/// create that key and only one would survive. With the objects already there, each writes
/// its own `userId` key inside. For the same reason an emoji is never deleted, only emptied.
func emptyReactions() -> [String: JSONValuable] {
    var reactions = [String: JSONValuable]()
    for emoji in emojis {
        reactions[emoji] = [String: JSONValuable]()
    }
    return reactions
}

func replyValue(_ reply: Reply) -> [String: JSONValuable] {
    [
        "id": reply.id,
        "userId": reply.userId,
        "name": reply.name,
        "color": reply.color.rawValue,
        "text": reply.text,
        "at": reply.at
    ]
}

/// A new message as a value to put in a document: no reactions yet, no replies.
func newMessageValue(_ reply: Reply) -> [String: JSONValuable] {
    var value = replyValue(reply)
    value["reactions"] = emptyReactions()
    value["replies"] = [JSONValuable]()
    return value
}

/// `seedRoot` is the first content of a channel document for the day. It is passed as
/// `initialRoot`, which sets `messages` as one value, so two clients creating the document at
/// once end up with one array, not two.
func seedRoot(channelId: String, now: Date) -> [String: JSONValuable?] {
    let seed = Reply(id: "seed-\(channelId)",
                     userId: "yorkie",
                     name: "Yorkie",
                     color: .orange,
                     text: seedText[channelId] ?? "Say hello.",
                     at: isoString(now))
    return ["messages": [newMessageValue(seed)] as [JSONValuable]]
}

func workspaceRoot() -> [String: JSONValuable?] {
    let channels = defaultChannels.map { ["id": $0.id, "name": $0.name] as [String: JSONValuable] }
    return ["channels": channels as [JSONValuable]]
}

private func messageElements(_ root: JSONObject) -> JSONArray? {
    root.get(key: "messages") as? JSONArray
}

private func findMessage(_ root: JSONObject, id: String) -> JSONObject? {
    guard let messages = messageElements(root) else { return nil }
    // `elements()` keeps going past a null or an odd entry another client may have stored.
    for element in messages.elements() {
        // A stored message may be malformed (the room is public): skip it rather than fail.
        if let message = element as? JSONObject, message.get(key: "id") as? String == id {
            return message
        }
    }
    return nil
}

/// `addMessage` appends `reply` as a message and drops the oldest past `messagesMax`. Two
/// clients trimming at once can leave a few over the cap; the next send trims them.
func addMessage(_ root: JSONObject, _ message: Reply) {
    guard let messages = messageElements(root) else { return }
    // `append` returns the new length, or a negative number when nothing was appended.
    var count = messages.append(newMessageValue(message))
    while count > messagesMax {
        messages.remove(at: 0)
        count -= 1
    }
}

/// `addReply` appends `reply` to the thread of `messageId`, if it is still there.
func addReply(_ root: JSONObject, messageId: String, _ reply: Reply) {
    guard let replies = findMessage(root, id: messageId)?.get(key: "replies") as? JSONArray else { return }
    replies.append(replyValue(reply))
}

/// `toggleReaction` adds or removes `userId`'s `emoji` on `messageId`.
func toggleReaction(_ root: JSONObject, messageId: String, emoji: String, userId: String) {
    guard let reactions = findMessage(root, id: messageId)?.get(key: "reactions") as? JSONObject,
          let people = reactions.get(key: emoji) as? JSONObject
    else { return }
    let existing = people.get(key: userId)
    if (existing as? Bool) ?? (existing != nil) {
        people.remove(key: userId)
    } else {
        people.set(key: userId, value: true)
    }
}

// MARK: - Reading

private func asBool(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
}

private func readColor(_ value: Any?, allowOrange: Bool) -> ChatColor {
    if let raw = value as? String, let color = ChatColor(rawValue: raw), allowOrange || color != .orange {
        return color
    }
    return .blue
}

private func readName(_ value: Any?) -> String {
    guard let raw = value as? String, let name = cleanText(raw), !name.isEmpty else { return "Someone" }
    return cut(name, to: nameMax)
}

private func readReply(_ raw: Any?) -> Reply? {
    guard let record = raw as? [String: Any], let id = record["id"] as? String else { return nil }
    let at = record["at"] as? String ?? ""
    return Reply(id: id,
                 userId: record["userId"] as? String ?? "",
                 name: readName(record["name"]),
                 color: readColor(record["color"], allowOrange: true),
                 // Remote text gets the same cleanup and cap as text typed here: other clients
                 // are not bound by this one's composer.
                 text: (record["text"] as? String).flatMap(cleanText) ?? "",
                 at: parseISO(at) == nil ? "" : at)
}

/// `readMessage` is a stored message as it may be drawn, or `nil` when it cannot be. The
/// room is public and any client can write any shape, so one malformed message must not take
/// every client down with it. An empty `at` means the time is unknown.
func readMessage(_ raw: Any?) -> Message? {
    guard let base = readReply(raw), let record = raw as? [String: Any] else { return nil }
    var reactions = [String: Set<String>]()
    if let stored = record["reactions"] as? [String: Any] {
        // Only the fixed emoji set: a key is drawn as a chip label, and another client could
        // store any string there.
        for (emoji, people) in stored where emojis.contains(emoji) {
            if let people = people as? [String: Any] {
                reactions[emoji] = Set(people.keys)
            }
        }
    }
    let replies = uniqueById((record["replies"] as? [Any] ?? []).compactMap(readReply))
    return Message(id: base.id, userId: base.userId, name: base.name, color: base.color,
                   text: base.text, at: base.at, reactions: reactions, replies: replies)
}

/// `readMessages` is a channel's stored messages as they may be drawn.
func readMessages(_ raw: Any?) -> [Message] {
    guard let list = raw as? [Any] else { return [] }
    return uniqueById(list.compactMap(readMessage))
}

/// `uniqueById` drops any entry whose id came earlier: ids are list keys and the write
/// helpers act on the first match.
private func uniqueById<T>(_ list: [T]) -> [T] where T: Identifiable, T.ID == String {
    var seen = Set<String>()
    return list.filter { seen.insert($0.id).inserted }
}

extension Reply: Identifiable {}
extension Message: Identifiable {}

private func isChannelId(_ id: String) -> Bool {
    guard (1 ... 32).contains(id.unicodeScalars.count) else { return false }
    return id.unicodeScalars.allSatisfy { ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "-" }
}

/// `readChannels` is the workspace's stored channel list as it may be used: ids that can go
/// into a document key, falling back to the default channels when nothing usable is stored.
func readChannels(_ raw: Any?) -> [ChannelInfo] {
    guard let list = raw as? [Any] else { return defaultChannels }
    var seen = Set<String>()
    var out = [ChannelInfo]()
    for element in list {
        guard let record = element as? [String: Any],
              let id = record["id"] as? String,
              isChannelId(id), seen.insert(id).inserted else { continue }
        let name = (record["name"] as? String).flatMap(cleanText).map { cut($0, to: 32) }
        out.append(ChannelInfo(id: id, name: name ?? id))
    }
    return out.isEmpty ? defaultChannels : out
}

/// `readPresence` is a peer's presence as it may be used, or `nil` without a `userId`.
func readPresence(_ raw: [String: Any]) -> ChatPresence? {
    guard let userId = raw["userId"] as? String, !userId.isEmpty else { return nil }
    return ChatPresence(userId: userId,
                        name: readName(raw["name"]),
                        color: readColor(raw["color"], allowOrange: false),
                        joinedAt: raw["joinedAt"] as? String ?? "",
                        // The channel id is only ever compared, but keep it to what a key can hold.
                        channelId: (raw["channelId"] as? String).flatMap { isChannelId($0) ? $0 : nil } ?? "",
                        typing: asBool(raw["typing"]) ?? false)
}

/// `parseRoot` is the document's root as plain values (`[String: Any]`), the form the `read...`
/// functions take, or `nil` when the document's JSON cannot be parsed. A caller keeps what it
/// last read in that case, rather than showing an empty channel.
func parseRoot(of document: Document) -> [String: Any]? {
    guard let data = document.toJSON().data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

func rootValue(of document: Document) -> [String: Any] {
    parseRoot(of: document) ?? [:]
}

/// `uniquePeople` keeps the first presence of each `userId`: the id is the list key, and
/// another client can publish presence under an id that is already there.
func uniquePeople(_ people: [ChatPresence]) -> [ChatPresence] {
    var seen = Set<String>()
    return people.filter { seen.insert($0.userId).inserted }
}

func reactionCount(_ people: Set<String>?) -> Int {
    people?.count ?? 0
}

func typingLine(_ names: [String]) -> String {
    switch names.count {
    case 1: return "\(names[0]) is typing…"
    case 2: return "\(names[0]) and \(names[1]) are typing…"
    default: return "Several people are typing…"
    }
}
