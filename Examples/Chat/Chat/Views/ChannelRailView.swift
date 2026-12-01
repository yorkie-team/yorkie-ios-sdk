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

/// `ChannelRailView` lists the channels, each with one dot per person in it, then the online list.
struct ChannelRailView: View {
    @ObservedObject var viewModel: ChatViewModel
    let close: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Channels") {
                    ForEach(self.viewModel.channels) { channel in
                        Button {
                            self.close()
                            Task { await self.viewModel.openChannel(channel.id) }
                        } label: {
                            HStack {
                                Text("# \(channel.name)")
                                    .fontWeight(channel.id == self.viewModel.openId ? .bold : .regular)
                                Spacer()
                                PeerDots(people: self.viewModel.people.filter { $0.channelId == channel.id })
                            }
                        }
                        .foregroundStyle(channel.id == self.viewModel.openId ? brandOrange : .primary)
                        .disabled(self.viewModel.offline || self.viewModel.switching || (!self.viewModel.channelReady && self.viewModel.channelError == nil))
                        .accessibilityIdentifier("chat.channel.\(channel.id)")
                    }
                    if self.viewModel.offline {
                        Text("Go online to switch channels.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Online") {
                    ForEach(self.viewModel.people, id: \.userId) { person in
                        HStack {
                            AvatarView(name: person.name, color: person.color)
                            Text(person.userId == self.viewModel.me.userId ? "\(person.name) (you)" : person.name)
                            Spacer()
                            Text("#\(person.channelId)").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if self.viewModel.people.count <= 1 {
                        Text("You're alone here. Open the app on another simulator.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Yorkie Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done", action: self.close)
                }
            }
        }
    }
}
