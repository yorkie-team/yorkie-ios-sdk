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

/// `ThreadView` is a message with its replies and a reply box.
struct ThreadView: View {
    @ObservedObject var viewModel: ChatViewModel
    let messageId: String
    @Environment(\.dismiss) private var dismiss

    private var message: Message? {
        self.viewModel.messages.first { $0.id == self.messageId }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let message = self.message {
                            self.row(message.asReply)
                            Divider()
                            ForEach(message.replies) { reply in self.row(reply) }
                        }
                    }
                    .padding()
                }
                ComposerView(placeholder: "Reply",
                             disabled: !self.viewModel.channelReady,
                             onTyping: { _ in },
                             onSend: { self.viewModel.reply(to: self.messageId, $0) })
            }
            .navigationTitle("Thread")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { self.dismiss() }
                }
            }
        }
        // If the message goes away under the sheet (trimmed past the cap by someone else),
        // the sheet simply closes.
        .onChange(of: self.message == nil) { gone in
            if gone { self.dismiss() }
        }
    }

    private func row(_ reply: Reply) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(name: reply.name, color: reply.color)
            MessageBody(message: reply, pending: self.viewModel.pendingIds.contains(reply.id))
        }
    }
}
