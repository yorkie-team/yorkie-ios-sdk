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

// An attach whose response is lost on its way back leaves the server holding the attachment.
// The response is really dropped here (`loseResponses`), so the server registers it. The test
// checks the client attaches the key again anyway (yorkie-team/yorkie-js-sdk#1569).
//
// Requires a yorkie server at localhost:8080.

import XCTest
@testable import Yorkie

final class OrphanAttachIntegrationTests: XCTestCase {
    let rpcAddress = "http://localhost:8080"

    private typealias Methods = YorkieServiceClient.Metadata.Methods

    @MainActor
    func test_attaches_a_key_again_after_its_response_was_lost() async throws {
        let client = Client(self.rpcAddress, isMockingEnabled: true)
        try await client.activate()
        self.addTeardownBlock { try? await client.deactivate() }
        let docKey = "\(Date().timeIntervalSince1970)-\(self.name)".toDocKey
        let doc = Document(key: docKey)

        client.loseResponses(for: Methods.attachDocument)
        do {
            try await client.attach(doc, [:], .manual)
            XCTFail("the attach whose response was lost must fail")
        } catch {}

        // the server registered it; the retry still succeeds
        try await client.attach(doc, [:], .manual)
        XCTAssertEqual(doc.status, .attached)

        try await client.detach(doc)
        XCTAssertEqual(doc.status, .detached)
    }
}
