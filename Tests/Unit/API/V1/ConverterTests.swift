/*
 * Copyright 2022 The Yorkie Authors. All rights reserved.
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

class ConverterTests: XCTestCase {
    func test_data_to_hexString() {
        let array: [UInt8] = [0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
        let data = Data(bytes: array, count: array.count)

        XCTAssertEqual(data.toHexString, "000102030405aabbccddeeff")

        let data2 = Data("Hello world".utf8)

        XCTAssertEqual(data2.toHexString, "48656c6c6f20776f726c64")
    }

    func test_hexString_to_Data() {
        let array: [UInt8] = [0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
        let data = Data(bytes: array, count: array.count)

        let str = "000102030405aabbccddeeff"

        XCTAssertEqual(str.toData, data)

        // Odd length string.
        let strOddLength = "00010"

        XCTAssertTrue(strOddLength.toData == nil)

        // Invalid string.
        let strInvalid = "Hello!"

        XCTAssertTrue(strInvalid.toData == nil)
    }

    func test_hexString() {
        let array: [UInt8] = [0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
        let data = Data(bytes: array, count: array.count)

        XCTAssertEqual(data, data.toHexString.toData)

        let str = "000102030405aabbccddeeff"

        XCTAssertEqual(str.toData?.toHexString, str)
    }

    func test_checkpoint() {
        let checkpoint = Checkpoint.initial

        let converted = Converter.fromCheckpoint(Converter.toCheckpoint(checkpoint))
        XCTAssertEqual(checkpoint, converted)
    }

    func test_changeID() {
        let changeID = ChangeID.initial

        let converted = Converter.fromChangeID(Converter.toChangeID(changeID))

        XCTAssertEqual(changeID.getClientSeq(), converted.getClientSeq())
        XCTAssertEqual(changeID.getLamport(), converted.getLamport())
        XCTAssertEqual(changeID.getActorID(), converted.getActorID())
        XCTAssertEqual(changeID.toTestString, converted.toTestString)
        XCTAssertEqual(changeID.getLamportAsString(), converted.getLamportAsString())
    }

    func test_timeTicket() {
        let timeTicket = TimeTicket.initial

        let converted = Converter.fromTimeTicket(Converter.toTimeTicket(timeTicket))

        XCTAssertEqual(timeTicket, converted)
    }

    func test_chage() {
        let addOperation = AddOperation(parentCreatedAt: TimeTicket.initial,
                                        previousCreatedAt: TimeTicket.initial,
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        executedAt: TimeTicket.initial)
        let change = Change(id: ChangeID.initial, operations: [addOperation], message: "AddOperation")
        do {
            let converted = try Converter.fromChanges([Converter.toChange(change)]).first
            XCTAssertEqual(change.toTestString, converted?.toTestString)
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_chages() {
        let setOperation = SetOperation(key: "key",
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        parentCreatedAt: TimeTicket.initial,
                                        executedAt: TimeTicket.initial)

        let addOperation = AddOperation(parentCreatedAt: TimeTicket.initial,
                                        previousCreatedAt: TimeTicket.initial,
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        executedAt: TimeTicket.initial)
        let setChange = Change(id: ChangeID.initial, operations: [setOperation], message: "SetOperation")
        let addChange = Change(id: setChange.id.next(), operations: [addOperation], message: "AddOperation")
        do {
            let convertedArray = try Converter.fromChanges(Converter.toChanges([setChange, addChange]))
            XCTAssertEqual(setChange.toTestString, convertedArray[0].toTestString)
            XCTAssertEqual(addChange.toTestString, convertedArray[1].toTestString)
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_chnagePack() {
        let addOperation = AddOperation(parentCreatedAt: TimeTicket.initial,
                                        previousCreatedAt: TimeTicket.initial,
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        executedAt: TimeTicket.initial)
        let change = Change(id: ChangeID.initial, operations: [addOperation], message: "AddOperation")
        let changePack = ChangePack(key: "sample",
                                    checkpoint: Checkpoint.initial,
                                    isRemoved: false,
                                    changes: [change],
                                    versionVector: ChangeID.initial.getVersionVector())

        do {
            let converted = try Converter.fromChangePack(Converter.toChangePack(pack: changePack))
            XCTAssertEqual(changePack.getChangeSize(), converted.getChangeSize())
            XCTAssertEqual(changePack.getChanges().first?.toTestString, converted.getChanges().first?.toTestString)
            XCTAssertEqual(changePack.getCheckpoint(), converted.getCheckpoint())
            XCTAssertEqual(changePack.getDocumentKey(), converted.getDocumentKey())
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_operations() {
        let setOperation = SetOperation(key: "key",
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        parentCreatedAt: TimeTicket.initial,
                                        executedAt: TimeTicket.initial)

        do {
            let converted = try Converter.fromOperations([Converter.toOperation(setOperation)]).first as? SetOperation
            XCTAssertEqual(setOperation.toTestString, converted?.toTestString)
            XCTAssertEqual(setOperation.value.toJSON(), converted?.value.toJSON())
            XCTAssertEqual(setOperation.key, converted?.key)
            XCTAssertEqual(setOperation.effectedCreatedAt, converted?.effectedCreatedAt)
            XCTAssertEqual(setOperation.executedAt, converted?.executedAt)
            XCTAssertEqual(setOperation.parentCreatedAt, converted?.parentCreatedAt)
        } catch {
            XCTFail("\(error)")
        }

        let addOperation = AddOperation(parentCreatedAt: TimeTicket.initial,
                                        previousCreatedAt: TimeTicket.initial,
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        executedAt: TimeTicket.initial)

        do {
            let converted = try Converter.fromOperations([Converter.toOperation(addOperation)]).first as? AddOperation
            XCTAssertEqual(addOperation.toTestString, converted?.toTestString)
            XCTAssertEqual(addOperation.value.toJSON(), converted?.value.toJSON())
            XCTAssertEqual(addOperation.previousCreatedAt, converted?.previousCreatedAt)
            XCTAssertEqual(addOperation.effectedCreatedAt, converted?.effectedCreatedAt)
            XCTAssertEqual(addOperation.executedAt, converted?.executedAt)
            XCTAssertEqual(addOperation.parentCreatedAt, converted?.parentCreatedAt)
        } catch {
            XCTFail("\(error)")
        }

        let moveOperation = MoveOperation(parentCreatedAt: TimeTicket.initial,
                                          previousCreatedAt: TimeTicket.initial,
                                          createdAt: TimeTicket.initial,
                                          executedAt: TimeTicket.initial)

        do {
            let converted = try Converter.fromOperations([Converter.toOperation(moveOperation)]).first as? MoveOperation
            XCTAssertEqual(moveOperation.toTestString, converted?.toTestString)
            XCTAssertEqual(moveOperation.previousCreatedAt, converted?.previousCreatedAt)
            XCTAssertEqual(moveOperation.effectedCreatedAt, converted?.effectedCreatedAt)
            XCTAssertEqual(moveOperation.createdAt, converted?.createdAt)
            XCTAssertEqual(moveOperation.executedAt, converted?.executedAt)
            XCTAssertEqual(moveOperation.parentCreatedAt, converted?.parentCreatedAt)
        } catch {
            XCTFail("\(error)")
        }

        let removeOperation = RemoveOperation(parentCreatedAt: TimeTicket.initial,
                                              createdAt: TimeTicket.initial,
                                              executedAt: TimeTicket.initial)

        do {
            let converted = try Converter.fromOperations([Converter.toOperation(removeOperation)]).first as? RemoveOperation
            XCTAssertEqual(removeOperation.toTestString, converted?.toTestString)
            XCTAssertEqual(removeOperation.effectedCreatedAt, converted?.effectedCreatedAt)
            XCTAssertEqual(removeOperation.createdAt, converted?.createdAt)
            XCTAssertEqual(removeOperation.executedAt, converted?.executedAt)
            XCTAssertEqual(removeOperation.parentCreatedAt, converted?.parentCreatedAt)
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_operations_array() {
        let setOperation = SetOperation(key: "key",
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        parentCreatedAt: TimeTicket.initial,
                                        executedAt: TimeTicket.initial)

        let addOperation = AddOperation(parentCreatedAt: TimeTicket.initial,
                                        previousCreatedAt: TimeTicket.initial,
                                        value: Primitive(value: .null, createdAt: TimeTicket.initial),
                                        executedAt: TimeTicket.initial)

        let moveOperation = MoveOperation(parentCreatedAt: TimeTicket.initial,
                                          previousCreatedAt: TimeTicket.initial,
                                          createdAt: TimeTicket.initial,
                                          executedAt: TimeTicket.initial)

        let removeOperation = RemoveOperation(parentCreatedAt: TimeTicket.initial,
                                              createdAt: TimeTicket.initial,
                                              executedAt: TimeTicket.initial)

        do {
            let convertedArray = try Converter.fromOperations(Converter.toOperations([setOperation, addOperation, moveOperation, removeOperation]))

            if let converted = convertedArray[0] as? SetOperation {
                XCTAssertEqual(setOperation.toTestString, converted.toTestString)
                XCTAssertEqual(setOperation.value.toJSON(), converted.value.toJSON())
                XCTAssertEqual(setOperation.key, converted.key)
                XCTAssertEqual(setOperation.effectedCreatedAt, converted.effectedCreatedAt)
                XCTAssertEqual(setOperation.executedAt, converted.executedAt)
                XCTAssertEqual(setOperation.parentCreatedAt, converted.parentCreatedAt)
            } else {
                XCTFail("Operation Type mismatch!")
            }

            if let converted = convertedArray[1] as? AddOperation {
                XCTAssertEqual(addOperation.toTestString, converted.toTestString)
                XCTAssertEqual(addOperation.value.toJSON(), converted.value.toJSON())
                XCTAssertEqual(addOperation.previousCreatedAt, converted.previousCreatedAt)
                XCTAssertEqual(addOperation.effectedCreatedAt, converted.effectedCreatedAt)
                XCTAssertEqual(addOperation.executedAt, converted.executedAt)
                XCTAssertEqual(addOperation.parentCreatedAt, converted.parentCreatedAt)
            } else {
                XCTFail("Operation Type mismatch!")
            }

            if let converted = convertedArray[2] as? MoveOperation {
                XCTAssertEqual(moveOperation.toTestString, converted.toTestString)
                XCTAssertEqual(moveOperation.previousCreatedAt, converted.previousCreatedAt)
                XCTAssertEqual(moveOperation.effectedCreatedAt, converted.effectedCreatedAt)
                XCTAssertEqual(moveOperation.createdAt, converted.createdAt)
                XCTAssertEqual(moveOperation.executedAt, converted.executedAt)
                XCTAssertEqual(moveOperation.parentCreatedAt, converted.parentCreatedAt)
            } else {
                XCTFail("Operation Type mismatch!")
            }

            if let converted = convertedArray[3] as? RemoveOperation {
                XCTAssertEqual(removeOperation.toTestString, converted.toTestString)
                XCTAssertEqual(removeOperation.effectedCreatedAt, converted.effectedCreatedAt)
                XCTAssertEqual(removeOperation.createdAt, converted.createdAt)
                XCTAssertEqual(removeOperation.executedAt, converted.executedAt)
                XCTAssertEqual(removeOperation.parentCreatedAt, converted.parentCreatedAt)
            } else {
                XCTFail("Operation Type mismatch!")
            }
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_element() {
        // Object Test
        let object = CRDTObject(createdAt: TimeTicket.initial)

        // Primitive test
        object.set(key: "Boolean", value: Primitive(value: PrimitiveValue.boolean(true), createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)
        object.set(key: "null", value: Primitive(value: PrimitiveValue.null, createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)
        object.set(key: "bytes", value: Primitive(value: PrimitiveValue.bytes(Data("Data String".utf8)), createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)
        object.set(key: "int", value: Primitive(value: PrimitiveValue.integer(Int32.max), createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)
        object.set(key: "long", value: Primitive(value: PrimitiveValue.long(Int64.max), createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)
        object.set(key: "double", value: Primitive(value: PrimitiveValue.double(Double.pi), createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)
        object.set(key: "string", value: Primitive(value: PrimitiveValue.string("Hello"), createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)
        object.set(key: "date", value: Primitive(value: PrimitiveValue.date(Date()), createdAt: TimeTicket.initial), executedAt: TimeTicket.initial)

        // Array Test
        let array = CRDTArray(createdAt: TimeTicket.initial)

        do {
            try array.insert(value: object, prevCreatedAt: TimeTicket.initial)
            let converted = try Converter.fromElement(pbElement: Converter.toElement(array)) as? CRDTArray
            XCTAssertEqual(try array.get(index: 0).toSortedJSON(), try converted?.get(index: 0).toSortedJSON())
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_element_simple() {
        // Primitive test
        let boolean = Primitive(value: PrimitiveValue.boolean(true), createdAt: TimeTicket.initial)
        let null = Primitive(value: PrimitiveValue.null, createdAt: TimeTicket.initial)
        let bytes = Primitive(value: PrimitiveValue.bytes(Data("Data String".utf8)), createdAt: TimeTicket.initial)
        let intValue = Primitive(value: PrimitiveValue.integer(Int32.max), createdAt: TimeTicket.initial)
        let longValue = Primitive(value: PrimitiveValue.long(Int64.max), createdAt: TimeTicket.initial)
        let doubleValue = Primitive(value: PrimitiveValue.double(Double.pi), createdAt: TimeTicket.initial)
        let stringValue = Primitive(value: PrimitiveValue.string("Hello"), createdAt: TimeTicket.initial)
        let dateValue = Primitive(value: PrimitiveValue.date(Date()), createdAt: TimeTicket.initial)

        do {
            var converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(boolean))
            XCTAssertEqual(boolean.toJSON(), converted.toJSON())
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(null))
            XCTAssertEqual(null.toJSON(), converted.toJSON())
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(bytes))
            XCTAssertEqual(bytes.toJSON(), converted.toJSON())
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(intValue))
            XCTAssertEqual(intValue.toJSON(), converted.toJSON())
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(longValue))
            XCTAssertEqual(longValue.toJSON(), converted.toJSON())
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(doubleValue))
            XCTAssertEqual(doubleValue.toJSON(), converted.toJSON())
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(stringValue))
            XCTAssertEqual(stringValue.toJSON(), converted.toJSON())
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(dateValue))
            XCTAssertEqual(dateValue.toJSON(), converted.toJSON())

            // Object
            let object = CRDTObject(createdAt: TimeTicket.initial)

            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(object))
            XCTAssertEqual(object.toJSON(), converted.toJSON())

            object.set(key: "boolean", value: boolean, executedAt: boolean.createdAt)

            // An Object travels with its whole content, as in yorkie-js-sdk (`objectToBytes`): a value
            // a reverse operation restores carries children the wire has no other operation for.
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(object))
            XCTAssertEqual(object.toJSON(), converted.toJSON())

            // Array
            let array = CRDTArray(createdAt: TimeTicket.initial)

            try array.insert(value: object, prevCreatedAt: TimeTicket.initial)
            converted = try Converter.fromElementSimple(pbElementSimple: Converter.toElementSimple(array))
            XCTAssertEqual(array.toJSON(), converted.toJSON())
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_presence() {
        let samplePresence: PresenceData = ["a": "str", "b": 10, "c": 0.5, "d": false, "e": ["a", "b", "c"], "f": ""]

        let stringPresence = samplePresence.mapValues { $0.toJSONString ?? "" }

        let converted = Converter.fromPresence(pbPresence: Converter.toPresence(presence: stringPresence))

        XCTAssert(!(samplePresence == converted))
    }

    func test_should_encode_and_decode_tree_properly() async throws {
        let doc = Document(key: "test-doc")

        try await doc.update { root, _ in
            root.tree = JSONTree(initialRoot: JSONTreeElementNode(type: "r", children: [
                JSONTreeElementNode(type: "p", children: [JSONTreeTextNode(value: "12")]),
                JSONTreeElementNode(type: "p", children: [JSONTreeTextNode(value: "34")])
            ]))

            try (root.tree as? JSONTree)?.editByPath([0, 1], [1, 1])

            try (root.tree as? JSONTree)?.style(0, 1, ["b": "t", "i": "t"])

            let xml = (root.tree as? JSONTree)?.toXML()

            XCTAssertEqual(xml, "<r><p b=\"t\" i=\"t\">14</p></r>")

            try (root.tree as? JSONTree)?.removeStyle(0, 1, ["i"])
        }

        let xml = await(doc.getRoot().tree as? JSONTree)?.toXML()
        let size = try await(doc.getRoot().tree as? JSONTree)?.getSize()

        XCTAssertEqual(xml, "<r><p b=\"t\">14</p></r>")
        XCTAssertEqual(size, 4)

        let bytes = try await Converter.objectToBytes(obj: doc.getRootObject())
        let obj = try Converter.bytesToObject(bytes: bytes)

        let nodeSize = try await(doc.getRoot().tree as? JSONTree)?.getNodeSize()
        let nodeSize2 = (obj.get(key: "tree") as? CRDTTree)?.nodeSize

        XCTAssertEqual(nodeSize, nodeSize2)

        let size1 = try await(doc.getRoot().tree as? JSONTree)?.getSize()
        let size2 = (obj.get(key: "tree") as? CRDTTree)?.size

        XCTAssertEqual(size1, size2)
    }

    // Ported from yorkie-js-sdk v0.7.4: Converter — should persist merge state across bytes roundtrip.
    //
    // Regression test for the snapshot-roundtrip convergence bug fixed by persisting `mergedFrom`
    // and `mergedAt` on moved children. A tree that undergoes a merge and is then serialized via
    // objectToBytes must deserialize with mergedFrom/mergedAt preserved on moved children and
    // mergedInto reconstructed on the source parent by rebuildMergeState.
    func test_should_persist_merge_state_across_bytes_roundtrip() async throws {
        // given — build <root><p>a</p><p>b</p></root> then merge into <root><p>ab</p></root>
        let doc = Document(key: "test-doc")

        try await doc.update { root, _ in
            root.t = JSONTree(initialRoot: JSONTreeElementNode(type: "root", children: [
                JSONTreeElementNode(type: "p", children: [JSONTreeTextNode(value: "a")]),
                JSONTreeElementNode(type: "p", children: [JSONTreeTextNode(value: "b")])
            ]))
            // merge the two paragraphs: delete the boundary between them
            try (root.t as? JSONTree)?.edit(2, 4)
        }

        let xmlBeforeRoundtrip = await(doc.getRoot().t as? JSONTree)?.toXML()
        XCTAssertEqual(xmlBeforeRoundtrip, "<root><p>ab</p></root>")

        // when — snapshot via objectToBytes then restore via bytesToObject
        let bytes = try await Converter.objectToBytes(obj: doc.getRootObject())
        let clonedObj = try Converter.bytesToObject(bytes: bytes)

        // then — XML is preserved after roundtrip
        let clonedTree = clonedObj.get(key: "t") as? CRDTTree
        XCTAssertNotNil(clonedTree)
        XCTAssertEqual(clonedTree?.toXML(), "<root><p>ab</p></root>")

        // and — mergedFrom/mergedAt on the moved child survive serialization
        let rootNode = clonedTree?.root
        let firstP = rootNode?.children.first
        XCTAssertNotNil(firstP)

        let movedChild = firstP?.innerChildren.first { $0.mergedFrom != nil }
        XCTAssertNotNil(movedChild, "moved child should carry mergedFrom after roundtrip")
        XCTAssertNotNil(movedChild?.mergedAt, "moved child should carry mergedAt after roundtrip")

        // and — rebuildMergeState restores mergedInto on the tombstoned source parent
        let sourceParent = rootNode?.innerChildren.first { $0.isRemoved }
        XCTAssertNotNil(sourceParent, "source parent should be tombstoned")
        XCTAssertNotNil(sourceParent?.mergedInto, "rebuildMergeState should set mergedInto on tombstoned source")

        // and — the merge links point at the right nodes, not merely non-nil:
        // the moved child's mergedFrom is the tombstoned source parent, and that
        // source parent's mergedInto forwards to the surviving merge target.
        XCTAssertEqual(movedChild?.mergedFrom, sourceParent?.id, "movedChild.mergedFrom should reference the tombstoned source parent")
        XCTAssertEqual(sourceParent?.mergedInto, firstP?.id, "sourceParent.mergedInto should reference the surviving merge target")
    }

    // Ported from yorkie-js-sdk PR #1364 (commit 248551a1, yorkie-team/yorkie#2006):
    // snapshot_converter_test.ts — "should round-trip a tombstoned text attribute".
    //
    // A text attribute is tombstoned by a Style op carrying attributesToRemove. The
    // route to one through the public API is undoing a Style that introduced a
    // brand-new key: `StyleOperation.execute` collects such keys into
    // `reverseAttrsToRemove` and hands back a remove-style reverse op, whose
    // execution leaves an RHT node with `removedAt` set.
    //
    // `toTextNodes` must carry that tombstone onto the wire and `fromTextNode` must
    // restore it, exactly as the tree path already does via `toRHT`/`fromRHT`.
    // Without that, the tombstone decodes as a live attribute stamped with the
    // removal's own ticket -- the newest ticket in play -- so it wins LWW against
    // every older write, and the GC pair is lost as well.
    func test_should_round_trip_a_tombstoned_text_attribute() async throws {
        // given — undo a style that introduced a brand-new "bold" key, so the
        // reverse operation removes it, tombstoning the attribute rather than
        // dropping it.
        let doc = Document(key: "test-doc")

        try await doc.update { root, _ in
            root.text = JSONText()
            _ = (root.text as? JSONText)?.edit(0, 0, "hello")
        }
        try await doc.update { root, _ in
            _ = (root.text as? JSONText)?.setStyle(0, 5, ["bold": "true"])
        }

        let canUndo = await doc.canUndo
        XCTAssertTrue(canUndo)
        try await doc.undo()

        let liveRoot = await doc.getRootObject()
        XCTAssertEqual(liveRoot.toSortedJSON(), "{\"text\":[{\"val\":\"hello\"}]}", "the undone attribute must not render")

        let garbageLength = await doc.getGarbageLength()
        XCTAssertEqual(garbageLength, 1, "the tombstone is one GC pair")

        // Size baseline. `doc.getDocSize()` is a running total accumulated op by
        // op, and its `live` half carries an unrelated, pre-existing drift here:
        // when RHT.remove supersedes a live attribute node with a tombstone node,
        // only the tombstone's size is moved out of live, so the superseded node's
        // bytes are never released. Recomputing a root from the very same object
        // graph (no converter involved) shows it, so that fresh accounting is the
        // apples-to-apples baseline for "what a snapshot round-trip should
        // reproduce". The `gc` half is undrifted, and is checked against the live
        // document directly.
        let copiedObject = try XCTUnwrap(liveRoot.deepcopy() as? CRDTObject)
        let baseline = CRDTRoot(rootObject: copiedObject)

        // when — round-trip through the snapshot converter.
        let bytes = try Converter.objectToBytes(obj: liveRoot)
        let rebuiltObject = try Converter.bytesToObject(bytes: bytes)
        let rebuiltRoot = CRDTRoot(rootObject: rebuiltObject)

        let docSize = await doc.getDocSize()

        // then — the same four equalities the JS/Go side asserts.
        XCTAssertEqual(rebuiltRoot.toSortedJSON(), liveRoot.toSortedJSON(), "content must match after a snapshot round-trip")
        XCTAssertEqual(rebuiltRoot.garbageLength, garbageLength, "garbage length must match after a snapshot round-trip")
        XCTAssertEqual(rebuiltRoot.getDocSize().gc, docSize.gc, "gc size must match after a snapshot round-trip")
        XCTAssertEqual(rebuiltRoot.getDocSize().live, baseline.getDocSize().live, "live size must match after a snapshot round-trip")

        // and — the restored tombstone must be genuinely collectable.
        XCTAssertEqual(rebuiltRoot.garbageCollect(minSyncedVersionVector: maxVectorOf(actors: [])), 1, "the restored tombstone must be collectable")
        XCTAssertEqual(rebuiltRoot.garbageLength, 0)
    }

    // A snapshot written by iOS before 0.7.23 encoded the RGATreeSplit head
    // sentinel. Decoding it must not insert it as an extra node.
    func test_should_skip_an_encoded_text_head_sentinel() async throws {
        // given — a text, and its encoding with a head sentinel prepended the way
        // older iOS snapshots carried it.
        let doc = Document(key: "test-doc")
        try await doc.update { root, _ in
            root.text = JSONText()
            _ = (root.text as? JSONText)?.edit(0, 0, "hello")
        }
        let rootObject = await doc.getRootObject()
        let text = try XCTUnwrap(rootObject.get(key: "text") as? CRDTText)
        var pbText = Converter.toText(text).text
        var head = PbTextNode()
        head.id = Converter.toTextNodeID(id: RGATreeSplitNodeID.initial)
        pbText.nodes.insert(head, at: 0)
        pbText.nodes.insert(head, at: 0)

        // when
        let decoded = Converter.fromText(pbText)

        // then — the same content and the same size as the source text.
        XCTAssertEqual(decoded.toJSON(), text.toJSON())
        XCTAssertEqual(decoded.getDataSize(), text.getDataSize())
        XCTAssertEqual(Converter.toText(decoded).text.nodes.count, pbText.nodes.count - 2)
    }

    // MARK: presence patch (yorkie-js-sdk#1477)

    func test_presence_patch_goes_on_the_wire_with_only_the_changed_keys() throws {
        let patch = PresenceChange.patch(presence: ["cursor": "1"], full: ["name": "\"a\"", "cursor": "1"])

        let pb = Converter.toPresenceChange(presenceChange: patch)

        XCTAssertEqual(pb.type, .patch)
        XCTAssertEqual(pb.presence.data, ["cursor": "1"])
        XCTAssertTrue(pb.removedKeys.isEmpty)
    }

    func test_presence_patch_decodes_without_a_full_presence() throws {
        var pb = PbPresenceChange()
        pb.type = .patch
        pb.presence.data = ["cursor": "2"]

        let decoded = try Converter.fromPresenceChange(pbPresenceChange: pb)

        guard case .patch(let presence, let full) = decoded else {
            return XCTFail("expected a patch, got \(decoded)")
        }
        XCTAssertEqual(presence, ["cursor": "2"])
        XCTAssertNil(full)
    }

    func test_presence_patch_round_trips_through_a_change() throws {
        let change = Change(id: ChangeID.initial,
                            operations: [],
                            presenceChange: .patch(presence: ["cursor": "1"], full: ["name": "\"a\"", "cursor": "1"]))

        let converted = try XCTUnwrap(Converter.fromChanges(Converter.toChanges([change])).first)

        guard case .patch(let presence, let full) = converted.presenceChange else {
            return XCTFail("expected a patch, got \(String(describing: converted.presenceChange))")
        }
        XCTAssertEqual(presence, ["cursor": "1"])
        XCTAssertNil(full, "`full` is local state and never crosses the wire")
    }

    func test_persisted_change_writes_a_patch_as_the_put_of_its_full_presence() throws {
        let full = ["name": "\"a\"", "cursor": "1"]
        let change = Change(id: ChangeID.initial, operations: [], presenceChange: .patch(presence: ["cursor": "1"], full: full))

        let persisted = try Converter.toPersistedChange(change)

        XCTAssertEqual(persisted.presenceChange.type, .put)
        XCTAssertEqual(persisted.presenceChange.presence.data, full)

        // A patch with no `full` (never minted locally) cannot be widened, so it is written as is.
        let bare = Change(id: ChangeID.initial, operations: [], presenceChange: .patch(presence: ["cursor": "1"], full: nil))
        XCTAssertEqual(try Converter.toPersistedChange(bare).presenceChange.type, .patch)
    }

    func test_persisted_change_remembers_that_a_put_was_minted_as_a_patch() throws {
        let full = ["name": "\"a\"", "cursor": "1"]
        let patch = Change(id: ChangeID.initial, operations: [], presenceChange: .patch(presence: ["cursor": "1"], full: full))
        let put = Change(id: ChangeID.initial, operations: [], presenceChange: .put(presence: full))

        let restoredPatch = try XCTUnwrap(Converter.fromPersistedChanges([Converter.toPersistedChange(patch)]).first)
        let restoredPut = try XCTUnwrap(Converter.fromPersistedChanges([Converter.toPersistedChange(put)]).first)

        XCTAssertTrue(restoredPatch.wasMintedAsPresencePatch)
        XCTAssertFalse(restoredPut.wasMintedAsPresencePatch)

        // Persisting the restored change again keeps the mark, so it survives any number of restarts.
        let again = try XCTUnwrap(Converter.fromPersistedChanges([Converter.toPersistedChange(restoredPatch)]).first)
        XCTAssertTrue(again.wasMintedAsPresencePatch)

        // The mark is local-only: it never reaches a pushed change, and an undo mark is independent.
        XCTAssertTrue(Converter.toChange(restoredPatch).unknownFields.data.isEmpty)
        XCTAssertFalse(restoredPatch.isUndoRedo)
    }

    func test_persisted_change_keeps_the_undo_and_the_patch_marks_apart() throws {
        let full = ["name": "\"a\""]
        var change = Change(id: ChangeID.initial, operations: [], presenceChange: .patch(presence: ["name": "\"a\""], full: full))
        change.markAsUndoRedo()

        let restored = try XCTUnwrap(Converter.fromPersistedChanges([Converter.toPersistedChange(change)]).first)

        XCTAssertTrue(restored.isUndoRedo)
        XCTAssertTrue(restored.wasMintedAsPresencePatch)
    }

    // MARK: - RevisionSummary (yorkie-js-sdk revision_converter_test.ts)

    func test_revision_summary_carries_the_server_seq_and_epoch_anchor() {
        var pbRevision = PbRevisionSummary()
        pbRevision.id = "rev-1"
        pbRevision.label = "v1"
        pbRevision.description_p = "first"
        pbRevision.snapshot = "{\"counter\":1}"
        pbRevision.createdAt.seconds = 1_781_222_400
        pbRevision.serverSeq = 42
        pbRevision.epoch = 3

        let revision = Converter.fromRevisionSummary(pbRevision)

        XCTAssertEqual(revision.id, "rev-1")
        XCTAssertEqual(revision.label, "v1")
        XCTAssertEqual(revision.description, "first")
        XCTAssertEqual(revision.snapshot, "{\"counter\":1}")
        XCTAssertEqual(revision.createdAt, Date(timeIntervalSince1970: 1_781_222_400))
        XCTAssertEqual(revision.serverSeq, 42)
        XCTAssertEqual(revision.epoch, 3)
    }

    func test_revision_summary_keeps_int64_values_beyond_the_double_safe_range_exact() {
        let big = (Int64(1) << 53) + 1
        var pbRevision = PbRevisionSummary()
        pbRevision.serverSeq = big
        pbRevision.epoch = big

        let revision = Converter.fromRevisionSummary(pbRevision)

        XCTAssertEqual(revision.serverSeq, big)
        XCTAssertEqual(revision.epoch, big)
    }

    /// A server older than v0.7.32 does not send the fields.
    func test_revision_summary_defaults_the_anchor_to_zero_when_the_server_omits_it() {
        var pbRevision = PbRevisionSummary()
        pbRevision.id = "rev-old"

        let revision = Converter.fromRevisionSummary(pbRevision)

        XCTAssertEqual(revision.serverSeq, 0)
        XCTAssertEqual(revision.epoch, 0)
    }
}
