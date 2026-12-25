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

/// A by-ID or by-index insert after a MOVED element has to anchor on the element's current slot
/// (its position identity), not on its first, now dead, slot: the element's `createdAt` is still the
/// key of that first slot. JS converts with `posCreatedAt` (try/catch fallback to the raw id) in
/// `insertAfter`, `insertAfterByIndex` and `splice`.
final class GCAnchorConversionTests: XCTestCase {
    /// ["a","b","c"] with "a" moved after "c": ["b","c","a"].
    @MainActor
    private func moved(_ values: [Any]) throws -> AdvClient {
        let client = newAdvClients(1)[0]
        try advSetArray(client, values)
        try advUpdate(client) { try $0.moveAfterByIndex(prevIndex: 2, targetIndex: 0) }
        return client
    }

    @MainActor
    private func assertAnchor(_ client: AdvClient, element: TimeTicket, _ message: String) throws {
        let want = try advCRDTArray(client).posCreatedAt(elemCreatedAt: element)
        let adds = advPendingOps(client).compactMap { $0 as? AddOperation }
        XCTAssertEqual(adds.last?.previousCreatedAt.toIDString, want.toIDString, message)
    }

    @MainActor
    func test_insertAfter_a_moved_previous_element_anchors_on_its_current_slot() throws {
        let client = try moved(["a", "b", "c"])
        let moved = try advID(client, 2)
        try advUpdate(client) { _ = try $0.insertAfter(previousID: moved, value: "x") }
        XCTAssertEqual(advArr(client), "[\"b\",\"c\",\"a\",\"x\"]")
        try self.assertAnchor(client, element: moved, "insertAfter")
    }

    @MainActor
    func test_insertIntegerAfter_a_moved_previous_element_anchors_on_its_current_slot() throws {
        let client = try moved([1, 2, 3])
        let moved = try advID(client, 2)
        try advUpdate(client) { _ = try $0.insertIntegerAfter(index: 2, value: 9) }
        XCTAssertEqual(advArr(client), "[2,3,1,9]")
        try self.assertAnchor(client, element: moved, "insertIntegerAfter")
    }

    @MainActor
    func test_splice_after_a_moved_previous_element_anchors_on_its_current_slot() throws {
        let client = try moved(["a", "b", "c"])
        let moved = try advID(client, 2)
        try advUpdate(client) { _ = try $0.splice(start: 3, deleteCount: 0, items: "x", "y") }
        XCTAssertEqual(advArr(client), "[\"b\",\"c\",\"a\",\"x\",\"y\"]")
        let adds = advPendingOps(client).compactMap { $0 as? AddOperation }
        let want = try advCRDTArray(client).posCreatedAt(elemCreatedAt: moved)
        XCTAssertEqual(adds[adds.count - 2].previousCreatedAt.toIDString, want.toIDString)
    }
}
