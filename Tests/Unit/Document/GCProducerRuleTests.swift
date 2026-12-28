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

/// Ports `packages/sdk/test/unit/document/gc_producer_rule_test.ts` from yorkie-js-sdk v0.7.31
/// (yorkie-js-sdk#1580), itself a port of Go's `gc_producer_rule_test.go`: once a replica has
/// seen a node dead, it never names that node in an operation it produces. Each test builds the
/// window in which a peer has already collected a node while the producer has seen its removal
/// but not collected it yet (yorkie#2443), then has the producer emit the operation that used to
/// name the node.
final class GCProducerRuleTests: XCTestCase {
    /// Three clients that all hold arr = ["a", "b", "c"].
    @MainActor
    private func trio() throws -> (AdvServer, AdvClient, AdvClient, AdvClient) {
        let server = AdvServer()
        let cs = newAdvClients(3)
        try advSetArray(cs[0], ["a", "b", "c"])
        for _ in 0 ..< 2 {
            try advSync(server, gc: true, cs[0], cs[1], cs[2])
        }
        return (server, cs[0], cs[1], cs[2])
    }

    /// Run after the removal reached the server: `c` collects it while `a` has applied it but has
    /// not collected it yet.
    @MainActor
    private func window(_ server: AdvServer, _ repA: AdvClient, _ repC: AdvClient) throws {
        try advSync(server, gc: true, repA, repC, repA, repC)
        XCTAssertEqual(repC.doc.getGarbageLength(), 0, "c must have collected the removal")
        XCTAssertGreaterThan(repA.doc.getGarbageLength(), 0, "a must hold the removal uncollected")
    }

    /// Pushes a's change and has b and c apply it, then checks that all three converge.
    @MainActor
    private func deliver(_ server: AdvServer, _ repA: AdvClient, _ repB: AdvClient, _ repC: AdvClient) throws {
        try advSync(server, gc: true, repA, repB, repC, repA, repB, repC)
        XCTAssertEqual(advArr(repB), advArr(repA))
        XCTAssertEqual(advArr(repC), advArr(repA))
    }

    @MainActor
    func test_append_after_a_seen_tail_removal_anchors_on_the_last_live_slot() throws {
        let (server, repA, repB, repC) = try trio()
        try advUpdate(repB) { $0.remove(at: 2) }
        try advSync(server, gc: true, repB)
        try window(server, repA, repC)
        try advUpdate(repA) { $0.append("d") }
        try deliver(server, repA, repB, repC)
        XCTAssertEqual(advArr(repC), "[\"a\",\"b\",\"d\"]")
    }

    @MainActor
    func test_moveLast_after_a_seen_tail_removal_anchors_on_the_last_live_slot() throws {
        let (server, repA, repB, repC) = try trio()
        try advUpdate(repB) { $0.remove(at: 2) }
        try advSync(server, gc: true, repB)
        try window(server, repA, repC)
        let first = try advID(repA, 0)
        try advUpdate(repA) { try $0.moveLast(id: first) }
        try deliver(server, repA, repB, repC)
        XCTAssertEqual(advArr(repC), "[\"b\",\"a\"]")
    }

    /// K2 is an open decision upstream: these two pin the unchanged behaviour.
    @MainActor
    func test_set_on_an_unmoved_element_stays_ArraySet() throws {
        let (_, repA, _, _) = try trio()
        try advUpdate(repA) { try $0.setValue(index: 1, value: 7) }
        let ops = advPendingOps(repA)
        XCTAssertEqual(ops.count, 1)
        XCTAssertTrue(ops[0] is ArraySetOperation)
    }

    @MainActor
    func test_set_on_a_moved_element_stays_ArraySet() throws {
        let (_, repA, _, _) = try trio()
        let moved = try advID(repA, 0)
        try advUpdate(repA) { try $0.moveAfterByIndex(prevIndex: 2, targetIndex: 0) }
        XCTAssertEqual(try advID(repA, 2), moved)
        try advUpdate(repA) { try $0.setValue(index: 2, value: 7) }
        let ops = advPendingOps(repA)
        XCTAssertEqual(ops.count, 2)
        XCTAssertTrue(ops[0] is MoveOperation)
        XCTAssertTrue(ops[1] is ArraySetOperation)
    }

    @MainActor
    func test_LWW_loser_slot_carries_the_winning_move_on_every_replica() throws {
        let (server, repA, repB, _) = try trio()
        // Concurrent moves. Whichever loses leaves a dead slot whose removedAt must be the winning
        // move on both replicas, and in a snapshot.
        try advUpdate(repA) { try $0.moveAfterByIndex(prevIndex: 2, targetIndex: 0) }
        try advUpdate(repB) { try $0.moveAfterByIndex(prevIndex: 1, targetIndex: 0) }
        try advSync(server, gc: false, repA, repB, repA)
        XCTAssertEqual(advArr(repB), advArr(repA))

        let arrA = try advCRDTArray(repA)
        let arrB = try advCRDTArray(repB)
        var slotsA = advDeadSlots(arrA)
        var slotsB = advDeadSlots(arrB)
        XCTAssertEqual(slotsA.count, 2, "first slot and the loser slot")

        // A snapshot keeps each dead slot's removedAt.
        for client in [repA, repB] {
            let bytes = try Converter.objectToBytes(obj: client.doc.getRootObject())
            let object = try Converter.bytesToObject(bytes: bytes)
            let restored = try XCTUnwrap(object.get(key: "arr") as? CRDTArray)
            XCTAssertEqual(advDeadSlots(restored), try advDeadSlots(advCRDTArray(client)))
        }

        // The first slot dies with whichever move a replica applies first, so its removedAt differs
        // and either is sound. The loser slot must carry the winner on both.
        for element in arrA {
            slotsA.removeValue(forKey: element.createdAt.toIDString)
            slotsB.removeValue(forKey: element.createdAt.toIDString)
        }
        XCTAssertEqual(slotsA.count, 1)
        XCTAssertEqual(slotsB, slotsA)
        _ = arrB
    }

    @MainActor
    private func assertTargetIsNoOp(_ name: String, _ move: @escaping (JSONArray, TimeTicket, [TimeTicket]) throws -> Void) throws {
        let (server, repA, repB, repC) = try trio()
        let ids = try [advID(repA, 0), advID(repA, 1), advID(repA, 2)]
        let stale = ids[1]
        try advUpdate(repB) { $0.remove(at: 1) }
        try advSync(server, gc: true, repB)
        try window(server, repA, repC)
        try advUpdate(repA) { try move($0, stale, ids) }
        XCTAssertEqual(advPendingOps(repA).count, 0, "\(name) of a seen-removed target must produce nothing")
        try self.deliver(server, repA, repB, repC)
        XCTAssertEqual(advArr(repC), "[\"a\",\"c\"]", name)
    }

    @MainActor
    func test_moveLast_of_a_seen_removed_target_is_a_no_op() throws {
        try self.assertTargetIsNoOp("moveLast") { arr, target, _ in try arr.moveLast(id: target) }
    }

    @MainActor
    func test_moveFront_of_a_seen_removed_target_is_a_no_op() throws {
        try self.assertTargetIsNoOp("moveFront") { arr, target, _ in try arr.moveFront(id: target) }
    }

    @MainActor
    func test_moveBefore_of_a_seen_removed_target_is_a_no_op() throws {
        try self.assertTargetIsNoOp("moveBefore") { arr, target, ids in
            try arr.moveBefore(nextID: ids[0], id: target)
        }
    }

    @MainActor
    func test_moveAfter_of_a_seen_removed_target_is_a_no_op() throws {
        try self.assertTargetIsNoOp("moveAfter") { arr, target, ids in
            try arr.moveAfter(previousID: ids[0], id: target)
        }
    }

    @MainActor
    func test_deleteByID_of_a_seen_removed_target_is_a_no_op() throws {
        try self.assertTargetIsNoOp("deleteByID") { arr, target, _ in
            // Decision 3: an already-removed element returns the held element, as JS does.
            XCTAssertNotNil(arr.remove(byID: target))
        }
    }

    /// The by-ID anchors: a prev this replica has seen removed re-resolves to the nearest live
    /// element before it, as a removed next already does.
    @MainActor
    private func assertAnchorNamesNearestLiveSlot(_ name: String, _ op: @escaping (JSONArray, TimeTicket, [TimeTicket]) throws -> Void) throws {
        let (server, repA, repB, repC) = try trio()
        let ids = try [advID(repA, 0), advID(repA, 1), advID(repA, 2)]
        let stale = ids[1]
        try advUpdate(repB) { $0.remove(at: 1) }
        try advSync(server, gc: true, repB)
        try window(server, repA, repC)
        // "a" is the nearest live element before the removed "b".
        let live = try advCRDTArray(repA).posCreatedAt(elemCreatedAt: advID(repA, 0))
        try advUpdate(repA) { try op($0, stale, ids) }
        let ops = advPendingOps(repA)
        XCTAssertEqual(ops.count, 1, name)
        if let add = ops.first as? AddOperation {
            XCTAssertEqual(add.previousCreatedAt.toIDString, live.toIDString, name)
        } else if let move = ops.first as? MoveOperation {
            XCTAssertEqual(move.previousCreatedAt.toIDString, live.toIDString, name)
        } else {
            XCTFail("\(name): unexpected operation \(String(describing: ops.first))")
        }
        try self.deliver(server, repA, repB, repC)
    }

    @MainActor
    func test_insertAfter_with_a_seen_removed_anchor_names_the_nearest_live_slot() throws {
        try self.assertAnchorNamesNearestLiveSlot("insertAfter") { arr, anchor, _ in try arr.insertAfter(previousID: anchor, value: "z") }
    }

    @MainActor
    func test_insertBefore_with_a_seen_removed_anchor_names_the_nearest_live_slot() throws {
        try self.assertAnchorNamesNearestLiveSlot("insertBefore") { arr, anchor, _ in try arr.insertBefore(nextID: anchor, value: "z") }
    }

    @MainActor
    func test_moveAfter_with_a_seen_removed_anchor_names_the_nearest_live_slot() throws {
        try self.assertAnchorNamesNearestLiveSlot("moveAfter") { arr, anchor, ids in
            try arr.moveAfter(previousID: anchor, id: ids[2])
        }
    }

    @MainActor
    func test_moveBefore_with_a_seen_removed_anchor_names_the_nearest_live_slot() throws {
        try self.assertAnchorNamesNearestLiveSlot("moveBefore") { arr, anchor, ids in
            try arr.moveBefore(nextID: anchor, id: ids[2])
        }
    }

    /// The decided divergence from JS (which falls back to the raw id): a previous element that is
    /// no longer held at all, because it was collected, still throws on `moveAfter`, and the failed
    /// update leaves no pending operation.
    @MainActor
    func test_moveAfter_with_a_purged_anchor_throws_and_leaves_no_pending_op() throws {
        let (server, repA, repB, repC) = try trio()
        let purged = try advID(repA, 1)
        let live = try advID(repA, 2)
        try advUpdate(repB) { $0.remove(at: 1) }
        try advSync(server, gc: true, repB)
        for _ in 0 ..< 3 {
            try advSync(server, gc: true, repA, repB, repC)
        }
        XCTAssertEqual(repA.doc.getGarbageLength(), 0, "a must have collected the removal")
        let array = try advCRDTArray(repA)
        XCTAssertNil(array.getByID(createdAt: purged), "the removed element must be purged")

        XCTAssertThrowsError(try advUpdate(repA) { try $0.moveAfter(previousID: purged, id: live) })
        XCTAssertEqual(advPendingOps(repA).count, 0)
        XCTAssertEqual(advArr(repA), "[\"a\",\"c\"]")
    }

    /// The order change accepted as K1. An append made after a seen tail removal anchors on the last
    /// live slot, so it lands before a concurrent, older insert at that slot. Without the rule it
    /// anchors on the tombstone and lands after it: ["a","b","y","e"].
    @MainActor
    func test_append_order_after_a_seen_tail_removal_K1() throws {
        let (server, repA, repB, repC) = try trio()
        try advUpdate(repB) { $0.remove(at: 2) }
        try advSync(server, gc: true, repB)
        let second = try advID(repC, 1)
        try advUpdate(repC) { try $0.insertAfter(previousID: second, value: "y") }
        try advSync(server, gc: true, repA)
        try advUpdate(repA) { $0.append("e") }
        try deliver(server, repA, repB, repC)
        XCTAssertEqual(advArr(repC), "[\"a\",\"b\",\"e\",\"y\"]")
    }
}
