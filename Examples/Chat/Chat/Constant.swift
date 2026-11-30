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

enum Constant {
    /// Every iOS example talks to a local Yorkie server. A simulator reaches the Mac's
    /// `localhost` directly. The `-serverAddress <url>` launch argument picks another port.
    static var serverAddress: String {
        UserDefaults.standard.string(forKey: "serverAddress") ?? "http://localhost:8080"
    }
}
