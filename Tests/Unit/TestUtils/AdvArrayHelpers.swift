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
@testable import Yorkie

/// Helpers shared by the GC producer-rule tests (yorkie-js-sdk v0.7.31, `gc_producer_rule_test.ts`
/// and `gc_seen_dead_test.ts`): array access on an ``AdvClient`` document through the proxy, the
/// CRDT array behind it, and the operations still pending in the local change log.

/// Runs `body` on the `arr` array of the client's document in one `update`.
@MainActor
func advUpdate(_ client: AdvClient, _ body: @escaping (JSONArray) throws -> Void) throws {
    try client.doc.update { root, _ in
        guard let arr = root.arr as? JSONArray else {
            throw YorkieError(code: .errInvalidArgument, message: "arr is not an array")
        }
        try body(arr)
    }
}

/// Sets `arr` of the client's document to the given strings.
@MainActor
func advSetArray(_ client: AdvClient, _ values: [Any]) throws {
    try client.doc.update { root, _ in root.arr = values }
}

/// The CRDT array behind `arr`.
@MainActor
func advCRDTArray(_ client: AdvClient) throws -> CRDTArray {
    try XCTUnwrapCRDT(client.doc.getRootObject().get(key: "arr") as? CRDTArray)
}

private func XCTUnwrapCRDT<T>(_ value: T?) throws -> T {
    guard let value else {
        throw YorkieError(code: .errInvalidArgument, message: "arr is not a CRDTArray")
    }
    return value
}

/// The element ID (`createdAt`) of the live element at `index`.
@MainActor
func advID(_ client: AdvClient, _ index: Int) throws -> TimeTicket {
    try advCRDTArray(client).get(index: index).createdAt
}

/// `arr` as a JSON string, e.g. `["a","b"]`.
@MainActor
func advArr(_ client: AdvClient) -> String {
    let json = client.doc.toSortedJSON()
    let prefix = "{\"arr\":"
    guard json.hasPrefix(prefix), json.hasSuffix("}") else {
        return json
    }
    return String(json.dropFirst(prefix.count).dropLast())
}

/// The operations of the local changes that were not pushed yet.
@MainActor
func advPendingOps(_ client: AdvClient) -> [Yorkie.Operation] {
    client.doc.createChangePack().getChanges().flatMap { $0.operations }
}

/// Maps the position `createdAt` of every dead position slot of `arr` to its `removedAt`.
@MainActor
func advDeadSlots(_ array: CRDTArray) -> [String: String] {
    var slots = [String: String]()
    for node in array.getAllRGANodes() where node.getElementEntry() == nil {
        if let removedAt = node.getPositionRemovedAt() {
            slots[node.getPositionCreatedAt().toIDString] = removedAt.toIDString
        }
    }
    return slots
}

/// Pushes and pulls the given clients in order.
@MainActor
func advSync(_ server: AdvServer, gc: Bool, _ clients: AdvClient...) throws {
    for client in clients {
        try server.sync(client, gc: gc)
    }
}
