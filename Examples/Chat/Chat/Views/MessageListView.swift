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

import SwiftUI

/// `MessageListView` draws the channel's messages, pinned to the newest one.
struct MessageListView: View {
    @ObservedObject var viewModel: ChatViewModel
    let openThread: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(self.viewModel.messages) { message in
                        MessageRow(viewModel: self.viewModel, message: message, openThread: self.openThread)
                            .id(message.id)
                    }
                }
                .padding()
            }
            // Keyed on the newest message, not the count: at the cap a new message replaces the
            // oldest and the count stays the same.
            .onChange(of: self.viewModel.messages.last?.id) { newest in
                if let newest { proxy.scrollTo(newest, anchor: .bottom) }
            }
        }
    }
}

struct MessageRow: View {
    @ObservedObject var viewModel: ChatViewModel
    let message: Message
    let openThread: (String) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(name: self.message.name, color: self.message.color)
            VStack(alignment: .leading, spacing: 4) {
                MessageBody(message: self.message.asReply, pending: self.viewModel.pendingIds.contains(self.message.id))
                self.extras
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.message.\(self.message.id)")
    }

    private var extras: some View {
        let used = emojis.filter { reactionCount(self.message.reactions[$0]) > 0 }
        return HStack(spacing: 6) {
            ForEach(used, id: \.self) { emoji in
                let people = self.message.reactions[emoji] ?? []
                let mine = people.contains(self.viewModel.me.userId)
                Button {
                    self.viewModel.react(to: self.message.id, emoji)
                } label: {
                    Text("\(emoji) \(people.count)")
                        .font(.footnote)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(mine ? brandOrange.opacity(0.2) : Color.secondary.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.reaction.\(self.message.id).\(emoji)")
            }
            Menu {
                ForEach(emojis, id: \.self) { emoji in
                    Button(emoji) { self.viewModel.react(to: self.message.id, emoji) }
                }
            } label: {
                Image(systemName: "face.smiling").font(.footnote)
            }
            .accessibilityLabel("Add reaction")
            .accessibilityIdentifier("chat.react.\(self.message.id)")
            Button(self.message.replies.isEmpty ? "Reply" : "\(self.message.replies.count) \(self.message.replies.count == 1 ? "reply" : "replies")") {
                self.openThread(self.message.id)
            }
            .font(.footnote)
            .accessibilityIdentifier("chat.thread.\(self.message.id)")
        }
    }
}

/// `MessageBody` is a message's name line and text, shared with the thread. The text is
/// drawn verbatim: no Markdown, no links.
struct MessageBody: View {
    let message: Reply
    let pending: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: self.message.name).fontWeight(.semibold)
                if let time = self.timeText {
                    Text(verbatim: time).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: self.message.text)
            if self.pending {
                Text("Not sent yet").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("chat.pending")
            }
        }
    }

    private var timeText: String? {
        guard let date = parseISO(self.message.at) else { return nil }
        return date.formatted(date: .omitted, time: .shortened)
    }
}
