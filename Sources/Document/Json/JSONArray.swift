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

import Foundation

/**
 * `JSONArray` represents JSON array, but unlike regular JSON, it has time
 * tickets created by a logical clock to resolve conflicts.
 */
public class JSONArray: CustomDebugStringConvertible {
    static let notAppend = -1
    static let notFound = -1

    private var target: CRDTArray!
    private var context: ChangeContext!

    public init() {}

    init(target: CRDTArray, changeContext: ChangeContext) {
        self.target = target
        self.context = changeContext
    }

    /**
     * `getID` returns the ID, `TimeTicket` of this Object.
     */
    public func getID() -> TimeTicket {
        return self.target.createdAt
    }

    /**
     * `getElementByID` returns the element for the given ID.
     */
    public func getElement(byID createdAt: TimeTicket) -> Any? {
        guard let value = try? target.get(createdAt: createdAt) else {
            Logger.error("The value does not exist. - createdAt: \(createdAt)")
            return nil
        }

        return toWrappedElement(from: value)
    }

    /**
     * `getElement` returns the element for the given index.
     */
    func getElement(byIndex index: Int) -> Any? {
        guard let value = try? target.get(index: index) else {
            Logger.error("The value does not exist. - index: \(index)")
            return nil
        }

        return toWrappedElement(from: value)
    }

    /**
     * `setInteger` sets the element of the given index.
     */
    @discardableResult
    func setValue(index: Int, value: Any) throws -> Any? {
        guard let prev = try? target.get(index: index) else {
            throw YorkieError(
                code: .errInvalidArgument,
                message: "index out of bounds: \(index)"
            )
        }

        let ticket = self.context.issueTimeTicket
        if let number = value as? Int {
            let element = Primitive(value: .long(Int64(number)), createdAt: ticket)
            let copiedValue = element.deepcopy()
            self.context.push(
                operation: ArraySetOperation(
                    parentCreatedAt: self.target.createdAt,
                    createdAt: prev.createdAt,
                    value: copiedValue,
                    executedAt: ticket
                )
            )

            // NOTE(hackerwins): The set has to be applied to the clone as well, not
            // only in ``ArraySetOperation/execute(root:versionVector:source:)``. This
            // path runs against the clone the updater is given, so leaving it out
            // makes the clone's accounting drift from the document the operation is
            // replayed on -- and it is the clone's `docSize` that
            // ``Document/update(_:message:)`` measures against `maxSizeLimit`.
            //
            // The displaced element has to be registered here too, the same way
            // ``JSONObject`` registers the value it replaces.
            let removed = try self.target.set(createdAt: prev.createdAt, value: element, executedAt: ticket)
            self.context.registerElement(element, parent: self.target)
            self.context.registerRemovedElement(removed)

            return toWrappedElement(from: self.target)
        } else {
            throw YorkieError(
                code: .errNotReady,
                message: "This function does not support other types"
            )
        }
    }

    /**
     * `insertIntegerAfter` inserts a value after the given index.
     */
    @discardableResult
    func insertIntegerAfter(index: Int, value: Int) throws -> Any? {
        guard let prev = try? target.get(index: index) else {
            throw YorkieError(
                code: .errInvalidArgument,
                message: "index out of bounds: \(index)"
            )
        }

        let ticket = self.context.issueTimeTicket
        let element = Primitive(value: .long(Int64(value)), createdAt: ticket)
        // Anchor on the element's current slot: its `createdAt` is still the key of its first slot
        // when it has been moved.
        let anchor = self.insertAnchor(of: prev.createdAt)
        try self.target.insert(value: element, prevCreatedAt: anchor)
        self.context.registerElement(element, parent: self.target)
        self.context.push(
            operation: AddOperation(
                parentCreatedAt: self.target.createdAt,
                previousCreatedAt: anchor,
                value: element.deepcopy(),
                executedAt: ticket
            )
        )

        return toWrappedElement(from: self.target)
    }

    /**
     * `moveAfterByIndex` moves the element after the given index.
     */
    func moveAfterByIndex(
        prevIndex: Int,
        targetIndex: Int
    ) throws {
        guard let prevElem = try? self.target.get(index: prevIndex) else {
            throw YorkieError(
                code: .errInvalidArgument,
                message: "index out of bounds: \(prevIndex)"
            )
        }
        guard let targetElem = try? target.get(index: targetIndex) else {
            throw YorkieError(
                code: .errInvalidArgument,
                message: "index out of bounds: \(targetIndex)"
            )
        }
        // Delegate to moveAfterInternal so the element-identity anchor is
        // converted to position identity, matching JS moveAfterByIndexInternal.
        try self.moveAfterInternal(previousCreatedAt: prevElem.createdAt, createdAt: targetElem.createdAt)
    }

    /**
     * `getLast` returns the last element of this array.
     */
    func getLast() -> Any? {
        let value = self.target.getLast()
        return toWrappedElement(from: value)
    }

    /**
     * `remove` removes the element of the given ID.
     */
    @discardableResult
    public func remove(byID createdAt: TimeTicket) -> Any? {
        guard let removed = try? removeInternal(byID: createdAt) else {
            return nil
        }
        return toWrappedElement(from: removed)
    }

    /**
     * `insertAfter` inserts a value after the given previous element.
     */
    @discardableResult
    func insertAfter(previousID: TimeTicket, value: Any) throws -> Any? {
        let inserted = try insertAfterInternal(previousCreatedAt: self.insertAnchor(of: previousID), value: value)
        return toWrappedElement(from: inserted)
    }

    /**
     * `insertBefore` inserts a value before the given next element.
     */
    @discardableResult
    func insertBefore(nextID: TimeTicket, value: Any) throws -> Any? {
        let inserted = try insertBeforeInternal(nextCreatedAt: nextID, value: value)
        return toWrappedElement(from: inserted)
    }

    /**
     * `moveBefore` moves the element before the given next element.
     */
    func moveBefore(nextID: TimeTicket, id: TimeTicket) throws {
        try self.moveBeforeInternal(nextCreatedAt: nextID, createdAt: id)
    }

    /**
     * `moveAfter` moves the element after the given previous element.
     */
    func moveAfter(previousID: TimeTicket, id: TimeTicket) throws {
        try self.moveAfterInternal(previousCreatedAt: previousID, createdAt: id)
    }

    /**
     * `moveFront` moves the element before the first element.
     */
    func moveFront(id: TimeTicket) throws {
        try self.moveFrontInternal(createdAt: id)
    }

    /**
     * `moveLast` moves the element after the last element.
     */
    func moveLast(id: TimeTicket) throws {
        try self.moveLastInternal(createdAt: id)
    }

    /// A null element gives `nil` here, but `NSNull()` when iterating: iteration needs a value
    /// for it, because `nil` ends the loop.
    subscript(index: Int) -> Any? {
        guard let value = try? self.target.get(index: index) else {
            return nil
        }
        return toJSONElement(from: value)
    }

    /// - Returns: The number of elements.
    @discardableResult
    public func append(_ value: Any) -> Int {
        self.push(value)
    }

    public func append(values: [Any]) {
        self.push(values: values)
    }

    @discardableResult
    public func remove(at index: Int) -> Any? {
        Logger.trace("array[\(index)]")
        if let value = self.removeInternal(byIndex: index) {
            return toJSONElement(from: value)
        }

        return nil
    }

    func push(values: [Any]) {
        for value in values {
            self.push(value)
        }
    }

    /// - Returns: The number of elements.
    @discardableResult
    func push(_ value: Any) -> Int {
        if let value = value as? JSONObjectable {
            let length = self.push(JSONObject())
            let appendedIndex = length - 1
            let jsonObject = self[appendedIndex] as? JSONObject
            jsonObject?.set(value.toJsonObject)
            return length
        } else if let value = value as? [String: Any] {
            let length = self.push(JSONObject())
            let appendedIndex = length - 1
            let jsonObject = self[appendedIndex] as? JSONObject
            jsonObject?.set(value)
            return length
        } else if let value = value as? [Any] {
            let length = self.push(JSONArray())
            let appendedIndex = length - 1
            let jsonArray = self[appendedIndex] as? JSONArray
            for item in value.toJsonArray {
                jsonArray?.push(item)
            }

            return length
        } else {
            return self.pushInternal(value)
        }
    }

    func length() -> Int {
        return self.target.length
    }

    @discardableResult
    func remove(index: Int) -> CRDTElement? {
        Logger.trace("array[\(index)]")
        return self.removeInternal(byIndex: index)
    }

    /**
     * `pushInternal` pushes the value to the target array.
     */
    /// - Returns: The number of elements.
    @discardableResult
    private func pushInternal(_ value: Any) -> Int {
        let appendedElement = try? self.insertAfterInternal(previousCreatedAt: self.target.getLastLiveCreatedAt(), value: value)
        guard appendedElement != nil else {
            return Self.notAppend
        }
        return self.target.length
    }

    /// Returns whether this replica holds the element of the given creation time and has seen it
    /// removed. An element that is not held at all is left to the lookup that follows, which reports
    /// it as before.
    private func isRemovedTarget(_ createdAt: TimeTicket) -> Bool {
        return self.target.getByID(createdAt: createdAt)?.isRemoved == true
    }

    /// Returns the position identity to anchor on for an insert or a move after the element of the
    /// given creation time.
    ///
    /// A removed element is a slot this replica has seen dead, and a peer may already have
    /// collected it, so the anchor re-resolves to the nearest live element before it (or the head),
    /// as `moveBefore` resolves a removed `next`. Otherwise the element identity is converted to the
    /// identity of its current position slot. Throws for an element this replica does not hold.
    private func resolvePrevAnchor(_ previousCreatedAt: TimeTicket) throws -> TimeTicket {
        if let prev = self.target.getByID(createdAt: previousCreatedAt), prev.isRemoved {
            return try self.target.getPreviousCreatedAt(createdAt: prev.createdAt)
        }
        return try self.target.posCreatedAt(elemCreatedAt: previousCreatedAt)
    }

    /// Like ``resolvePrevAnchor(_:)``, but an id this replica does not hold as an element is used as
    /// it is, as the JS `insertAfter` does: it may already be a position identity (for example the
    /// last slot).
    private func insertAnchor(of createdAt: TimeTicket) -> TimeTicket {
        return (try? self.resolvePrevAnchor(createdAt)) ?? createdAt
    }

    /**
     * `moveBeforeInternal` moves the given `createdAt` element
     * after the previously created element.
     */
    private func moveBeforeInternal(nextCreatedAt: TimeTicket, createdAt: TimeTicket) throws {
        // A target this replica has seen removed produces nothing, before a ticket is issued or
        // the clone is touched: a peer may already have collected it.
        guard !self.isRemovedTarget(createdAt) else { return }
        let ticket = self.context.issueTimeTicket
        let previousCreatedAt = try target.getPreviousCreatedAt(createdAt: nextCreatedAt)
        try self.registerMove(createdAt: createdAt, prevCreatedAt: previousCreatedAt, executedAt: ticket)
        let operation = MoveOperation(
            parentCreatedAt: target.createdAt,
            previousCreatedAt: previousCreatedAt,
            createdAt: createdAt,
            executedAt: ticket
        )
        self.context.push(operation: operation)
    }

    /**
     * `moveAfterInternal` moves the given `createdAt` element
     * after the specific element.
     *
     * Converts the element-identity `previousCreatedAt` to its current POSITION identity
     * before building the ``MoveOperation``, matching the JS `moveAfterInternal` which calls
     * `this.target.posCreatedAt(previousCreatedAt)`.
     */
    private func moveAfterInternal(previousCreatedAt: TimeTicket, createdAt: TimeTicket) throws {
        // A target this replica has seen removed produces nothing, before a ticket is issued or
        // the clone is touched: a peer may already have collected it.
        guard !self.isRemovedTarget(createdAt) else { return }
        // A previous element this replica has seen removed re-resolves to the nearest live element
        // before it; an unknown (purged) one still throws.
        let ticket = self.context.issueTimeTicket
        let prevPosCreatedAt = try self.resolvePrevAnchor(previousCreatedAt)
        let operation = MoveOperation(
            parentCreatedAt: self.target.createdAt,
            previousCreatedAt: prevPosCreatedAt,
            createdAt: createdAt,
            executedAt: ticket
        )
        self.context.push(operation: operation)

        try self.registerMove(createdAt: createdAt, prevCreatedAt: prevPosCreatedAt, executedAt: ticket)
    }

    /// Moves an element on the clone and registers the position node the move abandons.
    ///
    /// `MoveOperation` registers that node against the root; leaving it unregistered here
    /// made the clone's `docSize` disagree with the root's after any array move -- and the
    /// clone's is what ``Document/update(_:_:)`` measures against `maxSizeLimit`. Every move
    /// entry point goes through this, so the four public move APIs cannot drift apart again.
    private func registerMove(createdAt: TimeTicket, prevCreatedAt: TimeTicket, executedAt: TimeTicket) throws {
        let result = try self.target.moveAfter(
            createdAt: createdAt,
            prevCreatedAt: prevCreatedAt,
            executedAt: executedAt
        )

        // The `movedAt` stamp is part of the moved element's size; see
        // `CRDTRoot.accMovedElement` for why it cannot simply go to live.
        if let element = self.target.getByID(createdAt: createdAt) {
            self.context.accMovedElement(element, result.movedDiff)
        }

        if let deadNode = result.deadNode {
            // A dead position node holds no element, so `getDataSize` never counted
            // it into live -- `gcOnlySize` says "add to gc, take nothing out of live".
            self.context.registerGCPair(GCPair(parent: self.target.getRGATreeList(), child: deadNode, gcOnlySize: deadNode.getDataSize()))
        }
    }

    /**
     * `moveFrontInternal` moves the given `createdAt` element
     * at the first of array.
     */
    private func moveFrontInternal(createdAt: TimeTicket) throws {
        // A target this replica has seen removed produces nothing, before a ticket is issued or
        // the clone is touched: a peer may already have collected it.
        guard !self.isRemovedTarget(createdAt) else { return }
        let ticket = self.context.issueTimeTicket
        let head = self.target.getHead()
        try self.registerMove(createdAt: createdAt, prevCreatedAt: head.createdAt, executedAt: ticket)
        let operation = MoveOperation(parentCreatedAt: target.createdAt, previousCreatedAt: head.createdAt, createdAt: createdAt, executedAt: ticket)
        self.context.push(operation: operation)
    }

    /**
     * `moveAfterInternal` moves the given `createdAt` element
     * at the last of array.
     */
    private func moveLastInternal(createdAt: TimeTicket) throws {
        // A target this replica has seen removed produces nothing, before a ticket is issued or
        // the clone is touched: a peer may already have collected it.
        guard !self.isRemovedTarget(createdAt) else { return }
        let ticket = self.context.issueTimeTicket
        let last = self.target.getLastLiveCreatedAt()
        try self.registerMove(createdAt: createdAt, prevCreatedAt: last, executedAt: ticket)
        let operation = MoveOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: last, createdAt: createdAt, executedAt: ticket)
        self.context.push(operation: operation)
    }

    /**
     * `insertAfterInternal` inserts the value after the previously created element.
     */
    @discardableResult
    private func insertAfterInternal(previousCreatedAt: TimeTicket, value: Any) throws -> CRDTElement {
        let ticket = self.context.issueTimeTicket

        if let value = Primitive.type(of: value) {
            let primitive = Primitive(value: value, createdAt: ticket)
            let clone = primitive.deepcopy()

            try self.target.insert(value: clone, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(clone, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: primitive, executedAt: ticket)
            self.context.push(operation: operation)

            return primitive
        } else if let array = value as? [Any] {
            let crdtArray = CRDTArray(createdAt: ticket)
            guard let clone = crdtArray.deepcopy() as? CRDTArray else {
                throw YorkieError(code: .errUnexpected, message: "Failed to cast array.deepcopy() to CRDTArray")
            }

            try self.target.insert(value: clone, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(clone, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: crdtArray.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            let child = JSONArray(target: clone, changeContext: self.context)
            for element in array {
                child.pushInternal(element)
            }
            // `clone`, not `crdtArray`: the clone is what was inserted and what the members
            // were pushed into. `insertAfter` wraps this return in a proxy and hands it to
            // the caller, so returning the detached original gives them a proxy whose writes
            // land nowhere the clone can see -- the root still takes them, because operations
            // address by `createdAt`, so the two silently disagree.
            return clone
        } else if let dictionary = value as? [String: Any] {
            // An object literal, accepted the way `[Any]` above is. Without this branch a
            // dictionary fell through to the `errUnimplemented` throw, so an app could not
            // insert a nested object into an array at all.
            //
            // This closes the API gap, NOT the operation-shape one: like the `[Any]` branch,
            // it inserts an empty container and then pushes the members as their own
            // operations. `buildCRDTElement` in `json/element.ts` builds children first and
            // pushes a single `Add`, so iOS still emits a different sequence than the JS SDK
            // for every nested literal. Closing that means porting `buildCRDTElement`, which
            // is a change to how both proxies construct elements.
            let crdtObject = CRDTObject(createdAt: ticket)
            guard let clone = crdtObject.deepcopy() as? CRDTObject else {
                throw YorkieError(code: .errUnexpected, message: "Failed to cast object.deepcopy() to CRDTObject")
            }

            try self.target.insert(value: clone, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(clone, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: crdtObject.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            let child = JSONObject(target: clone, context: self.context)
            child.set(dictionary)
            // See the note in the `[Any]` branch above: the inserted clone is what the
            // caller's proxy has to target.
            return clone
        } else if value is JSONArray {
            let crdtArray = CRDTArray(createdAt: ticket)
            guard let clone = crdtArray.deepcopy() as? CRDTArray else {
                throw YorkieError(code: .errUnexpected, message: "Failed to cast array.deepcopy() to CRDTArray")
            }

            try self.target.insert(value: clone, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(clone, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: crdtArray.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            // `clone` for the same reason as the two branches above: it is what was inserted,
            // so it is what the caller's proxy has to target.
            return clone
        } else if value is JSONObject {
            let crdtObject = CRDTObject(createdAt: ticket)

            try self.target.insert(value: crdtObject, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(crdtObject, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: crdtObject.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)
            return crdtObject
        } else if let element = value as? JSONCounter<Int32>, let value = element.value as? Int32 {
            let counter = CRDTCounter<Int32>(value: value, createdAt: ticket)
            element.initialize(context: self.context, counter: counter)

            try self.target.insert(value: counter, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(counter, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: counter.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            return counter
        } else if let element = value as? JSONCounter<Int64>, let value = element.value as? Int64 {
            let counter = CRDTCounter<Int64>(value: value, createdAt: ticket)
            element.initialize(context: self.context, counter: counter)

            try self.target.insert(value: counter, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(counter, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: counter.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            return counter
        } else if let element = value as? JSONDedupCounter {
            let counter = CRDTCounter<Int32>(dedupWithCreatedAt: ticket)
            element.initialize(context: self.context, counter: counter)

            try self.target.insert(value: counter, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(counter, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: counter.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            return counter
        } else if let element = value as? JSONText {
            let text = CRDTText(rgaTreeSplit: RGATreeSplit(), createdAt: ticket)
            element.initialize(context: self.context, text: text)

            try self.target.insert(value: text, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(text, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: text.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            return text
        } else if let element = value as? JSONTree {
            guard let root = try? element.buildRoot(context) else {
                throw YorkieError(code: .errUnexpected, message: "Can't build root!")
            }
            let tree = CRDTTree(root: root, createdAt: ticket)
            element.initialize(context: self.context, tree: tree)

            try self.target.insert(value: tree, prevCreatedAt: previousCreatedAt)
            self.context.registerElement(tree, parent: self.target)

            let operation = AddOperation(parentCreatedAt: self.target.createdAt, previousCreatedAt: previousCreatedAt, value: tree.deepcopy(), executedAt: ticket)
            self.context.push(operation: operation)

            return tree
        }

        throw YorkieError(code: .errUnimplemented, message: "Unsupported type of value: \(type(of: value))")
    }

    /**
     * `insertBeforeInternal` inserts the value before the previously created element.
     */
    private func insertBeforeInternal(nextCreatedAt: TimeTicket, value: Any) throws -> CRDTElement {
        try self.insertAfterInternal(previousCreatedAt: self.target.getPreviousCreatedAt(createdAt: nextCreatedAt), value: value)
    }

    /**
     * `removeInternal` deletes target element of given index.
     */
    @discardableResult
    private func removeInternal(byIndex index: Int) -> CRDTElement? {
        let ticket = self.context.issueTimeTicket
        guard let removed = try? self.target.deleteByIndex(index: index, executedAt: ticket) else {
            return nil
        }

        let operation = RemoveOperation(parentCreatedAt: target.createdAt, createdAt: removed.createdAt, executedAt: ticket)
        self.context.push(operation: operation)
        self.context.registerRemovedElement(removed)
        return removed
    }

    /**
     * `removeInternal` deletes the element of the given ID.
     */
    @discardableResult
    private func removeInternal(byID createdAt: TimeTicket) throws -> CRDTElement {
        // An element this replica has seen removed is removed already: a Remove would name a slot a
        // peer may have collected. The held element is returned, as a no-op.
        if let held = self.target.getByID(createdAt: createdAt), held.isRemoved {
            return held
        }
        let ticket = self.context.issueTimeTicket
        let removed = try self.target.delete(createdAt: createdAt, executedAt: ticket)

        let operation = RemoveOperation(parentCreatedAt: self.target.createdAt, createdAt: removed.createdAt, executedAt: ticket)
        self.context.push(operation: operation)
        self.context.registerRemovedElement(removed)

        return removed
    }

    /**
     * `splice` is a method to remove elements from the array.
     */
    @discardableResult
    func splice(start: Int, deleteCount: Int? = nil, items: Any...) throws -> [Any] {
        let length = self.target.length
        let from = start >= 0 ? Swift.min(start, length) : Swift.max(length + start, 0)

        let to: Int
        if let deleteCount {
            if deleteCount < 0 {
                to = from
            } else {
                to = Swift.min(from + deleteCount, length)
            }
        } else {
            to = length
        }

        var removeds: [Any] = []

        for _ in from ..< to {
            if let removed = removeInternal(byIndex: from),
               let element = toJSONElement(from: removed)
            {
                removeds.append(element)
            }
        }

        if items.isEmpty == false {
            var previousID: TimeTicket
            if from == 0 {
                previousID = self.target.getHead().id
            } else {
                previousID = try self.insertAnchor(of: self.target.get(index: from - 1).id)
            }

            for item in items {
                let newElement = try insertAfterInternal(previousCreatedAt: previousID, value: item)
                previousID = newElement.id
            }
        }

        return removeds
    }

    private func adaptedFromIndex(length: Int, fromIndex: Int?) -> Int {
        let result: Int
        if let fromIndex {
            if fromIndex < 0 {
                result = Swift.max(fromIndex + length, 0)
            } else {
                result = fromIndex
            }
        } else {
            result = 0
        }

        return result
    }

    /**
     * `includes` returns true if the given element is in the array.
     */
    func includes(searchElement: Any, fromIndex: Int? = nil) -> Bool {
        let length = self.target.length

        let from = self.adaptedFromIndex(length: length, fromIndex: fromIndex)

        if from >= length {
            return false
        }

        if let searchValue = Primitive.type(of: searchElement) {
            let array = self.target.compactMap { toJSONElement(from: $0) }
            let searchRange = Array(array[from...])
            return searchRange.contains { element in
                guard let value = Primitive.type(of: element) else {
                    return false
                }

                return value == searchValue
            }
        }

        guard let searchId = (searchElement as? JSONDatable)?.crdtElement.id else {
            return false
        }

        for index in from ..< length {
            guard let id = try? target.get(index: index).id else {
                continue
            }
            if id == searchId {
                return true
            }
        }

        return false
    }

    /**
     * `indexOf` returns the index of the given element.
     */
    func indexOf(_ searchElement: Any, fromIndex: Int? = nil) -> Int {
        let length = self.target.length
        let from = self.adaptedFromIndex(length: length, fromIndex: fromIndex)

        if from >= length {
            return Self.notFound
        }

        if let searchValue = Primitive.type(of: searchElement) {
            let array = self.target.compactMap { toJSONElement(from: $0) }
            let searchRange = Array(array[from...])
            return searchRange.firstIndex { element in
                guard let value = Primitive.type(of: element) else {
                    return false
                }

                return value == searchValue

            } ?? Self.notFound
        }

        guard let searchId = (searchElement as? JSONDatable)?.crdtElement.id else {
            return Self.notFound
        }

        for index in from ..< length {
            guard let id = try? target.get(index: index).id else {
                continue
            }
            if id == searchId {
                return index
            }
        }
        return Self.notFound
    }

    /**
     * `lastIndexOf` returns the last index of the given element.
     */
    func lastIndexOf(_ searchElement: Any, fromIndex: Int? = nil) -> Int {
        let length = self.target.length

        let from: Int
        if let fromIndex {
            if fromIndex >= length {
                from = length - 1
            } else {
                from = fromIndex < 0 ? fromIndex + length : fromIndex
            }
        } else {
            from = length - 1
        }

        if from < 0 {
            return Self.notFound
        }

        if let searchValue = Primitive.type(of: searchElement) {
            let array = self.target.compactMap { toJSONElement(from: $0) }
            let searchRange = Array(array[0 ... from])
            return searchRange.lastIndex { element in
                guard let value = Primitive.type(of: element) else {
                    return false
                }

                return value == searchValue

            } ?? Self.notFound
        }

        guard let searchId = (searchElement as? JSONDatable)?.crdtElement.id else {
            return Self.notFound
        }

        for index in stride(from: from, to: 0, by: -1) {
            guard let id = try? self.target.get(index: index).id else {
                continue
            }

            if id == searchId {
                return index
            }
        }
        return Self.notFound
    }

    public var debugDescription: String {
        self.target.debugDescription
    }
}

extension JSONArray: JSONDatable {
    var changeContext: ChangeContext {
        self.context
    }

    var crdtElement: CRDTElement {
        self.target
    }
}

extension JSONArray {
    var toArray: [Any] {
        self.target.compactMap {
            toJSONElement(from: $0)
        }
    }
}

extension JSONArray: Sequence {
    public typealias Element = Any

    public func makeIterator() -> JSONArrayIterator {
        return JSONArrayIterator(self.target, self.context)
    }
}

public class JSONArrayIterator: IteratorProtocol {
    private var values: [CRDTElement]
    private var iteratorNext: Int = 0
    private let context: ChangeContext

    init(_ crdtArray: CRDTArray, _ context: ChangeContext) {
        self.context = context
        self.values = []
        for element in crdtArray {
            self.values.append(element)
        }
    }

    /// A null element is yielded as `NSNull()` (`subscript` gives `nil` for it).
    public func next() -> Any? {
        defer {
            self.iteratorNext += 1
        }

        guard self.iteratorNext < self.values.count else {
            return nil
        }

        // A null element is `NSNull()`, as `null` is in JS: returning `nil` would end the
        // iteration at the first null and hide every element after it.
        let value = self.values[self.iteratorNext]
        return ElementConverter.toJSONElement(from: value, context: self.context) ?? NSNull()
    }
}

public extension JSONArray {
    /**
     * `elements` returns a sequence of wrapped elements including CRDT metadata.
     */
    func elements() -> JSONArrayWrappedSequence {
        JSONArrayWrappedSequence(self.target, self.context)
    }
}

public struct JSONArrayWrappedSequence: Sequence {
    private let target: CRDTArray
    private let context: ChangeContext

    init(_ target: CRDTArray, _ context: ChangeContext) {
        self.target = target
        self.context = context
    }

    public func makeIterator() -> JSONArrayWrappedIterator {
        JSONArrayWrappedIterator(self.target, self.context)
    }
}

public class JSONArrayWrappedIterator: IteratorProtocol {
    private var values: [CRDTElement]
    private var iteratorNext: Int = 0
    private let context: ChangeContext

    init(_ crdtArray: CRDTArray, _ context: ChangeContext) {
        self.context = context
        self.values = []
        for element in crdtArray {
            self.values.append(element)
        }
    }

    public func next() -> Any? {
        defer {
            self.iteratorNext += 1
        }

        guard self.iteratorNext < self.values.count else {
            return nil
        }

        // Counters, Text and Tree have no wrapped form: fall back to their JSON wrapper, and give
        // `NSNull()` for anything else, so that no element ends the iteration early.
        let value = self.values[self.iteratorNext]
        return ElementConverter.toWrappedElement(from: value, context: self.context)
            ?? ElementConverter.toJSONElement(from: value, context: self.context)
            ?? NSNull()
    }
}
