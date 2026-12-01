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

/// `ComposerView` is the message box. It counts what would be sent, so pasted blanks do not
/// block a message, and reports typing to the caller.
struct ComposerView: View {
    let placeholder: String
    let disabled: Bool
    let onTyping: (String) -> Void
    /// Returns whether the message was accepted; the draft is cleared only then.
    let onSend: (String) -> Bool

    @State private var text = ""
    @State private var failed = false
    private let counterFrom = textMax - 50

    private var normalized: String {
        normalizeText(self.text)
    }

    private var length: Int {
        self.normalized.unicodeScalars.count
    }

    private var canSend: Bool {
        !self.disabled && toSendable(self.normalized) != nil && self.length <= textMax
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if self.failed {
                Text("Couldn't send. Your message is still here.")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("chat.sendError")
            }
            self.row
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(self.placeholder, text: self.$text, axis: .vertical)
                .lineLimit(1 ... 4)
                .textFieldStyle(.roundedBorder)
                .disabled(self.disabled)
                .accessibilityIdentifier("chat.composer")
                .onChange(of: self.text) {
                    self.failed = false
                    self.onTyping($0)
                }
                .onSubmit(self.send)
            if self.length >= self.counterFrom {
                Text("\(self.length)/\(textMax)")
                    .font(.caption)
                    .foregroundStyle(self.length > textMax ? .red : .secondary)
            }
            Button(action: self.send) {
                Image(systemName: "arrow.up.circle.fill").font(.title)
            }
            .tint(brandOrange)
            .disabled(!self.canSend)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("chat.send")
        }
    }

    private func send() {
        guard self.canSend, let clean = toSendable(self.normalized) else { return }
        if self.onSend(clean) {
            self.failed = false
            self.text = ""
        } else {
            self.failed = true
        }
    }
}
