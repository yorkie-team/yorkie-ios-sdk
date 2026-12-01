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

import Combine
import Foundation
import os
import Yorkie

private let log = Logger(subsystem: "dev.yorkie.Chat", category: "chat")

/// `ChatViewModel` connects to Yorkie and keeps two kinds of documents. The workspace
/// document stays attached for the whole session: its root is the channel list and its
/// presence is who is in which channel and who is typing. A channel document is attached
/// while that channel is open and detached when the user switches away.
@MainActor
final class ChatViewModel: ObservableObject {
    enum Status {
        case connecting, connected, offline, error
    }

    @Published private(set) var status: Status = .connecting
    @Published private(set) var loading = true
    @Published private(set) var errorMessage: String?
    @Published private(set) var channels = defaultChannels
    /// Who is here. While offline this is only me: the others cannot be heard.
    @Published private(set) var people = [ChatPresence]()
    @Published private(set) var me: ChatPresence
    @Published private(set) var openId = "general"
    @Published private(set) var messages = [Message]()
    @Published private(set) var offline = false
    /// Going on or offline, or opening a channel: hold the controls so nothing lands mid-switch.
    @Published private(set) var switching = false
    @Published private(set) var channelReady = false
    @Published private(set) var switchFailed = false
    /// Set when a channel could not be opened. Not fatal: `channelReady` says whether a channel
    /// is open, and the user can retry or pick another channel.
    @Published private(set) var channelError: String?
    /// Ids written while offline whose changes are not pushed yet.
    @Published private(set) var pendingIds = Set<String>()
    /// The channel document key each pending id was written to, so a check of one document
    /// clears only its own marks.
    private var pendingOwner = [String: String]()

    let prefix: String
    private let client = Client(Constant.serverAddress)
    private let workspaceDoc: Document
    private var channelDoc: Document?
    /// Channel documents that could not be detached, by key. The client still has them attached.
    private var stillAttached = [String: Document]()
    private var rawPeople = [ChatPresence]()
    /// Set at the start of going offline, before `offline` flips, so what is written in
    /// between is marked and no typing flag is sent.
    private var offlineFlag = false
    private var typingFlag = false
    private var typingIdle: Task<Void, Never>?
    private var started = false
    private var lastIdentityPut: (name: String, color: ChatColor)?
    private let initial: ChatPresence

    init(roomKey: String? = UserDefaults.standard.string(forKey: "roomKey")) {
        let user = makeUser()
        let presence = ChatPresence(userId: user.userId, name: user.name, color: user.color,
                                    joinedAt: user.joinedAt, channelId: "general", typing: false)
        self.initial = presence
        self.me = presence
        self.prefix = roomPrefix(roomKey: roomKey, now: Date())
        self.workspaceDoc = Document(key: self.prefix)
    }

    var channel: ChannelInfo {
        self.channels.first { $0.id == self.openId } ?? self.channels.first ?? defaultChannels[0]
    }

    /// The people in the open channel who are typing, not counting me.
    var typers: [ChatPresence] {
        self.people.filter { $0.channelId == self.openId && $0.typing && $0.userId != self.me.userId }
    }

    // MARK: - Connect

    func start() async {
        guard !self.started else { return }
        self.started = true
        do {
            try await self.client.activate()
            self.workspaceDoc.subscribe("$") { [weak self] _, _ in self?.refreshWorkspace() }
            self.workspaceDoc.subscribePresence(.presence) { [weak self] _, _ in self?.refreshPeople() }
            self.workspaceDoc.subscribeConnection { [weak self] event, _ in
                if let event = event as? ConnectionChangedEvent {
                    self?.workspaceConnected = event.value == .connected
                    self?.refreshStatus()
                }
            }
            try await self.client.attach(self.workspaceDoc, self.initial.data, .realtime, initialRoot: workspaceRoot())
            self.workspaceConnected = true
            self.refreshWorkspace()
            self.refreshPeople()
            self.loading = false
            // A clash that is already there when we join has been skipped above, while loading:
            // check once more now, as the JS example's effect does when `loading` flips.
            self.resolveIdentityClash()
            self.refreshStatus()
            if !(await self.attachChannel(self.openId)) {
                self.channelError = "Couldn't open #\(self.openId)."
            }
        } catch {
            self.errorMessage = "Couldn't reach the Yorkie server at \(Constant.serverAddress). Check that it's running, then relaunch."
            self.status = .error
        }
    }

    private func refreshStatus() {
        if self.errorMessage != nil {
            self.status = .error
        } else if self.offline || self.offlineFlag {
            self.status = .offline
        } else if self.loading {
            self.status = .connecting
        } else {
            self.status = self.workspaceConnected ? .connected : .connecting
        }
    }

    private var workspaceConnected = false

    // MARK: - Workspace

    private func refreshWorkspace() {
        // An unparsable document leaves the channels as they were.
        guard let root = parseRoot(of: self.workspaceDoc) else { return }
        let next = readChannels(root["channels"])
        if next != self.channels { self.channels = next }
    }

    private func refreshPeople() {
        self.rawPeople = uniquePeople(self.workspaceDoc.getPresences().compactMap { readPresence($0.presence) })
        // Presence sets only the keys it is given: keep `me` in step with what the document holds.
        if let mine = self.rawPeople.first(where: { $0.userId == self.initial.userId }) {
            if mine != self.me { self.me = mine }
        }
        self.publishPeople()
        self.resolveIdentityClash()
        self.refreshStatus()
    }

    /// While offline only I am shown: the others cannot be heard, and what the online set
    /// holds is not relied on.
    private func publishPeople() {
        let next = (self.offline || self.offlineFlag) ? [self.me] : self.rawPeople
        if next != self.people { self.people = next }
    }

    /// Whenever someone arrives: if we clash with someone who joined earlier, move to a free
    /// name and color. Clients opened together cannot see each other when they pick, so this
    /// cannot be done only once.
    private func resolveIdentityClash() {
        guard !self.loading, !self.offline, !self.offlineFlag else { return }
        let others = self.rawPeople.filter { $0.userId != self.me.userId }
        let next = resolveIdentity(self.me, others)
        guard next.name != self.me.name || next.color != self.me.color else { return }
        // Skip a put that repeats the last one, so a presence row that keeps the clash alive (a
        // duplicate `userId`, say) cannot make this client write on every event.
        guard self.lastIdentityPut?.name != next.name || self.lastIdentityPut?.color != next.color else { return }
        self.lastIdentityPut = (next.name, next.color)
        self.setPresence(["name": next.name, "color": next.color.rawValue])
    }

    private func setPresence(_ values: PresenceData) {
        do {
            try self.workspaceDoc.update { _, presence in presence.set(values) }
        } catch {
            log.error("Could not write presence: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Channels

    func openChannel(_ channelId: String) async {
        // After a failed open there is no channel (`channelReady` is false): any channel, the
        // failed one included, may be picked, which is the retry.
        let recovering = !self.channelReady && self.channelError != nil
        guard !self.switching, !self.offline, self.channelReady || recovering else { return }
        guard channelId != self.openId || recovering else { return }
        self.switching = true
        defer { self.switching = false }
        let previous = self.openId
        self.stopTypingTimer()
        self.typingFlag = false
        self.setPresence(["channelId": channelId, "typing": false])
        await self.detachChannel()
        self.channelError = nil
        self.openId = channelId
        self.messages = []
        if await self.attachChannel(channelId) { return }
        // Opening failed: go back to the channel we left if it can be had again, and say so.
        // Otherwise stay without a channel; the error offers a retry.
        guard previous != channelId else {
            self.channelError = "Couldn't open #\(channelId)."
            return
        }
        self.openId = previous
        self.setPresence(["channelId": previous])
        if await self.attachChannel(previous) {
            self.channelError = "Couldn't open #\(channelId). You are back in #\(previous)."
        } else {
            self.channelError = "Couldn't open #\(channelId) or #\(previous)."
        }
    }

    /// Tries again to open the channel that failed to open.
    func retryChannel() async {
        await self.openChannel(self.openId)
    }

    private func detachChannel() async {
        self.channelReady = false
        guard let doc = self.channelDoc else { return }
        self.channelDoc = nil
        // Stop listening first: nothing from a channel being left may reach the next one.
        doc.unsubscribe("$")
        doc.unsubscribeSync()
        do {
            _ = try await self.client.detach(doc)
            // The detach pushed this document's changes, so its "Not sent yet" marks are settled.
            let key = doc.getKey()
            for (id, owner) in self.pendingOwner where owner == key {
                self.pendingIds.remove(id)
                self.pendingOwner.removeValue(forKey: id)
            }
        } catch {
            // The client still holds the document. Pause it, and take it back as it is when its
            // channel is opened again: a second attach of the same key would fail.
            log.error("Could not detach #\(doc.getKey(), privacy: .public): \(error.localizedDescription, privacy: .public)")
            do {
                try self.client.changeSyncMode(doc, .manual)
            } catch {
                log.error("Could not pause #\(doc.getKey(), privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            self.stillAttached[doc.getKey()] = doc
        }
    }

    private func attachChannel(_ channelId: String) async -> Bool {
        let key = channelKey(self.prefix, channelId)
        let doc: Document
        var opening: Document?
        do {
            // A kept entry is always cleared; it is reused only if the client still holds it.
            if let kept = self.stillAttached.removeValue(forKey: key), self.client.has(key) {
                try self.client.changeSyncMode(kept, .realtime)
                doc = kept
            } else {
                doc = Document(key: key)
            }
            opening = doc
            // The callbacks take the document they are called with, not the one captured here,
            // so the document does not hold a reference to itself through its own callbacks.
            doc.subscribe("$") { [weak self] _, doc in self?.refreshMessages(of: doc) }
            doc.subscribeSync { [weak self] _, _ in self?.channelSynced() }
            if doc.getStatus() != .attached {
                try await self.client.attach(doc, [:], .realtime, initialRoot: seedRoot(channelId: channelId, now: Date()), disablePresence: true)
            }
        } catch {
            log.error("Could not open #\(channelId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            // The attach may have applied a snapshot before it failed: drop what it showed.
            if let opening {
                opening.unsubscribe("$")
                opening.unsubscribeSync()
                if opening.getKey() == channelKey(self.prefix, self.openId) {
                    self.messages = []
                }
            }
            return false
        }
        self.channelDoc = doc
        self.refreshMessages(of: doc)
        self.channelReady = true
        return true
    }

    private func refreshMessages(of doc: Document) {
        // Only the open channel's document may change what is drawn.
        guard doc.getKey() == channelKey(self.prefix, self.openId), let root = parseRoot(of: doc) else { return }
        let next = readMessages(root["messages"])
        if next != self.messages { self.messages = next }
    }

    // MARK: - Writing

    private var author: Reply {
        Reply(id: newId(), userId: self.me.userId, name: self.me.name, color: self.me.color, text: "", at: isoString(Date()))
    }

    private func wrote(_ id: String, in doc: Document) {
        guard self.offlineFlag else { return }
        self.pendingIds.insert(id)
        self.pendingOwner[id] = doc.getKey()
    }

    /// Whether the document accepted the update.
    private func write(_ doc: Document, _ change: (JSONObject) -> Void) -> Bool {
        do {
            try doc.update { root, _ in change(root) }
            return true
        } catch {
            log.error("Could not write to #\(doc.getKey(), privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Returns whether the message was accepted; the composer keeps the draft when it was not.
    @discardableResult
    func send(_ text: String) -> Bool {
        guard let doc = self.channelDoc, self.channelReady, let clean = cleanText(text) else { return false }
        var message = self.author
        message.text = clean
        guard self.write(doc, { root in addMessage(root, message) }) else { return false }
        self.wrote(message.id, in: doc)
        self.refreshMessages(of: doc)
        return true
    }

    /// Returns whether the reply was accepted; the composer keeps the draft when it was not.
    @discardableResult
    func reply(to messageId: String, _ text: String) -> Bool {
        guard let doc = self.channelDoc, self.channelReady, let clean = cleanText(text) else { return false }
        var reply = self.author
        reply.text = clean
        guard self.write(doc, { root in addReply(root, messageId: messageId, reply) }) else { return false }
        self.wrote(reply.id, in: doc)
        self.refreshMessages(of: doc)
        return true
    }

    func react(to messageId: String, _ emoji: String) {
        guard let doc = self.channelDoc, self.channelReady else { return }
        let userId = self.me.userId
        _ = self.write(doc) { root in toggleReaction(root, messageId: messageId, emoji: emoji, userId: userId) }
        self.refreshMessages(of: doc)
    }

    // MARK: - Typing

    /// Presence changes go to everyone, so the typing flag is sent only when it flips, not on
    /// every keystroke, and not at all while offline, where it would arrive late.
    func setTyping(_ next: Bool) {
        guard !self.offlineFlag, self.typingFlag != next else { return }
        self.typingFlag = next
        self.setPresence(["typing": next])
    }

    /// The composer reports its text: typing is on while there is text and off after 3 seconds
    /// without a change, as in the JS example.
    func composerChanged(_ text: String) {
        self.stopTypingTimer()
        if normalizeText(text).isEmpty {
            self.setTyping(false)
            return
        }
        self.setTyping(true)
        self.typingIdle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.setTyping(false) }
        }
    }

    private func stopTypingTimer() {
        self.typingIdle?.cancel()
        self.typingIdle = nil
    }

    // MARK: - Offline

    /// Offline pauses both documents with `SyncMode.manual`. That ends their watch streams, so
    /// the others see this client leave; what it writes meanwhile waits locally. Back online,
    /// both resume `.realtime` and the waiting changes are pushed.
    func toggleOffline() async {
        guard let channel = self.channelDoc, self.channelReady, !self.switching else { return }
        let workspace = self.workspaceDoc
        self.switching = true
        self.switchFailed = false
        defer { self.switching = false }
        if !self.offlineFlag {
            // From here on, write as if offline: no typing flags, and what is sent is marked
            // until it is pushed.
            self.offlineFlag = true
            self.publishPeople()
            do {
                // Clear "is typing" first, while the others can still hear it.
                self.stopTypingTimer()
                self.typingFlag = false
                self.setPresence(["typing": false])
                // Best effort: this only lets the others hear "stopped typing". When the server
                // cannot be reached, going offline must still work, so a failure is only logged.
                do {
                    _ = try await self.client.sync(workspace)
                } catch {
                    log.error("Could not flush before going offline: \(error.localizedDescription, privacy: .public)")
                }
                try self.client.changeSyncMode(channel, .manual)
                try self.client.changeSyncMode(workspace, .manual)
                self.offline = true
            } catch {
                log.error("Could not go offline: \(error.localizedDescription, privacy: .public)")
                self.offlineFlag = false
                self.switchFailed = true
                self.setSyncModes(.realtime, channel, workspace)
            }
        } else {
            do {
                try self.client.changeSyncMode(channel, .realtime)
                try self.client.changeSyncMode(workspace, .realtime)
            } catch {
                // Stay offline as a whole rather than half online.
                log.error("Could not go online: \(error.localizedDescription, privacy: .public)")
                self.switchFailed = true
                self.setSyncModes(.manual, channel, workspace)
                self.refreshStatus()
                return
            }
            self.offlineFlag = false
            self.offline = false
            // Realtime pushes what waited; this sync only tells us when. If it fails, the marks
            // stay until a later sync succeeds (`channelSynced`).
            var pushed = false
            do {
                _ = try await self.client.sync(channel)
                _ = try await self.client.sync(workspace)
                pushed = true
            } catch {
                log.error("Could not sync after going online: \(error.localizedDescription, privacy: .public)")
            }
            if pushed { await self.clearPending(of: channel) }
            self.refreshPeople()
        }
        self.publishPeople()
        self.refreshStatus()
    }

    /// Rolls both documents to `mode`, logging what fails: the toggle has already failed once.
    private func setSyncModes(_ mode: SyncMode, _ documents: Document...) {
        for doc in documents {
            do {
                try self.client.changeSyncMode(doc, mode)
            } catch {
                log.error("Could not roll #\(doc.getKey(), privacy: .public) back: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Back online, marks come off once the channel's changes are actually pushed, which can be
    /// later than the switch when the server is slow.
    private func channelSynced() {
        guard !self.offline, !self.offlineFlag, !self.pendingIds.isEmpty, let doc = self.channelDoc else { return }
        Task { [weak self] in await self?.clearPending(of: doc) }
    }

    /// Takes the marks off the ids written to `doc` once it has nothing left to push. Only the
    /// marks present before the check are cleared: one added during the await belongs to a
    /// change the check did not see.
    private func clearPending(of doc: Document) async {
        let key = doc.getKey()
        let checked = self.pendingOwner.filter { $0.value == key }.map(\.key)
        guard !checked.isEmpty, !(await doc.hasLocalChanges()) else { return }
        for id in checked {
            self.pendingIds.remove(id)
            self.pendingOwner.removeValue(forKey: id)
        }
    }
}
