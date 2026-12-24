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

/// Ports `packages/sdk/test/unit/document/gc_seen_dead_test.ts` from yorkie-js-sdk v0.7.31
/// (yorkie-js-sdk#1580), a port of Go's `gc_seen_dead_test.go`; regression tests for
/// yorkie-team/yorkie#2443: once minVV covers a removal, no replica may name the removed node again.
///
/// Each scenario runs twice on ``AdvServer``: with collection off as the control, which must
/// converge, and with collection on. A failure with collection on is therefore caused by collection.
final class GCSeenDeadTests: XCTestCase {
    @MainActor
    private func syncAll(_ server: AdvServer, rounds: Int, gc: Bool, _ clients: AdvClient...) throws {
        for _ in 0 ..< rounds {
            for client in clients {
                try server.sync(client, gc: gc)
            }
        }
    }

    @MainActor
    private func expectConverged(_ clients: AdvClient..., file: StaticString = #filePath, line: UInt = #line) {
        for client in clients.dropFirst() {
            XCTAssertEqual(client.doc.toSortedJSON(), clients[0].doc.toSortedJSON(), file: file, line: line)
        }
    }

    /// Leaves B's pushed removal purged on C and seen, but not yet collected, on A: A has pulled it
    /// and reported it, and no reply has handed A a vector that covers it.
    @MainActor
    private func seenWindow(_ server: AdvServer, gc: Bool, _ repA: AdvClient, _ repB: AdvClient, _ repC: AdvClient) throws {
        for client in [repA, repC, repA, repB, repC] {
            try server.sync(client, gc: gc)
        }
    }

    /// Runs the scenario with collection off, which must converge, and then with collection on.
    @MainActor
    private func seenPaired(_ scenario: (Bool) throws -> Void) throws {
        try scenario(false)
        try scenario(true)
    }

    /// The #2443 shape. B attaches after A purged the tail tombstone "x", receives "x" through the
    /// change log, and appends while it holds "x" as a seen but uncollected tombstone. Append must
    /// anchor on the last live slot.
    @MainActor
    func test_late_attacher_appends_after_a_seen_tombstone() throws {
        try self.seenPaired { gc in
            let server = AdvServer()
            let cs = newAdvClients(2)
            let (repA, repB) = (cs[0], cs[1])
            try advSetArray(repA, ["x"])
            try server.sync(repA, gc: gc)
            try advUpdate(repA) { $0.remove(at: 0) }
            // A is the only attached client: its row alone makes minVV cover the removal, and A
            // purges "x".
            try self.syncAll(server, rounds: 2, gc: gc, repA)
            // B attaches with an empty vector, so its reply covers nothing.
            try server.sync(repB, gc: gc)
            if gc {
                XCTAssertEqual(repA.doc.getGarbageLength(), 0, "A purged the tombstone")
                XCTAssertEqual(repB.doc.getGarbageLength(), 1, "B holds the tombstone")
            }

            try advUpdate(repB) { $0.append("y") }
            try self.syncAll(server, rounds: 3, gc: gc, repB, repA)
            XCTAssertEqual(repA.doc.toSortedJSON(), "{\"arr\":[\"y\"]}")
            self.expectConverged(repA, repB)
        }
    }

    /// I1 for a moveAfter LWW loser. A and B move "a" concurrently and B's move wins. B applies A's
    /// move after its own; the loser slot's removedAt must be the winner's ticket, which A has not
    /// seen, so minVV covering A's move does not let B purge the slot A still holds "a" in and
    /// inserts after.
    @MainActor
    func test_move_loser_slot_is_not_purged_while_live_elsewhere() throws {
        try self.seenPaired { gc in
            let server = AdvServer()
            let cs = newAdvClients(2)
            let (repA, repB) = (cs[0], cs[1])
            try advSetArray(repA, ["a", "b", "c"])
            try self.syncAll(server, rounds: 2, gc: gc, repA, repB)

            try advUpdate(repA) { try $0.moveAfterByIndex(prevIndex: 2, targetIndex: 0) }
            try advUpdate(repB) { try $0.moveAfterByIndex(prevIndex: 1, targetIndex: 0) }
            try server.sync(repA, gc: gc)
            // B pulls A's losing move, then reports it: minVV covers A's move.
            try self.syncAll(server, rounds: 2, gc: gc, repB)

            // A has not pulled B's move: "a" is live in A's slot, at the end.
            let last = try advID(repA, 2)
            try advUpdate(repA) { try $0.insertAfter(previousID: last, value: "z") }
            try self.syncAll(server, rounds: 3, gc: gc, repA, repB)
            XCTAssertEqual(repA.doc.toSortedJSON(), "{\"arr\":[\"b\",\"a\",\"c\",\"z\"]}")
            self.expectConverged(repA, repB)
        }
    }

    /// I2 for the by-ID APIs. A captures the ticket of "b" before B removes it, sees the removal,
    /// and then passes the stale ticket while C has already purged "b". A move of a dead target is
    /// dropped, and a dead anchor re-resolves to its nearest live neighbour.
    @MainActor
    private func assertStaleTicket(_ name: String, _ op: @escaping (JSONArray, TimeTicket, [TimeTicket]) throws -> Void) throws {
        try self.seenPaired { gc in
            let server = AdvServer()
            let cs = newAdvClients(3)
            let (repA, repB, repC) = (cs[0], cs[1], cs[2])
            try advSetArray(repA, ["a", "b", "c"])
            try self.syncAll(server, rounds: 2, gc: gc, repA, repB, repC)

            let ids = try [advID(repA, 0), advID(repA, 1), advID(repA, 2)]
            try advUpdate(repB) { $0.remove(at: 1) }
            try server.sync(repB, gc: gc)
            try self.seenWindow(server, gc: gc, repA, repB, repC)
            if gc {
                XCTAssertEqual(repC.doc.getGarbageLength(), 0, "C purged \"b\" (\(name))")
                XCTAssertGreaterThan(repA.doc.getGarbageLength(), 0, "A holds \"b\" (\(name))")
            }

            try advUpdate(repA) { try op($0, ids[1], ids) }
            try self.syncAll(server, rounds: 3, gc: gc, repA, repB, repC)
            self.expectConverged(repA, repB, repC)
        }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_moveLast_target() throws {
        try self.assertStaleTicket("moveLast target") { arr, stale, _ in try arr.moveLast(id: stale) }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_moveFront_target() throws {
        try self.assertStaleTicket("moveFront target") { arr, stale, _ in try arr.moveFront(id: stale) }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_moveBefore_target() throws {
        try self.assertStaleTicket("moveBefore target") { arr, stale, ids in try arr.moveBefore(nextID: ids[0], id: stale) }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_moveAfter_target() throws {
        try self.assertStaleTicket("moveAfter target") { arr, stale, ids in try arr.moveAfter(previousID: ids[0], id: stale) }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_insertAfter_anchor() throws {
        try self.assertStaleTicket("insertAfter anchor") { arr, stale, _ in try arr.insertAfter(previousID: stale, value: "z") }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_insertBefore_anchor() throws {
        try self.assertStaleTicket("insertBefore anchor") { arr, stale, _ in try arr.insertBefore(nextID: stale, value: "z") }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_moveAfter_anchor() throws {
        try self.assertStaleTicket("moveAfter anchor") { arr, stale, ids in try arr.moveAfter(previousID: stale, id: ids[2]) }
    }

    @MainActor
    func test_stale_ticket_after_a_seen_removal_moveBefore_anchor() throws {
        try self.assertStaleTicket("moveBefore anchor") { arr, stale, ids in try arr.moveBefore(nextID: stale, id: ids[0]) }
    }
}
