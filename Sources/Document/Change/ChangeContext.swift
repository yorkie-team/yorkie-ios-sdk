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
 * `ChangeContext` is used to record the context of modification when editing
 * a document. Each time we add an operation, a new time ticket is issued.
 * Finally returns a Change after the modification has been completed.
 */
class ChangeContext {
    private let prevID: ChangeID
    private let nextID: ChangeID

    private let root: CRDTRoot
    private var operations: [Operation]
    var presenceChange: PresenceChange?
    private let message: String?
    private let events: [AttachedChangeEvent]
    private var delimiter: UInt32

    init(prevID: ChangeID, root: CRDTRoot, message: String? = nil, events: [AttachedChangeEvent] = []) {
        self.prevID = prevID
        self.nextID = prevID.next()
        self.root = root
        self.message = message
        self.events = events
        self.operations = []
        self.delimiter = TimeTicket.Values.initialDelimiter
    }

    func deepcopy() -> ChangeContext {
        let clone = ChangeContext(
            prevID: self.prevID,
            root: self.root.deepcopy(),
            message: self.message,
            events: self.events
        )

        clone.operations = self.operations
        clone.delimiter = self.delimiter

        return clone
    }

    /**
     * `push` pushes the given operation to this context.
     */
    func push(operation: Operation) {
        self.operations.append(operation)
    }

    /**
     * `registerElement` registers the given element to the root.
     */
    func registerElement(_ element: CRDTElement, parent: CRDTContainer) {
        self.root.registerElement(element, parent: parent)
    }

    /**
     * `registerRemovedElement` register removed element for garbage collection.
     */
    func registerRemovedElement(_ element: CRDTElement) {
        self.root.registerRemovedElement(element)
    }

    /**
     * `registerGCPair` registers the given pair to hash table.
     */
    func registerGCPair(_ pair: GCPair) {
        self.root.registerGCPair(pair)
    }

    /**
     * `getNextID` returns the next ID of this context. It will be set to the
     * document for the next change.returns the next ID of this context.
     */
    func getNextID() -> ChangeID {
        if self.operations.isEmpty {
            return self.prevID
                .next(true)
                .setLamport(self.prevID.getLamport())
                .setVersionVector(self.prevID.getVersionVector())
        }
        return self.nextID
    }

    /**
     * `toChange` creates a new instance of Change in this context.
     */
    func toChange() -> Change {
        let id = self.operations.isEmpty ? self.prevID.next(true) : self.nextID
        return Change(
            id: id,
            operations: self.operations,
            presenceChange: self.presenceChange,
            message: self.message,
            events: self.events
        )
    }

    /**
     * `hasPresenceChange` returns whether a presence change was registered during
     * this context. Used by `Document.update` to detect a presence emit when the
     * document was attached with `disablePresence: true`.
     */
    func hasPresenceChange() -> Bool {
        return self.presenceChange != nil
    }

    /**
     * `dropPresenceChange` clears any presence change registered during this
     * context. Used by `Document.update` to silently drop presence emits on
     * documents attached with `disablePresence: true`. After dropping, the change
     * carries only its operations (if any); when the context was presence-only the
     * resulting `hasChange` returns false and no `Change` is enqueued.
     */
    func dropPresenceChange() {
        self.presenceChange = nil
    }

    /**
     * `isPresenceOnlyChange` returns whether this context is only for presence
     * change or not.
     */
    var isPresenceOnlyChange: Bool {
        return self.operations.isEmpty
    }

    /**
     * `hasChange` returns whether this context has change or not.
     */
    var hasChange: Bool {
        self.operations.isEmpty == false || self.presenceChange != nil
    }

    /**
     * `issueTimeTicket` creates a time ticket to be used to create a new operation.
     */
    var issueTimeTicket: TimeTicket {
        self.delimiter += 1
        return self.nextID.createTimeTicket(delimiter: self.delimiter)
    }

    /**
     * `letLastTimeTicket` returns the last time ticket issued in this context.
     */
    var lastTimeTicket: TimeTicket {
        self.nextID.createTimeTicket(delimiter: self.delimiter)
    }

    /**
     * `acc` accumulates the given DataSize to Live size of the root.
     */
    func acc(_ diff: DataSize) {
        self.root.acc(diff)
    }

    /**
     * `accGC` accumulates the given DataSize to gc. See ``CRDTRoot/accGC(_:)``.
     */
    func accGC(_ diff: DataSize) {
        self.root.accGC(diff)
    }

    /**
     * `accMovedElement` books the size a move added to the moved element. See
     * ``CRDTRoot/accMovedElement(_:_:)``.
     */
    func accMovedElement(_ element: CRDTElement, _ diff: DataSize) {
        self.root.accMovedElement(element, diff)
    }
}
