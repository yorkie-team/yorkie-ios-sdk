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

extension ChatColor {
    /// The peer colors of the JS example (`App.css`). Orange is the brand accent.
    var color: Color {
        switch self {
        case .blue: return Color(red: 0x3C / 255, green: 0x9A / 255, blue: 0xF1 / 255)
        case .green: return Color(red: 0x23 / 255, green: 0xC1 / 255, blue: 0x76 / 255)
        case .purple: return Color(red: 0x85 / 255, green: 0x5C / 255, blue: 0xF9 / 255)
        case .yellow: return Color(red: 0xFD / 255, green: 0xC4 / 255, blue: 0x33 / 255)
        case .red: return Color(red: 0xF4 / 255, green: 0x49 / 255, blue: 0x54 / 255)
        case .orange: return Color(red: 0xFC / 255, green: 0x85 / 255, blue: 0x39 / 255)
        }
    }
}

let brandOrange = ChatColor.orange.color

struct AvatarView: View {
    let name: String
    let color: ChatColor

    var body: some View {
        Text(self.name.first.map { String($0).uppercased() } ?? "?")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(self.color.color, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }
}

/// One dot per person, in their color.
struct PeerDots: View {
    let people: [ChatPresence]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(self.people, id: \.userId) { person in
                Circle().fill(person.color.color).frame(width: 8, height: 8)
            }
        }
    }
}
