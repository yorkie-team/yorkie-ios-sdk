/*
 * Copyright 2022 The Yorkie Authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License")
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

/**
 * `CRDTArray` represents Array data type containing logical clocks.
 *
 */
class CRDTArray: CRDTContainer {
    var createdAt: TimeTicket
    var movedAt: TimeTicket?
    var removedAt: TimeTicket?

    private var elements: RGATreeList

    init(createdAt: TimeTicket, elements: RGATreeList = RGATreeList()) {
        self.createdAt = createdAt
        self.elements = elements
    }

    /**
     * `insert` adds a new node after the the given node.
     */
    func insert(
        value: CRDTElement,
        prevCreatedAt: TimeTicket,
        executedAt: TimeTicket? = nil
    ) throws {
        try self.elements.insert(
            value,
            prevCreatedAt: prevCreatedAt,
            executedAt: executedAt
        )
    }

    /**
     * `move` moves the element identified by `createdAt` after `afterCreatedAt`.
     *
     * This is a local-context helper used by ``JSONArray`` during local edit. It delegates
     * to ``moveAfter(createdAt:prevCreatedAt:executedAt:)`` and discards the dead node
     * return value; GC pair registration happens later in ``MoveOperation/execute(root:versionVector:source:)``.
     */
    @available(*, deprecated, message: "Use moveAfter(createdAt:prevCreatedAt:executedAt:) and register the returned dead position node; this overload discards it, which is how three of the four move paths drifted from the root's accounting.")
    func move(createdAt: TimeTicket, afterCreatedAt: TimeTicket, executedAt: TimeTicket) throws {
        try self.elements.moveAfter(createdAt: createdAt, prevCreatedAt: afterCreatedAt, executedAt: executedAt)
    }

    /**
     * `moveAfter` moves the element identified by `createdAt` to after `prevCreatedAt`.
     *
     * Uses an LWW position register: the winning position is the one with the latest
     * `executedAt`. Returns the dead position node if an old position was displaced,
     * or `nil` if the move lost the LWW race, together with the size the move added
     * to the moved element. The caller must register the returned node as a GC pair
     * and book the size via ``CRDTRoot/accMovedElement(_:_:)``.
     *
     * - Parameters:
     *   - createdAt: The `createdAt` of the element to move.
     *   - prevCreatedAt: The element after which to position the moved element.
     *   - executedAt: The operation execution time used for LWW comparison.
     * - Returns: The displaced dead position node (or `nil`) and the moved element's size delta.
     * - Throws: ``YorkieError`` when the target or anchor element is not found.
     */
    @discardableResult
    func moveAfter(createdAt: TimeTicket, prevCreatedAt: TimeTicket, executedAt: TimeTicket) throws -> RGATreeListMove {
        return try self.elements.moveAfter(createdAt: createdAt, prevCreatedAt: prevCreatedAt, executedAt: executedAt)
    }

    /**
     * `getRGATreeList` returns the underlying ``RGATreeList``, used as the `GCParent`
     * when registering dead position nodes.
     */
    func getRGATreeList() -> RGATreeList {
        return self.elements
    }

    /**
     * `getAllRGANodes` returns all nodes in linked-list order, including dead position nodes.
     *
     * Used by ``CRDTRoot`` to register dead position nodes as GC pairs on snapshot restore.
     */
    func getAllRGANodes() -> [RGATreeListNode] {
        return self.elements.allNodes()
    }

    /**
     * `get` returns the element of the given createAt.
     */
    func get(createdAt: TimeTicket) throws -> CRDTElement {
        guard let node = try? self.elements.get(createdAt: createdAt), node.isRemoved == false else {
            let log = "can't find the given node: \(createdAt)"
            throw YorkieError(code: .errInvalidArgument, message: log)
        }

        return node
    }

    /**
     * `get` returns the element of the given index.
     */
    func get(index: Int) throws -> CRDTElement {
        let node = try self.elements.getNode(index: index)
        return node.value
    }

    /**
     * `getByID` returns the element of the given `createdAt`, unlike
     * ``get(createdAt:)`` regardless of whether it has since been removed.
     *
     * Used to book a move's size against the moved element even when the move
     * and a concurrent remove landed in the order that leaves the element
     * tombstoned by the time the move is accounted for.
     */
    func getByID(createdAt: TimeTicket) -> CRDTElement? {
        return try? self.elements.get(createdAt: createdAt)
    }

    /**
     * `getHead` returns dummy head element.
     */
    func getHead() -> CRDTElement {
        return self.elements.getHead()
    }

    /**
     * `getLast` returns last element.
     */
    func getLast() -> CRDTElement {
        return self.elements.getLast()
    }

    /**
     * `getPreviousCreatedAt` returns the creation time of the previous node.
     */
    func getPreviousCreatedAt(createdAt: TimeTicket) throws -> TimeTicket {
        return try self.elements.getPreviousCreatedAt(ofCreatedAt: createdAt)
    }

    /**
     * `deleteByIndex` deletes the element of given index and executedAt.
     */
    func deleteByIndex(index: Int, executedAt: TimeTicket) throws -> CRDTElement {
        return try self.elements.deleteByIndex(index: index, executedAt: executedAt)
    }

    /**
     * `set` sets the given element at the given position of the creation time.
     */
    @discardableResult
    func set(
        createdAt: TimeTicket,
        value: CRDTElement,
        executedAt: TimeTicket
    ) throws -> CRDTElement {
        return try self.elements.set(createdAt: createdAt, element: value, executedAt: executedAt)
    }

    /**
     * `getLastCreatedAt` returns the POSITION `createdAt` of the last node.
     */
    func getLastCreatedAt() -> TimeTicket {
        return self.elements.getLastCreatedAt()
    }

    /**
     * `getLastLiveCreatedAt` returns the POSITION `createdAt` of the last live slot, or the head's
     * when the array has no live element. Producers anchor on it, never on a slot seen removed.
     */
    func getLastLiveCreatedAt() -> TimeTicket {
        return self.elements.getLastLiveCreatedAt()
    }

    /**
     * `posCreatedAt` returns the current position node key for the element identified by `elemCreatedAt`.
     *
     * Mirrors the JS `posCreatedAt(elemCreatedAt)` — converts element identity to
     * position identity for use in ``MoveOperation``.
     */
    func posCreatedAt(elemCreatedAt: TimeTicket) throws -> TimeTicket {
        return try self.elements.posCreatedAt(elemCreatedAt: elemCreatedAt)
    }

    /**
     * `length` returns length of this elements.
     */
    var length: Int {
        return self.elements.length
    }

    /**
     * `getElements` returns the underlying ``RGATreeList``.
     *
     * Prefer ``getRGATreeList()`` for GC-related work; this accessor is retained for
     * compatibility with the ``Converter``.
     */
    func getElements() -> RGATreeList {
        return self.elements
    }
}

extension CRDTArray {
    /**
     * `toJSON` returns the JSON encoding of this array.
     */
    func toJSON() -> String {
        let json = self
            .map { $0.toJSON() }

        return "[\(json.joined(separator: ","))]"
    }

    /**
     * `toSortedJSON` returns the sorted JSON encoding of this array.
     */
    func toSortedJSON() -> String {
        let json = self
            .map { $0.toSortedJSON() }

        return "[\(json.joined(separator: ","))]"
    }

    /**
     * `deepcopy` copies itself deeply.
     *
     * Iterates ALL position nodes (including moved and dead ones) and reconstructs
     * each with its position timestamps, mirroring JS `CRDTArray.deepcopy`. Copying
     * only live nodes would lose moved positions and dead slots, so a later move on
     * the clone could anchor after a wrong or GC'd position.
     */
    func deepcopy() -> CRDTElement {
        let result = CRDTArray(createdAt: self.createdAt)
        for node in self.elements.allNodes() {
            if let entry = node.getElementEntry() {
                let copied = entry.element.deepcopy()
                if let posMovedAt = entry.posMovedAt {
                    try? result.elements.addMovedElement(
                        value: copied,
                        positionCreatedAt: node.getPositionCreatedAt(),
                        positionMovedAt: posMovedAt
                    )
                } else {
                    _ = try? result.elements.insert(
                        copied,
                        prevCreatedAt: result.elements.getLastCreatedAt()
                    )
                }
            } else if let removedAt = node.getPositionRemovedAt() {
                try? result.elements.addDeadPosition(
                    positionCreatedAt: node.getPositionCreatedAt(),
                    positionRemovedAt: removedAt
                )
            }
        }
        result.remove(self.removedAt)
        // `movedAt` has to survive the copy: it is what `getPositionedAt` reports,
        // and it is charged to the element's meta size, so dropping it makes a
        // deepcopy measure smaller than its source (mirrors `array.ts` deepcopy).
        result.setMovedAt(self.movedAt)
        return result
    }

    /**
     * `subPath` returns the sub path of the given element.
     */
    func subPath(createdAt: TimeTicket) throws -> String {
        return try self.elements.subPath(createdAt: createdAt)
    }

    /**
     * `purge` physically purges the given element.
     */
    func purge(element: CRDTElement) throws {
        try self.elements.purge(element)
    }

    /**
     * `purgeBarrierAt` implements `CRDTContainer.purgeBarrierAt`: purging an
     * element unlinks the position node holding it, so the array's order
     * decides when that is safe.
     */
    func purgeBarrierAt(element: CRDTElement) -> TimeTicket? {
        return self.elements.purgeBarrierAt(element: element)
    }

    /**
     * `delete` deletes  the element of the given creation time.
     */
    @discardableResult
    func delete(createdAt: TimeTicket, executedAt: TimeTicket) throws -> CRDTElement {
        return try self.elements.delete(createdAt: createdAt, executedAt: executedAt)
    }

    /**
     * `getDescendants` traverse the descendants of this array.
     */
    func getDescendants(callback: (_ element: CRDTElement, _ parent: CRDTContainer?) -> Bool) {
        for node in self.elements {
            let element = node.value
            if callback(element, self) {
                return
            }

            if let element = element as? CRDTContainer {
                element.getDescendants(callback: callback)
            }
        }
    }

    /**
     * `getDataSize` returns the data size of the array.
     */
    func getDataSize() -> DataSize {
        return .init(
            data: 0,
            meta: self.getMetaUsage()
        )
    }
}

extension CRDTArray: Sequence {
    typealias Element = CRDTElement

    func makeIterator() -> CRDTArrayIterator {
        return CRDTArrayIterator(self.elements)
    }
}

class CRDTArrayIterator: IteratorProtocol {
    private var values: [CRDTElement]
    private var iteratorNext: Int = 0

    init(_ rgaTreeList: RGATreeList) {
        self.values = rgaTreeList
            .map { $0.value }
            .filter { $0.isRemoved == false }
    }

    func next() -> CRDTElement? {
        defer {
            self.iteratorNext += 1
        }

        guard self.iteratorNext < self.values.count else {
            return nil
        }

        return self.values[self.iteratorNext]
    }
}

extension CRDTArray: CustomDebugStringConvertible {
    var debugDescription: String {
        self.toSortedJSON()
    }
}

/// Represents the size of a resource in bytes.
public struct DataSize {
    /// The size of the data in bytes.
    var data: Int

    /// The size of the metadata in bytes.
    var meta: Int

    /**
     * `addDataSizes` adds the size of a resource to the target resource.
     */
    mutating func addDataSizes(
        others: DataSize...
    ) {
        for other in others {
            self.data += other.data
            self.meta += other.meta
        }
    }

    /**
     * `subDataSize` subtracts the size of a resource from the target resource.
     */
    mutating func subDataSize(others: DataSize...) {
        for other in others {
            self.data -= other.data
            self.meta -= other.meta
        }
    }

    /**
     * `totalDataSize` calculates the total size of a resource.
     */
    var totalDataSize: Int {
        return self.data + self.meta
    }
}

/// Represents the size of a document in bytes.
public struct DocSize {
    /// The size of the live document in bytes.
    var live: DataSize

    /// The size of the garbage collected data in bytes.
    var gc: DataSize

    /**
     * `totalDocSize` calculates the total size of a document.
     */
    var totalDocSize: Int {
        return self.gc.totalDataSize + self.live.totalDataSize
    }
}

extension DocSize: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.live == rhs.live && lhs.gc == rhs.gc
    }
}

extension DataSize: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.data == rhs.data && lhs.meta == rhs.meta
    }
}
