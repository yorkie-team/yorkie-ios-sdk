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

import XCTest
@testable import Yorkie
#if SWIFT_TEST
@testable import YorkieTestHelper
#endif

final class ManualModeOnlineClientsTests: XCTestCase {
    let rpcAddress = "http://localhost:8080"

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition()
    }

    @MainActor
    func test_changeSyncMode_manual_clears_the_online_clients_of_the_client_that_went_manual() async throws {
        let docKey = "\(self.description)-\(Date().description)".toDocKey

        let c1 = Client(rpcAddress)
        let c2 = Client(rpcAddress)
        // Register the teardown before activating, so a failure of the second activate() still
        // cleans up the first client. Deactivating a client that never activated is harmless.
        addTeardownBlock {
            _ = try? await c1.deactivate()
            _ = try? await c2.deactivate()
        }
        try await c1.activate()
        try await c2.activate()

        let doc1 = Document(key: docKey)
        let doc2 = Document(key: docKey)
        try await c1.attach(doc1, ["name": "a"], .realtime)
        try await c2.attach(doc2, ["name": "b"], .realtime)

        let bothSeen = await waitUntil { doc1.getPresences().count == 2 && doc2.getPresences().count == 2 }
        XCTAssertTrue(bothSeen)

        try c1.changeSyncMode(doc1, .manual)

        // The other client sees the unwatch, as before.
        let otherSawLeave = await waitUntil { doc2.getPresences().count == 1 }
        XCTAssertTrue(otherSawLeave)

        // The client that went manual no longer sees anybody else, as in the JS SDK.
        let selfOnly = await waitUntil(2) { doc1.getPresences().count == 1 }
        XCTAssertTrue(selfOnly)
        XCTAssertEqual(doc1.getPresences(true).count, 0)

        try c1.changeSyncMode(doc1, .realtime)
        let backOnline = await waitUntil { doc1.getPresences().count == 2 && doc2.getPresences().count == 2 }
        XCTAssertTrue(backOnline)

        try await c1.detach(doc1)
        try await c2.detach(doc2)
    }
}
