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
    let onSend: (String) -> Void

    @State private var text = ""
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
        HStack(alignment: .bottom, spacing: 8) {
            TextField(self.placeholder, text: self.$text, axis: .vertical)
                .lineLimit(1 ... 4)
                .textFieldStyle(.roundedBorder)
                .disabled(self.disabled)
                .accessibilityIdentifier("chat.composer")
                .onChange(of: self.text) { self.onTyping($0) }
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
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func send() {
        guard self.canSend, let clean = toSendable(self.normalized) else { return }
        self.onSend(clean)
        self.text = ""
    }
}
