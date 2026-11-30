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

/// `ChatRootView` is the whole app: the open channel with its message list and composer. The
/// channel list (with who is where) opens from the title, and a thread opens as a sheet.
struct ChatRootView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var showChannels = false
    @State private var threadId: String?

    var body: some View {
        NavigationStack {
            Group {
                if let error = self.viewModel.errorMessage {
                    Text(error)
                        .multilineTextAlignment(.center)
                        .padding()
                        .accessibilityIdentifier("chat.error")
                } else if self.viewModel.loading {
                    ProgressView("Joining the workspace…")
                } else {
                    self.channelView
                }
            }
            .navigationTitle(self.viewModel.loading ? "Yorkie Chat" : "#\(self.viewModel.channel.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        self.showChannels = true
                    } label: {
                        Label("Channels", systemImage: "number")
                    }
                    .disabled(self.viewModel.loading)
                    .accessibilityIdentifier("chat.channels")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 8) {
                        StatusDot(status: self.viewModel.status)
                        Button(self.viewModel.offline ? "Go online" : "Go offline") {
                            Task { await self.viewModel.toggleOffline() }
                        }
                        .disabled(self.viewModel.switching || !self.viewModel.channelReady)
                        .accessibilityIdentifier("chat.offline")
                    }
                }
            }
        }
        .task {
            // The unit tests run hosted in this app: they must not open a connection.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            await self.viewModel.start()
        }
        .sheet(isPresented: self.$showChannels) {
            ChannelRailView(viewModel: self.viewModel) { self.showChannels = false }
                .presentationDetents([.medium, .large])
        }
        .sheet(item: self.threadBinding) { message in
            ThreadView(viewModel: self.viewModel, messageId: message.id)
        }
    }

    private var threadBinding: Binding<Message?> {
        Binding(
            get: { self.viewModel.messages.first { $0.id == self.threadId } },
            set: { self.threadId = $0?.id }
        )
    }

    private var channelView: some View {
        VStack(spacing: 0) {
            if self.viewModel.switchFailed {
                Text("Couldn't switch. Try again.")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.vertical, 4)
            }
            if let error = self.viewModel.channelError {
                HStack {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("chat.channelError")
                    if !self.viewModel.channelReady {
                        Button("Try again") { Task { await self.viewModel.retryChannel() } }
                            .font(.footnote)
                            .disabled(self.viewModel.switching)
                            .accessibilityIdentifier("chat.retryChannel")
                    }
                }
                .padding(.vertical, 4)
            }
            let here = self.viewModel.people.filter { $0.channelId == self.viewModel.openId }
            Text(here.count == 1 ? "1 here now" : "\(here.count) here now")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 4)
            MessageListView(viewModel: self.viewModel) { self.threadId = $0 }
            if !self.viewModel.typers.isEmpty {
                Text(typingLine(self.viewModel.typers.map(\.name)))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .accessibilityIdentifier("chat.typing")
            }
            ComposerView(placeholder: "Message #\(self.viewModel.channel.name)",
                         disabled: !self.viewModel.channelReady || self.viewModel.switching,
                         onTyping: { self.viewModel.composerChanged($0) },
                         onSend: { self.viewModel.send($0) })
        }
    }
}

struct StatusDot: View {
    let status: ChatViewModel.Status

    var body: some View {
        Circle().fill(self.color).frame(width: 10, height: 10)
            .accessibilityLabel(self.label)
            .accessibilityIdentifier("chat.status")
    }

    private var color: Color {
        switch self.status {
        case .connected: return .green
        case .connecting: return .yellow
        case .offline: return .gray
        case .error: return .red
        }
    }

    private var label: String {
        switch self.status {
        case .connected: return "Connected"
        case .connecting: return "Connecting"
        case .offline: return "Offline"
        case .error: return "Error"
        }
    }
}
