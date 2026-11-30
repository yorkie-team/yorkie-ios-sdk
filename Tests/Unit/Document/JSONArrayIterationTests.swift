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

/// A null element must not end the iteration of a `JSONArray`: the elements after it are
/// still there, and JS iterates them too (yielding `null` for the null one). A local update
/// cannot put a null in an array, but a JS peer can, so the array is built from CRDT elements.
@MainActor
final class JSONArrayIterationTests: XCTestCase {
    private func makeArray(_ values: [PrimitiveValue]) throws -> (array: CRDTArray, list: JSONArray) {
        let actor = "000000000000000000000001"
        let array = CRDTArray(createdAt: TimeTicket(lamport: 1, delimiter: 0, actorID: actor))
        var previous = array.getLastCreatedAt()
        for (index, value) in values.enumerated() {
            let element = Primitive(value: value, createdAt: TimeTicket(lamport: Int64(index + 2), delimiter: 0, actorID: actor))
            try array.insert(value: element, prevCreatedAt: previous)
            previous = element.createdAt
        }
        return (array, JSONArray(target: array, changeContext: ChangeContext(prevID: ChangeID.initial, root: CRDTRoot())))
    }

    func test_iteration_yields_null_elements_and_continues_after_them() throws {
        let (array, list) = try self.makeArray([.null, .integer(1), .string("two"), .null, .integer(4)])

        var seen = [String]()
        for element in list {
            seen.append(element is NSNull ? "null" : "\(element)")
        }
        XCTAssertEqual(seen, ["null", "1", "two", "null", "4"])
        XCTAssertEqual(array.toJSON(), "[null,1,\"two\",null,4]")
    }

    func test_wrapped_iteration_does_not_stop_at_a_counter_text_or_tree() throws {
        let actor = "000000000000000000000001"
        let array = CRDTArray(createdAt: TimeTicket(lamport: 1, delimiter: 0, actorID: actor))
        let elements: [CRDTElement] = [
            Primitive(value: .integer(1), createdAt: TimeTicket(lamport: 2, delimiter: 0, actorID: actor)),
            CRDTCounter<Int32>(value: 5, createdAt: TimeTicket(lamport: 3, delimiter: 0, actorID: actor)),
            CRDTText(rgaTreeSplit: RGATreeSplit<CRDTTextValue>(), createdAt: TimeTicket(lamport: 4, delimiter: 0, actorID: actor)),
            Primitive(value: .string("x"), createdAt: TimeTicket(lamport: 5, delimiter: 0, actorID: actor))
        ]
        var previous = array.getLastCreatedAt()
        for element in elements {
            try array.insert(value: element, prevCreatedAt: previous)
            previous = element.createdAt
        }
        let list = JSONArray(target: array, changeContext: ChangeContext(prevID: ChangeID.initial, root: CRDTRoot()))

        let wrapped = Array(list.elements())

        XCTAssertEqual(wrapped.count, 4)
        XCTAssertTrue(wrapped[0] is Primitive)
        XCTAssertTrue(wrapped[1] is JSONCounter<Int32>)
        XCTAssertTrue(wrapped[2] is JSONText)
        XCTAssertTrue(wrapped[3] is Primitive)
    }
}
