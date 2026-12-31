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
 * `ChangeExecutionResult` is the result of executing a ``Change``.
 */
struct ChangeExecutionResult {
    /// The operations that were actually executed (skipped operations are excluded).
    let operations: [Operation]
    /// The operation infos describing what was executed.
    let opInfos: [any OperationInfo]
    /// The reverse operations to push onto the undo/redo stack.
    let reverseOps: [HistoryOperation]
}

/**
 * `Change` represents a unit of modification in the document.
 */
public struct Change {
    /// The ID of this change.
    private(set) var id: ChangeID

    // `operations` represent a series of user edits.
    private(set) var operations: [Operation]

    // `presenceChange` represents the presenceChange of the user who made the change.
    private(set) var presenceChange: PresenceChange?

    // `message` is used to save a description of the change.
    let message: String?

    /// Whether an undo or a redo produced this change, which is to say whether a replay of it has to
    /// run under ``OpSource/undoRedo``.
    ///
    /// ``SetOperation`` and ``RemoveOperation`` consult that source to skip an operation whose target
    /// now sits under a removed parent. Replaying such a change as `.local` runs an operation that
    /// never ran, so the rebuilt root differs from the one the user sees. Anything that replays a
    /// queued change -- ``Document/applySnapshot(_:_:_:_:)``, the pre-attach re-issue, the persisted
    /// log -- executes it under the source it originally ran with. The mark is local-only: it is never
    /// part of a pushed pack (see `Converter.toChangePack`).
    private(set) var isUndoRedo: Bool

    /// Whether this change was minted as a presence patch, whatever it is now.
    ///
    /// Offline persistence writes a patch as the put of its `full` presence, which leaves the
    /// restored change a put. A patch may already have been pushed before the restart, and a server
    /// without the `presence-patch` capability stores that as an unspecified change; the retry of the
    /// restored put is deduplicated by `clientSeq`, so further patches would land on a base that
    /// server never held unless the client heals it. This mark is what tells it a heal may be owed. Local-only, like ``isUndoRedo``: it
    /// is never part of a pushed pack.
    private(set) var wasMintedAsPresencePatch: Bool

    /// The app-defined events attached to this change, which the server delivers through the event
    /// webhook and never returns. A change pulled from the server, and one an undo or a redo produced,
    /// carries none.
    private(set) var events: [AttachedChangeEvent]

    init(
        id: ChangeID,
        operations: [Operation],
        presenceChange: PresenceChange? = nil,
        message: String? = nil,
        isUndoRedo: Bool = false,
        wasMintedAsPresencePatch: Bool = false,
        events: [AttachedChangeEvent] = []
    ) {
        self.id = id
        self.operations = operations
        self.presenceChange = presenceChange
        self.message = message
        self.isUndoRedo = isUndoRedo
        self.wasMintedAsPresencePatch = wasMintedAsPresencePatch
        self.events = events
    }

    /**
     * `setPresenceChange` replaces the presence change of this change. It is how a pending patch is
     * rewritten into the full put the server asks for when it has no base to fold the patch into.
     * The presence it resolves to is the same either way, so the change this document already
     * applied locally stands.
     */
    mutating func setPresenceChange(_ presenceChange: PresenceChange?) {
        self.presenceChange = presenceChange
    }

    /**
     * `markAsUndoRedo` records that an undo or a redo produced this change.
     */
    mutating func markAsUndoRedo() {
        self.isUndoRedo = true
    }

    /**
     * `markAsMintedAsPresencePatch` records that this change was minted as a presence patch.
     */
    mutating func markAsMintedAsPresencePatch() {
        self.wasMintedAsPresencePatch = true
    }

    /**
     * `setEvents` replaces the events attached to this change. It is how a change read back from
     * offline persistence regains the events it still has to push.
     */
    mutating func setEvents(_ events: [AttachedChangeEvent]) {
        self.events = events
    }

    /**
     * `setActor` sets the given actor.
     */
    mutating func setActor(_ actorID: ActorID) {
        let operations = self.operations.map {
            var new = $0
            new.setActor(actorID)
            return new
        }

        self.operations = operations
        self.id = self.id.setActor(actorID)
    }

    /**
     * `execute` executes the operations of this change to the given root.
     */
    @discardableResult
    func execute(
        root: CRDTRoot,
        presences: inout [ActorID: StringValueTypeDictionary],
        source: OpSource = .local
    ) throws -> ChangeExecutionResult {
        let versionVector = self.id.getVersionVector()
        var changeOpInfos: [any OperationInfo] = []
        var executedOperations: [Operation] = []
        var reverseOps: [HistoryOperation] = []

        for (opIndex, operation) in self.operations.enumerated() {
            let result: ExecutionResult?
            do {
                // NOTE: a nil result means the operation did not run: it was skipped during
                // undo/redo (e.g. the target element was already removed), a remote Increase that
                // cannot apply was skipped with a warning, or a non-finite Double delta was a no-op.
                result = try operation.execute(root: root, versionVector: versionVector, source: source)
            } catch {
                // NOTE(yorkie-js-sdk#1403): only a remote change is named. The checkpoint
                // does not advance past a change that throws, so the server redelivers it
                // forever while `Document.update` and undo/redo report a failing operation
                // straight to the caller that asked for it -- wrapping those would replace
                // the code an operation deliberately threw (`errInvalidArgument`,
                // `errInvalidType`, ...) with `errChangeApplyFailed` for every consumer.
                guard source == .remote else {
                    throw error
                }

                // NOTE: the failing operation is only identifiable here. Name it now so the
                // document can report which operation of which change is stuck; the document
                // key is added as the error passes through `Document.applyChange`. The name
                // is the operation's type and target ticket, never `toTestString`: that
                // embeds the operation's payload -- plaintext document content -- and this
                // message reaches application logs on every redelivery.
                let operationName = "\(type(of: operation)) on \(operation.parentCreatedAt.toTestString)"
                throw YorkieError(
                    code: .errChangeApplyFailed,
                    message: "failed to apply change \(self.id.toTestString) at operation \(opIndex) (\(operationName)): \(error)"
                )
            }

            guard let result else {
                continue
            }
            changeOpInfos.append(contentsOf: result.opInfos)
            executedOperations.append(operation)
            if let reverseOp = result.reverseOp {
                reverseOps.insert(.operation(reverseOp), at: 0)
            }
        }

        if let presenceChange = self.presenceChange, let actorID = self.id.getActorID() {
            switch presenceChange {
            case .put(let presence):
                presences[actorID] = presence
            case .patch(let presence, let full):
                // A patch is an upload-side encoding: only the changed keys go on the wire. A locally
                // minted one carries the whole presence as of that change in `full`, so there is
                // nothing to fold -- apply that. One decoded off the wire has no `full` (it never goes
                // on the wire), so fold its keys onto the presence already held for that actor, which
                // is what the server would have done before storing it.
                if let full {
                    presences[actorID] = full
                } else {
                    presences[actorID, default: [:]].merge(presence) { _, new in new }
                }
            case .clear:
                presences.removeValue(forKey: actorID)
            }
        }

        return ChangeExecutionResult(operations: executedOperations, opInfos: changeOpInfos, reverseOps: reverseOps)
    }

    /**
     * `toTestString` returns a String containing the meta data of this change.
     */
    var toTestString: String {
        return self.operations
            .map { $0.toTestString }
            .joined(separator: ",")
    }

    var hasOperations: Bool {
        self.operations.isEmpty == false
    }
}
