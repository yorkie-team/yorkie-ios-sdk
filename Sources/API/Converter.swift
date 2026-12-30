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
 * `loadZeroPadded` reads the first `MemoryLayout<T>.size` bytes of `data`, in
 * storage order, as a fixed-width integer. The payload comes off the wire, so
 * its length is whatever a peer sent: bytes it does not carry read as zero, as
 * in yorkie-js-sdk, instead of trapping in `load(as:)` and taking the whole
 * snapshot or change decode down with it. Extra bytes are ignored.
 */
func loadZeroPadded<T: FixedWidthInteger>(_ data: Data) -> T {
    var value = T.zero
    withUnsafeMutableBytes(of: &value) { buffer in
        _ = data.prefix(MemoryLayout<T>.size).copyBytes(to: buffer)
    }
    return value
}

enum Converter {

    /**
     * parses the given bytes into value.
     */
    static func valueFrom(_ valueType: PbValueType, data: Data) throws -> PrimitiveValue {
        switch valueType {
        case .null:
            return .null
        case .boolean:
            // Any nonzero byte is true and an empty payload is false, as in
            // yorkie-js-sdk (`bytes[0] ? true : false`); indexing `data[0]`
            // trapped on an empty payload.
            return .boolean((data.first ?? 0) != 0)
        case .integer:
            let result = Int32(littleEndian: loadZeroPadded(data))
            return .integer(result)
        case .double:
            let result = Double(bitPattern: UInt64(littleEndian: loadZeroPadded(data)))
            return .double(result)
        case .string:
            guard let stringValue = String(data: data, encoding: .utf8) else {
                throw YorkieError(code: .errUnimplemented, message: String(describing: valueType))
            }
            return .string(stringValue)
        case .long:
            let result = Int64(littleEndian: loadZeroPadded(data))
            return .long(result)
        case .bytes:
            return .bytes(data)
        case .date:
            let milliseconds = Int64(littleEndian: loadZeroPadded(data))
            return .date(Date(timeIntervalSince1970: TimeInterval(Double(milliseconds) / 1000)))
        default:
            throw YorkieError(code: .errUnimplemented, message: String(describing: valueType))
        }
    }

    static func countValueFrom(_ valueType: PbValueType, data: Data) throws -> any YorkieCountable {
        switch valueType {
        case .integerCnt, .integerDedupCnt:
            return Int32(littleEndian: loadZeroPadded(data))
        case .longCnt:
            return Int64(littleEndian: loadZeroPadded(data))
        default:
            throw YorkieError(code: .errUnimplemented, message: String(describing: valueType))
        }
    }

    /**
     * `toValueType` converts the given model to Protobuf format.
     */
    static func toValueType(_ valueType: PrimitiveValue) -> PbValueType {
        switch valueType {
        case .null:
            return .null
        case .boolean:
            return .boolean
        case .integer:
            return .integer
        case .long:
            return .long
        case .double:
            return .double
        case .string:
            return .string
        case .bytes:
            return .bytes
        case .date:
            return .date
        }
    }
}

// MARK: Presence
extension Converter {
    /**
     * `toPresence` converts the given model to Protobuf format.
     */
    static func toPresence(presence: StringValueTypeDictionary) -> PbPresence {
        var pbPresence = PbPresence()
        
        for (key, value) in presence {
            pbPresence.data[key] = value
        }
        
        return pbPresence
    }

    /**
     * `toPresenceChange` converts the given model to Protobuf format.
     */
    static func toPresenceChange(presenceChange: PresenceChange) -> PbPresenceChange {
      var pbPresenceChange = PbPresenceChange()
        
        switch presenceChange {
        case .put(let presence):
            pbPresenceChange.type = .put
            pbPresenceChange.presence = toPresence(presence: presence)
        case .patch(let presence, _):
            // Only the changed keys go on the wire; the patch's `full` copy is local state for
            // `Change.execute` and the base-unavailable fallback. The server folds the patch into the
            // base it holds before storing it. `removed_keys` is never sent: this SDK cannot remove a
            // presence key.
            pbPresenceChange.type = .patch
            pbPresenceChange.presence = toPresence(presence: presence)
        case .clear:
            pbPresenceChange.type = .clear
        }
        
        return pbPresenceChange
    }

    /**
     * `fromPresence` converts the given Protobuf format to model format.
     */
    static func fromPresence(pbPresence: PbPresence) -> StringValueTypeDictionary {
        var data = StringValueTypeDictionary()

        pbPresence.data.forEach { (key, value) in
            data[key] = value
        }

        return data
    }
    
    /**
     * `fromPresenceChange` converts the given model to Protobuf format.
     */
    static func fromPresenceChange(pbPresenceChange: PbPresenceChange) throws -> PresenceChange {
        switch pbPresenceChange.type {
        case .put:
            return .put(presence: fromPresence(pbPresence: pbPresenceChange.presence))
        case .patch:
            // The server folds a patch into the base it holds before storing one, so a pulled pack
            // does not normally carry a patch. It is decoded anyway -- an echo of a pushed change, or
            // a peer ahead of this SDK, must not fail the whole pack. There is no `full` on the wire:
            // `Change.execute` merges the carried keys onto the presence already held for the actor.
            // A patch can leave `presence` unset, as Go allows (`api/converter/from_pb.go`,
            // `FromPresenceChange`): the generated getter then yields an empty presence, so it
            // decodes as an empty patch.
            return .patch(presence: fromPresence(pbPresence: pbPresenceChange.presence), full: nil)
        case .clear:
            return .clear
        case .unspecified, .delete:
            // NOTE: these two types are defined but no SDK sends them. Go still decodes them,
            // because stored rows go through that path, into a change that stores an empty
            // presence for the actor (`api/converter/from_pb.go`, `FromPresenceChange`). Do the
            // same: throwing here fails the pack, and the same stored change comes back on every
            // pull.
            return .put(presence: [:])
        default:
            throw YorkieError(code: .errInvalidType, message: "unsupported type: \(pbPresenceChange.type)")
        }
    }
    
    /**
     * `fromPresences` converts the given Protobuf format to model format.
     */
    static func fromPresences(_ pbPresences: [String: PbPresence]) -> [ActorID: StringValueTypeDictionary] {
        pbPresences.mapValues { fromPresence(pbPresence: $0) }
    }
}

// MARK: Checkpoint
extension Converter {
    /**
     * `toCheckpoint` converts the given model to Protobuf format.
     */
    static func toCheckpoint(_ checkpoint: Checkpoint) -> PbCheckpoint {
        var pbCheckpoint = PbCheckpoint()
        pbCheckpoint.serverSeq = checkpoint.getServerSeq()
        pbCheckpoint.clientSeq = checkpoint.getClientSeq()
        return pbCheckpoint
    }

    /**
     * `fromCheckpoint` converts the given Protobuf format to model format.
     */
    static func fromCheckpoint(_ pbCheckpoint: PbCheckpoint) -> Checkpoint {
        Checkpoint(serverSeq: pbCheckpoint.serverSeq, clientSeq: pbCheckpoint.clientSeq)
    }
}

// MARK: ChangeID
extension Converter {
    /**
     * `toChangeID` converts the given model to Protobuf format.
     */
    static func toChangeID(_ changeID: ChangeID) -> PbChangeID {
        var pbChangeID = PbChangeID()
        pbChangeID.clientSeq = changeID.getClientSeq()
        pbChangeID.lamport = changeID.getLamport()
        pbChangeID.actorID = changeID.getActorID()?.toData ?? Data()
        pbChangeID.versionVector = toVersionVector(changeID.getVersionVector())
        return pbChangeID
    }

    /**
     * `fromChangeID` converts the given Protobuf format to model format.
     */
    static func fromChangeID(_ pbChangeID: PbChangeID) -> ChangeID {
        ChangeID(clientSeq: pbChangeID.clientSeq,
                 lamport: pbChangeID.lamport,
                 actor: pbChangeID.actorID.toHexString,
                 versionVector: fromVersionVector(pbChangeID.versionVector),
                 serverSeq: pbChangeID.serverSeq)
    }
}

// MARK: TimeTicket
extension Converter {
    /**
     * `toTimeTicket` converts the given model to Protobuf format.
     */
    static func toTimeTicket(_ ticket: TimeTicket) -> PbTimeTicket {
        var pbTimeTicket = PbTimeTicket()
        pbTimeTicket.lamport = ticket.lamport
        pbTimeTicket.delimiter = ticket.delimiter
        pbTimeTicket.actorID = ticket.actorID.toData ?? Data()
        return pbTimeTicket
    }

    /**
     * `fromTimeTicket` converts the given Protobuf format to model format.
     */
    static func fromTimeTicket(_ pbTimeTicket: PbTimeTicket) -> TimeTicket {
        TimeTicket(lamport: pbTimeTicket.lamport,
                   delimiter: pbTimeTicket.delimiter,
                   actorID: pbTimeTicket.actorID.toHexString)
    }
}

// MARK: VersionVector
extension Converter {
    /**
     * `toVersionVector` converts the given model to Protobuf format.
     */
    static func toVersionVector(_ vector: VersionVector) -> PbVersionVector {
        var pbVector = PbVersionVector()
        for (actorID, lamport) in vector {
            pbVector.vector[uint8ArrayToBase64(actorID.toHexData())] = lamport
        }
        
        return pbVector
    }
    
    /**
     * `fromVersionVector` converts the given Protobuf format to model format.
     */
    static func fromVersionVector(_ pbVersionVector: PbVersionVector) -> VersionVector {
        var vector = VersionVector()
        for (actorID, lamport) in pbVersionVector.vector {
            vector.set(actorID: bytesToHex(base64ToByteArray(actorID)), lamport: lamport)
        }
        
        return vector
    }
}

// MARK: CounterType
extension Converter {
    /// Returns the Protobuf value type for a ``CRDTCounter``, preserving
    /// dedup mode as `.integerDedupCnt`.
    static func toCounterTypeForCounter<T: YorkieCountable>(_ counter: CRDTCounter<T>) -> PbValueType {
        if counter.isDedup {
            return .integerDedupCnt
        }
        if counter.value is Int32 {
            return .integerCnt
        }
        return .longCnt
    }
}

// MARK: ElementSimple
extension Converter {
    /**
     * `toElementSimple` converts the given model to Protobuf format.
     */
    static func toElementSimple(_ element: CRDTElement) throws -> PbJSONElementSimple {
        var pbElementSimple = PbJSONElementSimple()

        // An Object or Array travels with its whole content, as in yorkie-js-sdk: a value a reverse
        // operation restores (the undo of a Remove) carries children the wire has no other
        // operation for. `fromElementSimple` already decodes the bytes.
        if let object = element as? CRDTObject {
            pbElementSimple.type = .jsonObject
            pbElementSimple.value = try objectToBytes(obj: object)
        } else if let array = element as? CRDTArray {
            pbElementSimple.type = .jsonArray
            pbElementSimple.value = try arrayToBytes(array: array)
        } else if element is CRDTText {
            pbElementSimple.type = .text
        } else if let element = element as? Primitive {
            let primitive = element.value
            pbElementSimple.type = toValueType(primitive)
            pbElementSimple.value = element.toBytes()
        } else if let counter = element as? CRDTCounter<Int32> {
            pbElementSimple.type = counter.isDedup ? .integerDedupCnt : .integerCnt
            pbElementSimple.value = counter.toBytes()
        } else if let counter = element as? CRDTCounter<Int64> {
            pbElementSimple.type = .longCnt
            pbElementSimple.value = counter.toBytes()
        } else if let tree = element as? CRDTTree {
            pbElementSimple.type = .tree
            pbElementSimple.value = try treeToBytes(tree)
        }

        pbElementSimple.createdAt = toTimeTicket(element.createdAt)

        return pbElementSimple
    }

    /**
     * `fromElementSimple` converts the given Protobuf format to model format.
     */
    static func fromElementSimple(pbElementSimple: PbJSONElementSimple) throws -> CRDTElement {
        switch pbElementSimple.type {
        case .jsonObject:
            if  pbElementSimple.value.isEmpty {
                return CRDTObject(createdAt: fromTimeTicket(pbElementSimple.createdAt))
            } else {
                let object = try Self.fromObject(PbJSONElement.init(serializedBytes: pbElementSimple.value).jsonObject)
                // A Set/Add/ArraySet payload is client-supplied and freshly
                // created, so none of the trees it may carry can legitimately
                // be a split product. Drop the split-sibling links the wire
                // format carries anyway.
                return dropSplitLinksInElement(object)
            }
        case .jsonArray:
            if pbElementSimple.value.isEmpty {
                return CRDTArray(createdAt: fromTimeTicket(pbElementSimple.createdAt))
            } else {
                let array = try Self.fromArray(PbJSONElement.init(serializedBytes: pbElementSimple.value).jsonArray)
                return dropSplitLinksInElement(array)
            }

        case .text:
            return CRDTText(rgaTreeSplit: RGATreeSplit(), createdAt: fromTimeTicket(pbElementSimple.createdAt))
        case .null, .boolean, .integer, .long, .double, .string, .bytes, .date:
            return Primitive(value: try valueFrom(pbElementSimple.type, data: pbElementSimple.value), createdAt: fromTimeTicket(pbElementSimple.createdAt))
        case .integerDedupCnt:
            let counter = CRDTCounter<Int32>(dedupWithCreatedAt: fromTimeTicket(pbElementSimple.createdAt))
            // value bytes encode the last-known cardinality; HLL registers are
            // restored via fromCounter — not available in the simple form.
            return counter
        case .integerCnt:
            guard let value = try countValueFrom(pbElementSimple.type, data: pbElementSimple.value) as? Int32 else {
                throw YorkieError(code: .errInvalidType, message: "unexpected counter value type")
            }

            return CRDTCounter<Int32>(value: value, createdAt: fromTimeTicket(pbElementSimple.createdAt))
        case .longCnt:
            guard let value = try countValueFrom(pbElementSimple.type, data: pbElementSimple.value) as? Int64 else {
                throw YorkieError(code: .errInvalidType, message: "unexpected counter value type")
            }

            return CRDTCounter<Int64>(value: value, createdAt: fromTimeTicket(pbElementSimple.createdAt))
        case .tree:
            return dropSplitLinksInElement(try bytesToTree(bytes: pbElementSimple.value))
        default:
            throw YorkieError(code: .errUnimplemented, message: "unimplemented element: \(pbElementSimple)")
        }
    }

    /**
     * `fromSchemaRules` converts the given Protobuf format to model format.
     */
    typealias PBRule = Yorkie_V1_Rule
    static func fromSchemaRules(_ pbRules: [Yorkie_V1_Rule]) -> [Rule] {
        var result = [Rule]()
        for r in pbRules {
            switch r.type {
            case "string", "boolean", "integer", "double", "long", "date", "bytes", "null":
                result.append(.primitive(.init(path: r.path, type: .primitive(PrimitiveType(rawValue: r.type) ?? .null))))
            case "object":
                result.append(.object(.init(path: r.path, properties: [], optional: [])))
            case "array":
                result.append(.array(.init(path: r.path)))
            case "yorkie.Text", "yorkie.Tree", "yorkie.Counter", "yorkie.Object", "yorkie.Array":
                // Mirror yorkie-js-sdk converter: keep `content` as the raw proto string (even ""),
                // so the content check always runs for proto-sourced rules ("" = no children
                // allowed). `marks`/`group` use truthy checks upstream, so treat "" as absent.
                let treeNodes: [TreeNodeRule]? = r.treeNodes.isEmpty ? nil : r.treeNodes.map {
                    TreeNodeRule(
                        nodeType: $0.nodeType,
                        content: $0.content,
                        marks: $0.marks.isEmpty ? nil : $0.marks,
                        group: $0.group.isEmpty ? nil : $0.group
                    )
                }
                result.append(.yorkie(.init(path: r.path, type: .yorkie(.init(rawValue: r.type) ?? .text), treeNodes: treeNodes)))
            default:
                break
            }
        }
        return result
    }
}
// MARK: TextNodeID
extension Converter {
    /**
     * `toTextNodeID` converts the given model to Protobuf format.
     */
    static func toTextNodeID(id: RGATreeSplitNodeID) -> PbTextNodeID {
        var pbTextNodeID = PbTextNodeID()
        pbTextNodeID.createdAt = toTimeTicket(id.createdAt)
        pbTextNodeID.offset = id.offset
        return pbTextNodeID
    }

    /**
     * `fromTextNodeID` converts the given Protobuf format to model format.
     */
    static func fromTextNodeID(_ pbTextNodeID: PbTextNodeID) -> RGATreeSplitNodeID {
        RGATreeSplitNodeID(Self.fromTimeTicket(pbTextNodeID.createdAt), pbTextNodeID.offset)
    }
}

// MARK: TextNodePos
extension Converter {
    /**
     * `toTextNodePos` converts the given model to Protobuf format.
     */
    static func toTextNodePos(pos: RGATreeSplitPos) -> PbTextNodePos {
        var pbTextNodePos = PbTextNodePos()
        pbTextNodePos.createdAt = toTimeTicket(pos.id.createdAt)
        pbTextNodePos.offset = pos.id.offset
        pbTextNodePos.relativeOffset = pos.relativeOffset
        return pbTextNodePos
    }

    /**
     * `fromTextNodePos` converts the given Protobuf format to model format.
     */
    static func fromTextNodePos(_ pbTextNodePos: PbTextNodePos) -> RGATreeSplitPos {
        RGATreeSplitPos(RGATreeSplitNodeID(Self.fromTimeTicket(pbTextNodePos.createdAt), pbTextNodePos.offset), pbTextNodePos.relativeOffset)
    }

    /**
     * `toRestoreSpan` converts the given model to Protobuf format.
     */
    static func toRestoreSpan(_ span: RestoreSpan<CRDTTextValue>) -> PbRestoreSpan {
        var pbSpan = PbRestoreSpan()
        pbSpan.createdAt = toTimeTicket(span.createdAt)
        pbSpan.start = span.start
        pbSpan.end = span.end
        pbSpan.content = span.value.toString
        for (key, value) in span.value.getAttributes() {
            pbSpan.attributes[key] = value.value
        }
        return pbSpan
    }

    /**
     * `fromRestoreSpan` converts the given Protobuf format to model format.
     *
     * - Parameters:
     *   - pbSpan: The Protobuf span to convert.
     *   - executedAt: Timestamp stamped on the span's attributes; the wire format
     *     carries attribute values only, so the operation's own time is used.
     * - Throws: `errInvalidArgument` when the span has no `createdAt` or its range does not
     *   exactly cover its content.
     */
    static func fromRestoreSpan(_ pbSpan: PbRestoreSpan, _ executedAt: TimeTicket) throws -> RestoreSpan<CRDTTextValue> {
        // A span addresses content by insertion identity, so it is malformed without a
        // `createdAt`, and `RGATreeSplit.restore` slices `content` by `cursor - span.start`, so
        // `[start, end)` has to be an ordered interval exactly covering it. Reject both here, as
        // the server's `fromRestoreSpans` and yorkie-js-sdk do, instead of failing deep in the
        // restore path -- where an overrun NSString range raises an Objective-C exception that
        // Swift cannot catch. The lengths are NSString (UTF-16) lengths, the unit JS counts in.
        // `end - start` cannot overflow once `0 <= start <= end` holds.
        let length = (pbSpan.content as NSString).length
        guard pbSpan.hasCreatedAt,
              pbSpan.start >= 0,
              pbSpan.end >= pbSpan.start,
              Int(pbSpan.end - pbSpan.start) == length
        else {
            throw YorkieError(
                code: .errInvalidArgument,
                message: "malformed restore span: missing timestamp or invalid range"
            )
        }

        let value = CRDTTextValue(pbSpan.content)
        for (key, attr) in pbSpan.attributes {
            value.setAttr(key: key, value: attr, updatedAt: executedAt)
        }

        return RestoreSpan(
            createdAt: Self.fromTimeTicket(pbSpan.createdAt),
            start: pbSpan.start,
            end: pbSpan.end,
            value: value
        )
    }
}

// MARK: Operation
extension Converter {
    /**
     * `toOperation` converts the given model to Protobuf format.
     */
    static func toOperation(_ operation: Operation) throws -> PbOperation {
        var pbOperation = PbOperation()

        if let setOperation = operation as? SetOperation {
            var pbSetOperation = PbOperation.Set()
            pbSetOperation.parentCreatedAt = toTimeTicket(setOperation.parentCreatedAt)
            pbSetOperation.key = setOperation.key
            pbSetOperation.value = try toElementSimple(setOperation.value)
            pbSetOperation.executedAt = toTimeTicket(setOperation.executedAt)
            pbOperation.set = pbSetOperation
        } else if let addOperation = operation as? AddOperation {
            var pbAddOperation = PbOperation.Add()
            pbAddOperation.parentCreatedAt = toTimeTicket(addOperation.parentCreatedAt)
            pbAddOperation.prevCreatedAt = toTimeTicket(addOperation.previousCreatedAt)
            pbAddOperation.value = try toElementSimple(addOperation.value)
            pbAddOperation.executedAt = toTimeTicket(addOperation.executedAt)
            pbOperation.add = pbAddOperation
        } else if let moveOperation = operation as? MoveOperation {
            var pbMoveOperation = PbOperation.Move()
            pbMoveOperation.parentCreatedAt = toTimeTicket(moveOperation.parentCreatedAt)
            pbMoveOperation.prevCreatedAt = toTimeTicket(moveOperation.previousCreatedAt)
            pbMoveOperation.createdAt = toTimeTicket(moveOperation.createdAt)
            pbMoveOperation.executedAt = toTimeTicket(moveOperation.executedAt)
            pbOperation.move = pbMoveOperation
        } else if let removeOperation = operation as? RemoveOperation {
            var pbRemoveOperation = PbOperation.Remove()
            pbRemoveOperation.parentCreatedAt = toTimeTicket(removeOperation.parentCreatedAt)
            pbRemoveOperation.createdAt = toTimeTicket(removeOperation.createdAt)
            pbRemoveOperation.executedAt =  toTimeTicket(removeOperation.executedAt)
            pbOperation.remove = pbRemoveOperation
        } else if let editOperation = operation as? EditOperation {
            var pbEditOperation = PbOperation.Edit()
            pbEditOperation.parentCreatedAt = toTimeTicket(editOperation.parentCreatedAt)
            pbEditOperation.from = toTextNodePos(pos: editOperation.fromPos)
            pbEditOperation.to = toTextNodePos(pos: editOperation.toPos)
            pbEditOperation.content = editOperation.content
            editOperation.attributes?.forEach {
                pbEditOperation.attributes[$0.key] = $0.value
            }
            pbEditOperation.executedAt = toTimeTicket(editOperation.executedAt)

            let restoreSpans = editOperation.restoreSpans ?? []
            let retombstoneSpans = editOperation.retombstoneSpans ?? []
            if !restoreSpans.isEmpty || !retombstoneSpans.isEmpty {
                pbEditOperation.restoreSpans = restoreSpans.map(toRestoreSpan)
                pbEditOperation.retombstoneSpans = retombstoneSpans.map(toRestoreSpan)
                pbEditOperation.restoreMode = editOperation.restoreMode == .retombstone ? .retombstone : .restore
            }

            pbOperation.edit = pbEditOperation
        } else if let styleOperation = operation as? StyleOperation {
            var pbStyleOperation = PbOperation.Style()
            pbStyleOperation.parentCreatedAt = toTimeTicket(styleOperation.parentCreatedAt)
            pbStyleOperation.from = toTextNodePos(pos: styleOperation.fromPos)
            pbStyleOperation.to = toTextNodePos(pos: styleOperation.toPos)
            styleOperation.attributes.forEach {
                pbStyleOperation.attributes[$0.key] = $0.value
            }
            pbStyleOperation.attributesToRemove = styleOperation.attributesToRemove
            pbStyleOperation.executedAt = toTimeTicket(styleOperation.executedAt)
            pbOperation.style = pbStyleOperation
        } else if let increaseOperation = operation as? IncreaseOperation {
            var pbIncreaseOperation = PbOperation.Increase()
            pbIncreaseOperation.parentCreatedAt = toTimeTicket(increaseOperation.parentCreatedAt)
            pbIncreaseOperation.value = try toElementSimple(increaseOperation.value)
            pbIncreaseOperation.executedAt = toTimeTicket(increaseOperation.executedAt)
            pbIncreaseOperation.actor = increaseOperation.actor
            pbOperation.increase = pbIncreaseOperation
        } else if let treeEditOperation = operation as? TreeEditOperation {
            var pbTreeEditOperation = PbOperation.TreeEdit()
            pbTreeEditOperation.parentCreatedAt = toTimeTicket(treeEditOperation.parentCreatedAt)
            pbTreeEditOperation.from = toTreePos(treeEditOperation.fromPos)
            pbTreeEditOperation.to = toTreePos(treeEditOperation.toPos)
            pbTreeEditOperation.contents = toTreeNodesWhenEdit(treeEditOperation.contents)
            pbTreeEditOperation.splitLevel = treeEditOperation.splitLevel
            pbTreeEditOperation.executedAt = toTimeTicket(treeEditOperation.executedAt)
            let treeRestoreSpans = treeEditOperation.restoreSpans
            let treeRetombstoneSpans = treeEditOperation.retombstoneSpans
            if !(treeRestoreSpans?.isEmpty ?? true) || !(treeRetombstoneSpans?.isEmpty ?? true) {
                pbTreeEditOperation.restoreSpans = (treeRestoreSpans ?? []).map { toTreeRestoreSpan($0) }
                pbTreeEditOperation.retombstoneSpans = (treeRetombstoneSpans ?? []).map { toTreeRestoreSpan($0) }
                if case .retombstone = treeEditOperation.restoreMode {
                    pbTreeEditOperation.restoreMode = .retombstone
                } else {
                    pbTreeEditOperation.restoreMode = .restore
                }
            }
            pbTreeEditOperation.splitTickets = treeEditOperation.getSplitTickets().map { toTimeTicket($0) }
            pbOperation.treeEdit = pbTreeEditOperation
        } else if let treeStyleOperation = operation as? TreeStyleOperation {
            var pbTreeStyleOperation = PbOperation.TreeStyle()
            pbTreeStyleOperation.parentCreatedAt = toTimeTicket(treeStyleOperation.parentCreatedAt)
            pbTreeStyleOperation.from = toTreePos(treeStyleOperation.fromPos)
            pbTreeStyleOperation.to = toTreePos(treeStyleOperation.toPos)
            // Encode both fields, as Go's `toTreeStyle` does. The reverse of a style that overwrote
            // some attributes and added others carries both, and dropping either half would let
            // peers apply something other than what the undoing client applied.
            treeStyleOperation.attributes.forEach { key, value in
                pbTreeStyleOperation.attributes[key] = value
            }
            pbTreeStyleOperation.attributesToRemove = treeStyleOperation.attributesToRemove
            pbTreeStyleOperation.executedAt = toTimeTicket(treeStyleOperation.executedAt)
            pbOperation.treeStyle = pbTreeStyleOperation
        } else if let arraySet = operation as? ArraySetOperation {
            var pbArraySetOperation = PbOperation.ArraySet()
            pbArraySetOperation.parentCreatedAt = toTimeTicket(arraySet.parentCreatedAt)
            pbArraySetOperation.createdAt = toTimeTicket(arraySet.createdAt)
            pbArraySetOperation.value = try toElementSimple(arraySet.getValue())
            pbArraySetOperation.executedAt = toTimeTicket(arraySet.executedAt)
            
            pbOperation.body = .arraySet(pbArraySetOperation)
        } else {
            throw YorkieError(code: .errUnimplemented, message: "unimplemented operation \(operation)")
        }

        return pbOperation
    }

    /**
     * `toOperations` converts the given model to Protobuf format.
     */
    ///
    /// An operation that cannot be encoded is left out of the result, so the pushed change is
    /// shorter than the local one. That is a defect the app cannot recover from here, so it is
    /// logged with the operation type and the owning change rather than dropped silently.
    ///
    /// - Parameters:
    ///   - operations: The operations to convert.
    ///   - changeID: The ID of the change the operations belong to, for the log only.
    static func toOperations(_ operations: [Operation], changeID: String = "-") -> [PbOperation] {
        operations.compactMap { operation in
            do {
                return try toOperation(operation)
            } catch {
                Logger.error("[CV] dropped \(type(of: operation)) of change \(changeID): it could not be encoded", error: error)
                return nil
            }
        }
    }

    /**
     * `fromOperations` converts the given Protobuf format to model format.
     */
    static func fromOperations(_ pbOperations: [PbOperation]) throws -> [Operation] {
        try pbOperations.compactMap { pbOperation in
            if case let .set(pbSetOperation) = pbOperation.body {
                return SetOperation(key: pbSetOperation.key,
                                    value: try fromElementSimple(pbElementSimple: pbSetOperation.value),
                                    parentCreatedAt: fromTimeTicket(pbSetOperation.parentCreatedAt),
                                    executedAt: fromTimeTicket(pbSetOperation.executedAt))
            } else if case let .add(pbAddOperation) = pbOperation.body {
                return AddOperation(parentCreatedAt: fromTimeTicket(pbAddOperation.parentCreatedAt),
                                    previousCreatedAt: fromTimeTicket(pbAddOperation.prevCreatedAt),
                                    value: try fromElementSimple(pbElementSimple: pbAddOperation.value),
                                    executedAt: fromTimeTicket(pbAddOperation.executedAt))
            } else if case let .move(pbMoveOperation) = pbOperation.body {
                return MoveOperation(parentCreatedAt: fromTimeTicket(pbMoveOperation.parentCreatedAt),
                                     previousCreatedAt: fromTimeTicket(pbMoveOperation.prevCreatedAt),
                                     createdAt: fromTimeTicket(pbMoveOperation.createdAt),
                                     executedAt: fromTimeTicket(pbMoveOperation.executedAt))
            } else if case let .remove(pbRemoveOperation) = pbOperation.body {
                return RemoveOperation(parentCreatedAt: fromTimeTicket(pbRemoveOperation.parentCreatedAt),
                                       createdAt: fromTimeTicket(pbRemoveOperation.createdAt),
                                       executedAt: fromTimeTicket(pbRemoveOperation.executedAt))
            } else if case let .edit(pbEditOperation) = pbOperation.body {
                let executedAt = fromTimeTicket(pbEditOperation.executedAt)

                var restoreSpans: [RestoreSpan<CRDTTextValue>]?
                var retombstoneSpans: [RestoreSpan<CRDTTextValue>]?
                var restoreMode: RestoreMode?
                if !pbEditOperation.restoreSpans.isEmpty || !pbEditOperation.retombstoneSpans.isEmpty {
                    restoreSpans = try pbEditOperation.restoreSpans.map { try fromRestoreSpan($0, executedAt) }
                    retombstoneSpans = try pbEditOperation.retombstoneSpans.map { try fromRestoreSpan($0, executedAt) }
                    restoreMode = pbEditOperation.restoreMode == .retombstone ? .retombstone : .restore
                }

                return EditOperation(parentCreatedAt: fromTimeTicket(pbEditOperation.parentCreatedAt),
                                     fromPos: fromTextNodePos(pbEditOperation.from),
                                     toPos: fromTextNodePos(pbEditOperation.to),
                                     content: pbEditOperation.content,
                                     attributes: pbEditOperation.attributes,
                                     executedAt: executedAt,
                                     isUndoOp: restoreMode != nil,
                                     restoreSpans: restoreSpans,
                                     restoreMode: restoreMode,
                                     retombstoneSpans: retombstoneSpans)
            } else if case let .style(pbStyleOperation) = pbOperation.body {
                return StyleOperation(parentCreatedAt: fromTimeTicket(pbStyleOperation.parentCreatedAt),
                                      fromPos: fromTextNodePos(pbStyleOperation.from),
                                      toPos: fromTextNodePos(pbStyleOperation.to),
                                      attributes: pbStyleOperation.attributes,
                                      attributesToRemove: pbStyleOperation.attributesToRemove,
                                      executedAt: fromTimeTicket(pbStyleOperation.executedAt))
            } else if case let .increase(pbIncreaseOperation) = pbOperation.body {
                return IncreaseOperation(parentCreatedAt: fromTimeTicket(pbIncreaseOperation.parentCreatedAt),
                                         value: try fromElementSimple(pbElementSimple: pbIncreaseOperation.value),
                                         executedAt: fromTimeTicket(pbIncreaseOperation.executedAt),
                                         actor: pbIncreaseOperation.actor)
            } else if case let .treeEdit(pbTreeEditOperation) = pbOperation.body {
                var treeRestoreSpans: [TreeRestoreSpan]?
                var treeRetombstoneSpans: [TreeRestoreSpan]?
                var treeRestoreMode: RestoreMode?
                if !pbTreeEditOperation.restoreSpans.isEmpty || !pbTreeEditOperation.retombstoneSpans.isEmpty {
                    treeRestoreSpans = try pbTreeEditOperation.restoreSpans.map { try fromTreeRestoreSpan($0) }
                    treeRetombstoneSpans = try pbTreeEditOperation.retombstoneSpans.map { try fromTreeRestoreSpan($0) }
                    treeRestoreMode = pbTreeEditOperation.restoreMode == .retombstone ? .retombstone : .restore
                }
                let treeEdit = TreeEditOperation(parentCreatedAt: fromTimeTicket(pbTreeEditOperation.parentCreatedAt),
                                                 fromPos: fromTreePos(pbTreeEditOperation.from),
                                                 toPos: fromTreePos(pbTreeEditOperation.to),
                                                 contents: try fromTreeNodesWhenEdit(pbTreeEditOperation.contents),
                                                 splitLevel: pbTreeEditOperation.splitLevel,
                                                 executedAt: fromTimeTicket(pbTreeEditOperation.executedAt),
                                                 isUndoOp: treeRestoreMode != nil,
                                                 restoreSpans: treeRestoreSpans,
                                                 restoreMode: treeRestoreMode,
                                                 retombstoneSpans: treeRetombstoneSpans)
                treeEdit.setSplitTickets(pbTreeEditOperation.splitTickets.map { fromTimeTicket($0) })
                return treeEdit
            } else if case let .treeStyle(pbTreeStyleOperation) = pbOperation.body {
                // A sender may set both fields at once -- that is how it encodes the reverse of a
                // style that overwrote some attributes and added others -- so read both rather than
                // letting either one shadow the other, as Go's `fromTreeStyle` does.
                return TreeStyleOperation(parentCreatedAt: fromTimeTicket(pbTreeStyleOperation.parentCreatedAt),
                                          fromPos: fromTreePos(pbTreeStyleOperation.from),
                                          toPos: fromTreePos(pbTreeStyleOperation.to),
                                          attributes: pbTreeStyleOperation.attributes,
                                          attributesToRemove: pbTreeStyleOperation.attributesToRemove,
                                          executedAt: fromTimeTicket(pbTreeStyleOperation.executedAt))
            } else if case let .arraySet(pdArraySetOperation) = pbOperation.body {
                return ArraySetOperation(
                    parentCreatedAt: fromTimeTicket(pdArraySetOperation.parentCreatedAt),
                    createdAt: fromTimeTicket(pdArraySetOperation.createdAt),
                    value: try fromElementSimple(pbElementSimple: pdArraySetOperation.value),
                    executedAt: fromTimeTicket(pdArraySetOperation.executedAt)
                )
            } else {
                throw YorkieError(code: .errUnimplemented, message: "unimplemented operation \(pbOperation)")
            }
        }
    }
}

// MARK: RHTNode
extension Converter {
    /**
     * `toRHTNodes` converts the given model to Protobuf format.
     */
    static func toRHTNodes(rht: ElementRHT) -> [PbRHTNode] {
        rht.compactMap {
            guard let element = try? toElement($0.value) else {
                return nil
            }

            var pbRHTNode = PbRHTNode()
            pbRHTNode.key = $0.key
            pbRHTNode.element = element

            return pbRHTNode
        }
    }
}

// MARK: RGNNodes
extension Converter {
    /**
     * `toRGANodes` converts the given ``CRDTArray`` to an array of Protobuf RGA nodes.
     *
     * Serialises all nodes in linked-list order, including dead position nodes, so
     * that the snapshot can be fully restored on the receiving side.
     *
     * Three node shapes are produced (matching the JS wire format exactly):
     * - **Normal**: `element` only (no position fields).
     * - **Moved**: `element` + `positionCreatedAt` + `positionMovedAt`.
     * - **Dead**: `positionCreatedAt` + `positionRemovedAt` only — NO element field.
     *   The JS/Go decoders detect dead nodes via `!hasElement`.
     */
    static func toRGANodes(_ arr: CRDTArray) -> [PbRGANode] {
        arr.getAllRGANodes().compactMap { node in
            var pbRGANode = PbRGANode()

            if let entry = node.getElementEntry() {
                // Live or moved node — always encode the element.
                guard let pbElement = try? toElement(entry.element) else { return nil }
                pbRGANode.element = pbElement

                if let posMovedAt = entry.posMovedAt {
                    // Moved node — encode the position id and the actual move
                    // ticket (mirrors JS toRGANodes, which branches on
                    // getPositionMovedAt() and emits it verbatim).
                    pbRGANode.positionMovedAt = toTimeTicket(posMovedAt)
                    pbRGANode.positionCreatedAt = toTimeTicket(node.getPositionCreatedAt())
                }
                // Otherwise it is a normal node — no position fields needed.
            } else {
                // Dead position node — encode positionCreatedAt + positionRemovedAt only.
                // Do NOT set element: JS/Go decoders branch on `!hasElement` to detect dead nodes.
                guard let removedAt = node.getPositionRemovedAt() else { return nil }
                pbRGANode.positionCreatedAt = toTimeTicket(node.getPositionCreatedAt())
                pbRGANode.positionRemovedAt = toTimeTicket(removedAt)
            }

            return pbRGANode
        }
    }
}

// MARK: JSONElement
extension Converter {
    /**
     * `toObject` converts the given model to Protobuf format.
     */
    static func toObject(_ obj: CRDTObject) -> PbJSONElement {
        var pbObject = PbJSONElement.JSONObject()
        pbObject.nodes = toRHTNodes(rht: obj.rht)
        pbObject.createdAt = toTimeTicket(obj.createdAt)
        if let ticket = obj.movedAt {
            pbObject.movedAt = toTimeTicket(ticket)
        } else {
            pbObject.clearMovedAt()
        }
        if let ticket = obj.removedAt {
            pbObject.removedAt = toTimeTicket(ticket)
        } else {
            pbObject.clearRemovedAt()
        }

        var pbElement = PbJSONElement()
        pbElement.jsonObject = pbObject
        return pbElement
    }

    /**
     * `fromObject` converts the given Protobuf format to model format.
     */
    static func fromObject(_ pbObject: PbJSONElement.JSONObject) throws -> CRDTObject {
        let rht = ElementRHT()
        try pbObject.nodes.forEach { pbRHTNode in
            // Anchor on the member's own `positionedAt`, not on a shared clock:
            // that is what makes rebuilding an object from a snapshot
            // independent of the order its members happen to arrive in
            // (yorkie-js-sdk#1343).
            //
            // `set`'s losing branch is gated on the incoming value not already being removed,
            // so a decoded tombstone that loses here keeps its own `removedAt` rather than
            // being bumped to the occupant's `positionedAt` (yorkie-js-sdk#1377). Matches
            // `converter.ts`.
            let value = try fromElement(pbElement: pbRHTNode.element)
            rht.set(key: pbRHTNode.key, value: value, executedAt: value.getPositionedAt())
        }

        let obj = CRDTObject(createdAt: fromTimeTicket(pbObject.createdAt), memberNodes: rht)
        obj.movedAt = pbObject.hasMovedAt ? fromTimeTicket(pbObject.movedAt) : nil
        obj.removedAt = pbObject.hasRemovedAt ? fromTimeTicket(pbObject.removedAt) : nil
        return obj
    }

    /**
     * `toArray` converts the given model to Protobuf format.
     */
    static func toArray(_ arr: CRDTArray) -> PbJSONElement {
        var pbArray = PbJSONElement.JSONArray()
        pbArray.nodes = toRGANodes(arr)
        pbArray.createdAt = toTimeTicket(arr.createdAt)
        if let ticket = arr.movedAt {
            pbArray.movedAt = toTimeTicket(ticket)
        } else {
            pbArray.clearMovedAt()
        }
        if let ticket = arr.removedAt {
            pbArray.removedAt = toTimeTicket(ticket)
        } else {
            pbArray.clearRemovedAt()
        }

        var pbElement = PbJSONElement()
        pbElement.jsonArray = pbArray
        return pbElement
    }

    /**
     * `fromArray` converts the given Protobuf format to model format.
     *
     * Handles three node shapes produced by ``toRGANodes(_:)``:
     * - **Dead**: no `element` field — `positionCreatedAt` + `positionRemovedAt` only.
     *   Detected by `!hasElement`, matching the JS/Go decoder convention.
     * - **Moved**: `element` + `positionCreatedAt` + `positionMovedAt`.
     * - **Normal**: `element` only (no position fields).
     */
    static func fromArray(_ pbArray: PbJSONElement.JSONArray) throws -> CRDTArray {
        let rgaTreeList = RGATreeList()
        try pbArray.nodes.forEach { pbRGANode in
            if !pbRGANode.hasElement {
                // Dead position node — no element in the wire format (JS convention).
                let posCreatedAt = fromTimeTicket(pbRGANode.positionCreatedAt)
                let posRemovedAt = fromTimeTicket(pbRGANode.positionRemovedAt)
                try rgaTreeList.addDeadPosition(
                    positionCreatedAt: posCreatedAt,
                    positionRemovedAt: posRemovedAt
                )
                return
            }

            let element = try fromElement(pbElement: pbRGANode.element)

            if pbRGANode.hasPositionCreatedAt && pbRGANode.hasPositionMovedAt {
                // Moved node.
                let posCreatedAt = fromTimeTicket(pbRGANode.positionCreatedAt)
                let posMovedAt = fromTimeTicket(pbRGANode.positionMovedAt)
                try rgaTreeList.addMovedElement(
                    value: element,
                    positionCreatedAt: posCreatedAt,
                    positionMovedAt: posMovedAt
                )
            } else {
                // Normal node.
                try rgaTreeList.insert(element)
            }
        }

        let arr = CRDTArray(createdAt: fromTimeTicket(pbArray.createdAt), elements: rgaTreeList)
        arr.movedAt = pbArray.hasMovedAt ? fromTimeTicket(pbArray.movedAt) : nil
        arr.removedAt = pbArray.hasRemovedAt ? fromTimeTicket(pbArray.removedAt) : nil
        return arr
    }

    /**
     * `toPrimitive` converts the given model to Protobuf format.
     */
    static func toPrimitive(_ primitive: Primitive) -> PbJSONElement {
        var pbPrimitive = PbJSONElement.Primitive()
        pbPrimitive.type = toValueType(primitive.value)
        pbPrimitive.value = primitive.toBytes()
        pbPrimitive.createdAt = toTimeTicket(primitive.createdAt)
        if let ticket = primitive.movedAt {
            pbPrimitive.movedAt = toTimeTicket(ticket)
        } else {
            pbPrimitive.clearMovedAt()
        }
        if let ticket = primitive.removedAt {
            pbPrimitive.removedAt = toTimeTicket(ticket)
        } else {
            pbPrimitive.clearRemovedAt()
        }

        var pbElement = PbJSONElement()
        pbElement.primitive = pbPrimitive
        return pbElement
    }

    /**
     * `fromPrimitive` converts the given Protobuf format to model format.
     */
    static func fromPrimitive(_ pbPrimitive: PbJSONElement.Primitive) throws -> Primitive {
        let primitive = Primitive(value: try valueFrom(pbPrimitive.type, data: pbPrimitive.value), createdAt: fromTimeTicket(pbPrimitive.createdAt))
        primitive.movedAt = pbPrimitive.hasMovedAt ? fromTimeTicket(pbPrimitive.movedAt) : nil
        primitive.removedAt = pbPrimitive.hasRemovedAt ? fromTimeTicket(pbPrimitive.removedAt) : nil
        return primitive
    }

    /**
     * `toText` converts the given model to Protobuf format.
     */
    static func toText(_ text: CRDTText) -> PbJSONElement {
        var pbText = PbJSONElement.Text()
        pbText.nodes = toTextNodes(text.rgaTreeSplit)
        pbText.createdAt = toTimeTicket(text.createdAt)
        if let ticket = text.movedAt {
            pbText.movedAt = toTimeTicket(ticket)
        }
        if let ticket = text.removedAt {
            pbText.removedAt = toTimeTicket(ticket)
        }

        var pbElement = PbJSONElement()
        pbElement.text = pbText
        return pbElement;
    }

    /**
     * `fromText` converts the given Protobuf format to model format.
     */
    static func fromText(_ pbText: PbJSONElement.Text) -> CRDTText {
        let rgaTreeSplit = RGATreeSplit<CRDTTextValue>()

        // A Text can arrive inside a client-supplied Set/Add/ArraySet payload, where its split
        // links are as untrusted as the tree links `dropSplitLinksInElement` strips. They are kept
        // rather than dropped -- such a payload can be a copy of real document state, the Text a
        // reverse of Remove restores, whose nodes a later Edit still targets -- so each link is
        // resolved by EXACT id against the nodes already decoded. `findNode` is a floor lookup: a
        // dangling or forward link would silently become a link to the wrong node.
        //
        // Being decoded earlier is not enough. Every producer of a link points it at an earlier
        // piece of the SAME insertion, so a link naming another insertion, or an offset at or above
        // this node's own, is one no local edit could have made. It is dropped, which is what a
        // Text with no links at all already looks like.
        var decoded = [String: RGATreeSplitNode<CRDTTextValue>]()
        var prev = rgaTreeSplit.head
        pbText.nodes.forEach { pbNode in
            // A snapshot iOS wrote before 0.7.23 carries the head sentinel (and,
            // after a few round trips, copies of it). The head already exists, so
            // inserting it again adds an empty node that charges docSize.live and
            // takes over the head's entry in the ID map. The server never sends one.
            guard fromTextNodeID(pbNode.id) != RGATreeSplitNodeID.initial else {
                return
            }
            let current = rgaTreeSplit.insertAfter(prev, fromTextNode(pbNode))
            if pbNode.hasInsPrevID {
                let insPrevID = fromTextNodeID(pbNode.insPrevID)
                if insPrevID.hasSameCreatedAt(current.id),
                   insPrevID.offset < current.id.offset,
                   let insPrev = decoded[insPrevID.toIDString]
                {
                    current.setInsPrev(insPrev)
                }
            }
            decoded[current.id.toIDString] = current
            prev = current
        }

        let text = CRDTText(rgaTreeSplit: rgaTreeSplit, createdAt: fromTimeTicket(pbText.createdAt))
        text.movedAt = fromTimeTicket(pbText.movedAt)
        text.removedAt = pbText.hasRemovedAt ? fromTimeTicket(pbText.removedAt) : nil
        return text
    }

    /**
     * `toCounter` converts the given model to Protobuf format.
     */
    static func toCounter<T: YorkieCountable>(_ counter: CRDTCounter<T>) -> PbJSONElement {
        var pbCounter = PbJSONElement.Counter()
        pbCounter.type = toCounterTypeForCounter(counter)
        pbCounter.value = counter.toBytes()
        if let hllData = counter.hllBytes() {
            pbCounter.hllRegisters = hllData
        }
        pbCounter.createdAt = toTimeTicket(counter.createdAt)
        if let ticket = counter.movedAt {
            pbCounter.movedAt = toTimeTicket(ticket)
        } else {
            pbCounter.clearMovedAt()
        }
        if let ticket = counter.removedAt {
            pbCounter.removedAt = toTimeTicket(ticket)
        } else {
            pbCounter.clearRemovedAt()
        }

        var pbElement = PbJSONElement()
        pbElement.counter = pbCounter
        return pbElement
    }

    /**
     * `fromCounter` converts the given Protobuf format to model format.
     */
    static func fromCounter(_ pbCounter: PbJSONElement.Counter) throws -> CRDTElement {
        switch pbCounter.type {
        case .integerDedupCnt:
            // Start from the value on the wire, as yorkie-js-sdk does, so a
            // rejected HLL payload below leaves the counter at what the peer sent
            // rather than at zero.
            let counter = CRDTCounter<Int32>(dedupWithCreatedAt: fromTimeTicket(pbCounter.createdAt),
                                             value: Int32(littleEndian: loadZeroPadded(pbCounter.value)))
            counter.movedAt = pbCounter.hasMovedAt ? fromTimeTicket(pbCounter.movedAt) : nil
            counter.removedAt = pbCounter.hasRemovedAt ? fromTimeTicket(pbCounter.removedAt) : nil
            // A rejected payload is logged and dropped rather than thrown on:
            // snapshot decode has no handler, so throwing would stop this client
            // from opening the document over one peer's malformed counter.
            if !pbCounter.hllRegisters.isEmpty, try !counter.restoreHLL(pbCounter.hllRegisters) {
                Logger.warning("discarding malformed HLL registers for counter \(counter.createdAt.toTestString): \(pbCounter.hllRegisters.count) bytes")
            }
            return counter
        case .integerCnt:
            let value = try countValueFrom(pbCounter.type, data: pbCounter.value)
            guard let value = value as? Int32 else {
                throw YorkieError(code: .errInvalidType, message: "[\(pbCounter.type)] value is not Int32.")
            }
            let counter = CRDTCounter<Int32>(value: value, createdAt: fromTimeTicket(pbCounter.createdAt))
            counter.movedAt = pbCounter.hasMovedAt ? fromTimeTicket(pbCounter.movedAt) : nil
            counter.removedAt = pbCounter.hasRemovedAt ? fromTimeTicket(pbCounter.removedAt) : nil
            return counter
        case .longCnt:
            let value = try countValueFrom(pbCounter.type, data: pbCounter.value)
            guard let value = value as? Int64 else {
                throw YorkieError(code: .errInvalidType, message: "[\(pbCounter.type)] value is not Int64.")
            }
            let counter = CRDTCounter<Int64>(value: value, createdAt: fromTimeTicket(pbCounter.createdAt))
            counter.movedAt = pbCounter.hasMovedAt ? fromTimeTicket(pbCounter.movedAt) : nil
            counter.removedAt = pbCounter.hasRemovedAt ? fromTimeTicket(pbCounter.removedAt) : nil
            return counter
        default:
            throw YorkieError(code: .errUnimplemented, message: "\(pbCounter.type) is not implemented.")
        }
    }

    /**
     * `fromTree` converts the given Protobuf format to model format.
     */
    static func fromTree(_ pbTree: PbJSONElement.Tree) throws -> CRDTTree {
        guard let tree = try fromTreeNodes(pbTree.nodes, fromTimeTicket(pbTree.createdAt)) else {
            throw YorkieError(code: .errUnexpected, message: "Can't get root from PbJSONElement.Tree")
        }
        // `toTree` writes both tickets and `CRDTElement.getMetaUsage` charges both,
        // so dropping them here makes a tree restored from a snapshot smaller than
        // the same tree before the restore -- one ticket per stamp. Every other
        // `from*` restores them; this one did not.
        tree.movedAt = pbTree.hasMovedAt ? fromTimeTicket(pbTree.movedAt) : nil
        tree.removedAt = pbTree.hasRemovedAt ? fromTimeTicket(pbTree.removedAt) : nil
        return tree
    }

    /**
     * `toTree` converts the given model to Protobuf format.
     */
    static func toTree(_ tree: CRDTTree) -> PbJSONElement {
        var pbTree = PbJSONElement.Tree()
        pbTree.nodes = toTreeNodes(tree.root)
        pbTree.createdAt = toTimeTicket(tree.createdAt)
        if let ticket = tree.movedAt {
            pbTree.movedAt = toTimeTicket(ticket)
        } else {
            pbTree.clearMovedAt()
        }
        if let ticket = tree.removedAt {
            pbTree.removedAt = toTimeTicket(ticket)
        } else {
            pbTree.clearRemovedAt()
        }

        var pbElement = PbJSONElement()
        pbElement.tree = pbTree
        return pbElement
    }

    /**
     * `toElement` converts the given model to Protobuf format.
     */
    static func toElement(_ element: CRDTElement) throws -> PbJSONElement {
        if let element = element as? CRDTObject {
            return toObject(element)
        } else if let element = element as? CRDTArray {
            return toArray(element)
        } else if let element = element as? Primitive {
            return toPrimitive(element)
        } else if let element = element as? CRDTText {
            return toText(element);
        } else if let element = element as? CRDTCounter<Int32> {
            return toCounter(element)
        } else if let element = element as? CRDTCounter<Int64> {
            return toCounter(element)
        } else if let element = element as? CRDTTree {
            return toTree(element)
        } else {
            throw YorkieError(code: .errUnimplemented, message: "unimplemented element: \(element)")
        }
    }

    /**
     * `fromElement` converts the given Protobuf format to model format.
     */
    static func fromElement(pbElement: PbJSONElement) throws -> CRDTElement {
        if case let .jsonObject(element) = pbElement.body {
            return try fromObject(element)
        } else if case let .jsonArray(element) = pbElement.body {
            return try fromArray(element)
        } else if case let .primitive(element) = pbElement.body {
            return try fromPrimitive(element)
        } else if case let .text(element) = pbElement.body {
            return fromText(element)
        } else if case let .counter(element) = pbElement.body {
            return try fromCounter(element)
        } else if case let .tree(element) = pbElement.body {
            return try fromTree(element)
        } else {
            throw YorkieError(code: .errUnimplemented, message: "unimplemented element: \(pbElement)")
        }
    }
}

// MARK: Tree
extension Converter {
    /**
     * `toTreePos` converts the given model to Protobuf format.
     */
    static func toTreePos(_ pos: CRDTTreePos) -> PbTreePos {
        var pbTreePos = PbTreePos()
        pbTreePos.parentID = toTreeNodeID(pos.parentID)
        pbTreePos.leftSiblingID = toTreeNodeID(pos.leftSiblingID)
        
        return pbTreePos
    }

    /**
     * `toTreeNodeID` converts the given model to Protobuf format.
     */
    static func toTreeNodeID(_ treeNodeID: CRDTTreeNodeID) -> PbTreeNodeID {
        var pbTreeNodeID = PbTreeNodeID()
        pbTreeNodeID.createdAt = toTimeTicket(treeNodeID.createdAt)
        pbTreeNodeID.offset = treeNodeID.offset
        return pbTreeNodeID
    }
    
    /**
     * `toTreeNodesWhenEdit` converts the given model to Protobuf format.
     */
    static func toTreeNodesWhenEdit(_ nodes: [CRDTTreeNode]?) -> [PbTreeNodes] {
        guard let nodes else {
            return []
        }
        
        return nodes.compactMap {
            var pbTreeNodes = PbTreeNodes()
            pbTreeNodes.content = toTreeNodes($0)
            
            return pbTreeNodes
        }
    }
    
    /**
     * `toTreeNodes` converts the given model to Protobuf format.
     */
    static func toTreeNodes(_ node: CRDTTreeNode?) -> [PbTreeNode] {
        var pbTreeNodes = [PbTreeNode]()
        
        guard let node else {
            return pbTreeNodes
        }
        
        traverseAll(node: node) { node, depth in
            var pbTreeNode = PbTreeNode()
            pbTreeNode.id = toTreeNodeID(node.id)
            pbTreeNode.type = node.type
            if node.isText {
                pbTreeNode.value = node.value as String
            }
            if let id = node.insPrevID {
                pbTreeNode.insPrevID = toTreeNodeID(id)
            }
            if let id = node.insNextID {
                pbTreeNode.insNextID = toTreeNodeID(id)
            }
            if let mergedFrom = node.mergedFrom {
                pbTreeNode.mergedFrom = toTreeNodeID(mergedFrom)
            }
            if let mergedAt = node.mergedAt {
                pbTreeNode.mergedAt = toTimeTicket(mergedAt)
            }
            if let ticket = node.removedAt {
                pbTreeNode.removedAt = toTimeTicket(ticket)
            } else {
                pbTreeNode.clearRemovedAt()
            }
            pbTreeNode.depth = depth
            
            node.attrs?.forEach { rhtNode in
                var pbNodeAttr = PbNodeAttr()
                pbNodeAttr.value = rhtNode.value
                pbNodeAttr.updatedAt = toTimeTicket(rhtNode.updatedAt)
                pbNodeAttr.isRemoved = rhtNode.isRemoved
                pbTreeNode.attributes[rhtNode.key] = pbNodeAttr
            }

            pbTreeNodes.append(pbTreeNode)
        }

        return pbTreeNodes
    }

    /**
     * `fromTreePos` converts the given Protobuf format to model format.
     */
    static func fromTreePos(_ pbTreePos: PbTreePos) -> CRDTTreePos {
        CRDTTreePos(parentID: fromTreeNodeID(pbTreePos.parentID), leftSiblingID: fromTreeNodeID(pbTreePos.leftSiblingID))
    }

    /**
     * `fromTreeNodeID` converts the given Protobuf format to model format.
     */
    static func fromTreeNodeID(_ pbTreeNodeID: PbTreeNodeID) -> CRDTTreeNodeID {
        CRDTTreeNodeID(createdAt: fromTimeTicket(pbTreeNodeID.createdAt), offset: pbTreeNodeID.offset)
    }

    /**
     * `toTreeRestoreSpan` converts a ``TreeRestoreSpan`` to Protobuf format.
     */
    static func toTreeRestoreSpan(_ span: TreeRestoreSpan) -> PbTreeRestoreSpan {
        var pbSpan = PbTreeRestoreSpan()
        pbSpan.id = toTreeNodeID(span.id)
        pbSpan.nodeType = span.nodeType
        pbSpan.isText = span.isText
        pbSpan.length = span.length
        if let value = span.value {
            pbSpan.value = value as String
        }
        span.attrs?.forEach { rhtNode in
            var attr = PbNodeAttr()
            attr.value = rhtNode.value
            attr.updatedAt = toTimeTicket(rhtNode.updatedAt)
            attr.isRemoved = rhtNode.isRemoved
            pbSpan.attributes[rhtNode.key] = attr
        }
        if let parentID = span.parentID {
            pbSpan.parentID = toTreeNodeID(parentID)
        }
        if let leftSiblingID = span.leftSiblingID {
            pbSpan.leftSiblingID = toTreeNodeID(leftSiblingID)
        }
        if let rightSiblingID = span.rightSiblingID {
            pbSpan.rightSiblingID = toTreeNodeID(rightSiblingID)
        }
        return pbSpan
    }

    /**
     * `fromTreeRestoreSpan` converts the given Protobuf format to model format.
     *
     * A span addresses content by insertion identity, so every node ID it carries
     * is malformed without a `createdAt`, and the attribute snapshot is malformed
     * without an `updatedAt`. Both are rejected here because the decoders below
     * would otherwise yield a `CRDTTreeNodeID` with a default `createdAt` and an
     * RHT node with a default `updatedAt` — neither failing until deep inside the
     * restore path. Mirrors the server's `fromTreeRestoreSpans`.
     */
    static func fromTreeRestoreSpan(_ pbSpan: PbTreeRestoreSpan) throws -> TreeRestoreSpan {
        let anchorsValid = (!pbSpan.hasParentID || pbSpan.parentID.hasCreatedAt)
            && (!pbSpan.hasLeftSiblingID || pbSpan.leftSiblingID.hasCreatedAt)
            && (!pbSpan.hasRightSiblingID || pbSpan.rightSiblingID.hasCreatedAt)
        guard pbSpan.hasID, pbSpan.id.hasCreatedAt, anchorsValid,
              pbSpan.attributes.values.allSatisfy({ $0.hasUpdatedAt })
        else {
            throw YorkieError(code: .errInvalidArgument, message: "malformed tree restore span: missing timestamp")
        }

        var attrs: RHT?
        if !pbSpan.attributes.isEmpty {
            let rht = RHT()
            pbSpan.attributes.forEach { key, value in
                rht.setInternal(key: key, value: value.value, executedAt: fromTimeTicket(value.updatedAt), removed: value.isRemoved)
            }
            attrs = rht
        }

        return TreeRestoreSpan(id: fromTreeNodeID(pbSpan.id),
                               nodeType: pbSpan.nodeType,
                               isText: pbSpan.isText,
                               length: pbSpan.length,
                               value: pbSpan.isText ? pbSpan.value as NSString : nil,
                               attrs: attrs,
                               parentID: pbSpan.hasParentID ? fromTreeNodeID(pbSpan.parentID) : nil,
                               leftSiblingID: pbSpan.hasLeftSiblingID ? fromTreeNodeID(pbSpan.leftSiblingID) : nil,
                               rightSiblingID: pbSpan.hasRightSiblingID ? fromTreeNodeID(pbSpan.rightSiblingID) : nil)
    }
    
    /**
     * `fromTreeNodesWhenEdit` converts the given Protobuf format to model format.
     */
    static func fromTreeNodesWhenEdit(_ pbTreeNodes: [PbTreeNodes]) throws -> [CRDTTreeNode]? {
        guard pbTreeNodes.isEmpty == false else {
            return nil
        }

        var treeNodes: [CRDTTreeNode] = []
        for pbTreeNode in pbTreeNodes {
            let root = try fromTreeNodes(pbTreeNode.content)?.root
            // An entry whose content is empty decodes to no node at all, and
            // neither keeping nor dropping it is safe. Keeping it puts a hole in
            // the contents array that every later reader dereferences; dropping
            // it changes what the operation means, since `CRDTTree.edit` reads
            // an absent content list as "delete the range". Reject the pack at
            // the boundary instead, the way every other malformed field in this
            // decoder does.
            guard let root else {
                throw YorkieError(code: .errInvalidArgument, message: "tree edit content has an entry with no node")
            }
            // Operation content is fully client-controlled and is always
            // freshly created by the editing client, so it can never be a split
            // product, carry a merge lineage, or arrive already tombstoned --
            // `edit` stamps the lineage on the content it inserts from the
            // merge parent it resolves locally, and tombstones it itself when
            // the parent it lands in is removed. Drop the engine-only links
            // and the tombstones the wire format carries anyway: the tree
            // follows the links as trusted structural pointers once `edit`
            // registers these nodes in `nodeMapByID`, and a node born
            // tombstoned under a live parent is counted as live content that
            // no GC pair will ever collect. The ATTRIBUTE tombstones the RHT
            // decoder keeps verbatim are left alone -- the undo copy-reinsert
            // path produces genuine ones, and stripping them here would
            // diverge from every other producer and decoder of the same
            // bytes. `CRDTTree.edit` books them into gc instead, so a crafted
            // one is counted and collectable; see `clearTombstones`.
            root.dropEngineOnlyLinks()
            root.clearTombstones()
            treeNodes.append(root)
        }

        return treeNodes
    }

    /**
     * `fromTreeNodes` converts the given Protobuf format to model format.
     */
    static func fromTreeNodes(_ pbTreeNodes: [PbTreeNode], _ createdAt: TimeTicket = .initial) throws -> CRDTTree? {
        guard pbTreeNodes.isEmpty == false else {
            return nil
        }
        
        let nodes = pbTreeNodes.compactMap { fromTreeNode($0) }
        
        let rootIndex = nodes.count - 1
        let root = nodes[rootIndex]

        var depthTable: [Int32: CRDTTreeNode] = [
            pbTreeNodes[rootIndex].depth: root
        ]
        
        for index in stride(from: rootIndex - 1, to: -1, by: -1) {
            let node = nodes[index]
            // The depths come off the wire. A peer can send a node whose parent
            // depth was never written, or name a text node as a parent; looking
            // that miss up used to silently drop the node instead of raising.
            // Reject the payload at the boundary instead, with the error every
            // other malformed field here raises, so the caller sees a decode
            // failure rather than a tree silently missing content.
            guard let parent = depthTable[pbTreeNodes[index].depth - 1], parent.isText == false else {
                throw YorkieError(code: .errInvalidArgument, message: "invalid tree node depth: \(pbTreeNodes[index].depth)")
            }
            try parent.prepend(contentsOf: [node])
            depthTable[pbTreeNodes[index].depth] = node
        }
        
        root.updateDescendantsSize()
        
        // build CRDTTree from the root to construct the links between nodes.
        return CRDTTree(root: root, createdAt: createdAt)
    }

    /**
     * `fromTreeNode` converts the given Protobuf format to model format.
     */
    static func fromTreeNode(_ pbTreeNode: PbTreeNode) -> CRDTTreeNode {
        let id = fromTreeNodeID(pbTreeNode.id)
        let node = CRDTTreeNode(id: id, type: pbTreeNode.type)
        
        if node.isText {
            node.value = pbTreeNode.value as NSString
        } else if !pbTreeNode.attributes.isEmpty {
            node.attrs = RHT()
            
            pbTreeNode.attributes.forEach { key, value in
                node.attrs?.setInternal(key: key, value: value.value, executedAt: fromTimeTicket(value.updatedAt), removed: value.isRemoved)
            }
        }
        
        node.insPrevID = pbTreeNode.hasInsPrevID ? fromTreeNodeID(pbTreeNode.insPrevID) : nil
        node.insNextID = pbTreeNode.hasInsNextID ? fromTreeNodeID(pbTreeNode.insNextID) : nil
        node.mergedFrom = pbTreeNode.hasMergedFrom ? fromTreeNodeID(pbTreeNode.mergedFrom) : nil
        node.mergedAt = pbTreeNode.hasMergedAt ? fromTimeTicket(pbTreeNode.mergedAt) : nil
        node.removedAt = pbTreeNode.hasRemovedAt ? fromTimeTicket(pbTreeNode.removedAt) : nil
        
        return node
    }
}

// MARK: TextNode
extension Converter {
    /**
     * `toTextNodes` converts the given model to Protobuf format.
     */
    static func toTextNodes(_ rgaTreeSplit: RGATreeSplit<CRDTTextValue>) -> [PbTextNode] {
        var pbTextNodes = [PbTextNode]()
        // iOS's iterator yields the head sentinel, which JS's skips. Encoding it
        // made every decode insert an extra empty node after the real head.
        //
        // The decoders resolve `insPrevID` against the nodes they have already decoded (the Go one
        // rejects a link it cannot find), so a link is written only when its target was already
        // emitted in this very iteration. A split product's `insPrev` always precedes it here, so
        // this drops nothing a snapshot or a re-issue needs; what it drops is a dangling link into
        // a node no longer in this split (a purged tombstone), which no decoder could resolve.
        var emitted = Set<String>()
        for textNode in rgaTreeSplit where textNode !== rgaTreeSplit.head {
            var pbTextNode = PbTextNode()
            pbTextNode.id = toTextNodeID(id: textNode.id)
            pbTextNode.value = String(describing: textNode.value.content)
            if let insPrevID = textNode.insPrevID, emitted.contains(insPrevID.toIDString) {
                pbTextNode.insPrevID = toTextNodeID(id: insPrevID)
            }
            emitted.insert(textNode.id.toIDString)
            // Every attribute, tombstones included, with its removal flag: the
            // tree path in this file has always done both. Dropping a tombstone
            // lets an older concurrent write win on a replica hydrated from the
            // snapshot, which a replica replaying the changes rejects.
            textNode.value.getAttrs().forEach { rhtNode in
                var attr = PbNodeAttr()
                attr.value = rhtNode.value
                attr.updatedAt = toTimeTicket(rhtNode.updatedAt)
                attr.isRemoved = rhtNode.isRemoved
                pbTextNode.attributes[rhtNode.key] = attr
            }
            if let removedAt = textNode.removedAt {
                pbTextNode.removedAt = toTimeTicket(removedAt)
            }
            // The removal ledger beyond removed_at. A node whose removed_at says it all writes
            // nothing, so a character removed by one deletion and never restored encodes to the
            // same bytes as before.
            pbTextNode.removalEvents = textNode.getRemovalEvents().map { toTimeTicket($0) }
            pbTextNodes.append(pbTextNode)
        }

        return pbTextNodes
    }

    /**
     * `fromTextNode` converts the given Protobuf format to model format.
     */
    static func fromTextNode(_ pbTextNode: PbTextNode) -> RGATreeSplitNode<CRDTTextValue> {
        let textValue = CRDTTextValue(pbTextNode.value)
        pbTextNode.attributes.forEach {
            textValue.getAttrs().setInternal(key: $0.key,
                                             value: $0.value.value,
                                             executedAt: fromTimeTicket($0.value.updatedAt),
                                             removed: $0.value.isRemoved)
        }
        let textNode = RGATreeSplitNode(fromTextNodeID(pbTextNode.id), textValue)
        if pbTextNode.hasRemovedAt {
            textNode.setRemoveAt(fromTimeTicket(pbTextNode.removedAt))
        }
        if !pbTextNode.removalEvents.isEmpty {
            // A rejected ledger is logged and dropped rather than thrown on: `fromTextNode` is
            // reached from snapshot decoding and from element payloads inside remote operations, and
            // throwing would stop this client from attaching, restoring from local bytes, or ever
            // draining the pull that carries one peer's bad node -- a document wedged for good
            // rather than one node decoded coarsely.
            //
            // The cost is a node left with `removed_at` alone, which answers `isRemovedInView` and
            // `uncancelledRemovalBy` differently from a replica holding the full ledger. That is a
            // divergence of one node against a payload no honest peer emits; a wedged document is
            // worse. No count bound: a snapshot carries the ledgers its writer's rules grew.
            let events = pbTextNode.removalEvents.map { fromTimeTicket($0) }
            do {
                // `setRemovalEvents` leaves the node as it was when it refuses, so the node here
                // still carries `removed_at` alone.
                try textNode.setRemovalEvents(events)
            } catch {
                Logger.warning("discarding malformed removal ledger for text node \(textNode.id.toTestString): \(error)")
            }
        }
        return textNode
    }
}

// MARK: ChangePack
extension Converter {
    /**
     * `toChangePack` converts the given model to Protobuf format.
     */
    static func toChangePack(pack: ChangePack) -> PbChangePack {
        var pbChangePack = PbChangePack()
        pbChangePack.documentKey = pack.getDocumentKey()
        pbChangePack.checkpoint = toCheckpoint(pack.getCheckpoint())
        pbChangePack.changes = toChanges(pack.getChanges())
        pbChangePack.snapshot = pack.getSnapshot() ?? Data()
        if let versionVector = pack.getVersionVector() {
            pbChangePack.versionVector = toVersionVector(versionVector)
        }
        pbChangePack.isRemoved = pack.isRemoved
        pbChangePack.epoch = pack.getEpoch()
        return pbChangePack
    }

    /**
     * `fromChangePack` converts the given Protobuf format to model format.
     */
    static func fromChangePack(_ pbPack: PbChangePack) throws -> ChangePack {
        ChangePack(key: pbPack.documentKey,
                   checkpoint: fromCheckpoint(pbPack.checkpoint),
                   isRemoved: pbPack.isRemoved,
                   changes: try fromChanges(pbPack.changes),
                   snapshot: pbPack.snapshot.isEmpty ? nil : pbPack.snapshot,
                   versionVector: fromVersionVector(pbPack.versionVector),
                   epoch: pbPack.epoch,
                   capabilities: pbPack.capabilities
        )
    }

}

// MARK: Change
extension Converter {
    /**
     * `toChange` converts the given model to Protobuf format.
     */
    static func toChange(_ change: Change) -> PbChange {
        var pbChange = PbChange()
        pbChange.id = toChangeID(change.id)
        pbChange.message = change.message ?? ""
        if change.hasOperations {
            pbChange.operations = toOperations(change.operations, changeID: change.id.toTestString)
        }
        if let presenceChange = change.presenceChange {
            pbChange.presenceChange = toPresenceChange(presenceChange: presenceChange)
        }
        
        pbChange.events = change.events.map { event in
            PbChangeEvent.with {
                $0.type = event.type
                $0.payload = event.payload
            }
        }
        return pbChange
    }

    /**
     * `toChanges` converts the given model to Protobuf format.
     */
    static func toChanges(_ changes: [Change]) -> [PbChange] {
        changes.map {
            toChange($0)
        }
    }

    /**
     * `fromChanges` converts the given Protobuf format to model format.
     *
     * `events` are left out on purpose: they belong to the actor that pushed them, and a server never
     * returns them. ``fromPersistedChanges(_:)`` restores the ones this client still has to push.
     */
    static func fromChanges(_ pbChanges: [PbChange]) throws -> [Change] {
        try pbChanges.compactMap {
            Change(id: fromChangeID($0.id),
                   operations: try fromOperations($0.operations),
                   presenceChange: $0.hasPresenceChange ? try fromPresenceChange(pbPresenceChange: $0.presenceChange) : nil,
                   message: $0.message.isEmpty ? nil : $0.message)
        }
    }
}

// MARK: Persisted change
extension Converter {
    /// The protobuf field number under which a *persisted* ``PbChange`` records ``Change/isUndoRedo``.
    ///
    /// `Change.isUndoRedo` is local-only state: the wire protocol has no field for it and a pushed
    /// pack must never carry it (``toChangePack(pack:)`` goes through ``toChange(_:)``, which does not
    /// write it). Offline persistence has to keep it, though, because a queued change outlives the
    /// process and its replay (`Document.restoreAppendedChanges`) must run under the source the change
    /// originally ran with. It is stored as a swift-protobuf *unknown field* on the persisted bytes
    /// rather than as a schema change, so the generated protobuf types stay in sync with the server's
    /// and a third-party ``DocStore`` -- which only ever sees opaque bytes -- keeps working unchanged.
    ///
    /// The number is deliberately far above any field the Yorkie `Change` message uses or is likely to
    /// grow (it uses single digits) and outside protobuf's reserved 19000...19999 range, so a future
    /// server-side field cannot collide with it. A reader that does not know the field (an older SDK
    /// reading a newer SDK's store) skips it as an unknown field and replays the change as `.local`,
    /// which is the behavior before the mark existed.
    static let persistedUndoRedoFieldNumber = 536_000_001

    /// The protobuf field number under which a *persisted* ``PbChange`` records
    /// ``Change/wasMintedAsPresencePatch``.
    ///
    /// Stored exactly like ``persistedUndoRedoFieldNumber``: a local-only unknown field, never part of
    /// a pushed pack, skipped by a reader that does not know it. That reader restores the change as a
    /// plain put and owes no heal, which is the behavior before the mark existed. It takes the next
    /// number in the same block so the two never collide.
    static let persistedPresencePatchFieldNumber = 536_000_002

    /**
     * `toPersistedChange` converts the given model to Protobuf format for local persistence. Unlike
     * ``toChange(_:)`` it records ``Change/isUndoRedo`` and ``Change/wasMintedAsPresencePatch``, so it
     * must never feed a change pack.
     *
     * - Throws: ``YorkieError`` when a local-only mark cannot be stored on the change.
     */
    static func toPersistedChange(_ change: Change) throws -> PbChange {
        var pbChange = toChange(persistable(change))
        var marker = Data()
        var mintedAsPatch = change.wasMintedAsPresencePatch
        if case .patch(_, .some) = change.presenceChange {
            mintedAsPatch = true
        }
        if change.isUndoRedo {
            appendMark(persistedUndoRedoFieldNumber, to: &marker)
        }
        if mintedAsPatch {
            appendMark(persistedPresencePatchFieldNumber, to: &marker)
        }
        guard !marker.isEmpty else {
            return pbChange
        }
        // NOTE: `UnknownStorage.append` is package-private to swift-protobuf, but merging the
        // raw bytes of an unrecognised field is the supported way an unknown field lands in
        // storage, and it is what a decode of these bytes does.
        do {
            try pbChange.merge(serializedBytes: marker)
        } catch {
            throw YorkieError(code: .errUnexpected, message: "could not record the local marks of a persisted change: \(error)")
        }
        return pbChange
    }

    /**
     * `persistable` returns the change as it is written to local persistence: a presence patch
     * becomes the put of the `full` presence it stands for.
     *
     * NOTE: a deliberate divergence from yorkie-js-sdk#1477, whose JSON `ChangeStruct` carries a
     * patch's local-only `full` copy through persistence. A protobuf `PresenceChange` has no field
     * for it, and a bare patch cannot be rewritten into the put the server asks for when it has no
     * base. Persisting the put keeps a restored queue self-sufficient, at the cost of one full
     * presence upload instead of a patch after a restart. The change also persists the mark that it
     * was minted as a patch (``persistedPresencePatchFieldNumber``), which is what lets a restored
     * document heal a patch an old server stored as empty, as upstream's does. A patch without
     * `full` (never minted locally) is written as is.
     */
    private static func persistable(_ change: Change) -> Change {
        guard case .patch(_, let full?) = change.presenceChange else {
            return change
        }
        var persisted = change
        persisted.setPresenceChange(.put(presence: full))
        return persisted
    }

    /**
     * `toPersistedChanges` converts the given models to Protobuf format for local persistence.
     *
     * - Throws: See ``toPersistedChange(_:)``.
     */
    static func toPersistedChanges(_ changes: [Change]) throws -> [PbChange] {
        try changes.map { try toPersistedChange($0) }
    }

    /**
     * `fromPersistedChanges` converts changes written by ``toPersistedChange(_:)`` back to model
     * format, restoring ``Change/isUndoRedo``, ``Change/wasMintedAsPresencePatch`` and
     * ``Change/events``. A change written without them decodes exactly as ``fromChanges(_:)`` decodes it.
     */
    static func fromPersistedChanges(_ pbChanges: [PbChange]) throws -> [Change] {
        let changes = try fromChanges(pbChanges)
        return zip(changes, pbChanges).map { change, pbChange in
            let marks = persistedMarks(pbChange.unknownFields.data)
            var marked = change
            marked.setEvents(pbChange.events.map { AttachedChangeEvent(type: $0.type, payload: $0.payload) })
            if marks.contains(UInt64(persistedUndoRedoFieldNumber)) {
                marked.markAsUndoRedo()
            }
            if marks.contains(UInt64(persistedPresencePatchFieldNumber)) {
                marked.markAsMintedAsPresencePatch()
            }
            return marked
        }
    }

    private static func appendMark(_ fieldNumber: Int, to data: inout Data) {
        appendVarint(UInt64(fieldNumber) << 3, to: &data)
        appendVarint(1, to: &data)
    }

    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var value = value
        while value >= 0x80 {
            data.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        data.append(UInt8(value))
    }

    private static func readVarint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 {
                return result
            }
            shift += 7
        }
        return nil
    }

    /// Scans the raw unknown-field bytes of a persisted change for the local-only marks, skipping
    /// every other field. Malformed bytes read as "no marks" from the point they stop making sense.
    ///
    /// - Returns: The field numbers of the varint fields set to a non-zero value.
    private static func persistedMarks(_ data: Data) -> Set<UInt64> {
        let bytes = [UInt8](data)
        var index = 0
        var marks = Set<UInt64>()
        while index < bytes.count {
            guard let tag = readVarint(bytes, &index) else { return marks }
            let number = tag >> 3
            switch tag & 0x7 {
            case 0:
                guard let value = readVarint(bytes, &index) else { return marks }
                if value != 0 {
                    marks.insert(number)
                }
            case 1:
                index += 8
            case 2:
                guard let length = readVarint(bytes, &index), length <= UInt64(bytes.count - index) else { return marks }
                index += Int(length)
            case 5:
                index += 4
            default:
                return marks
            }
        }
        return marks
    }
}

// MARK: Bytes.
extension Converter {
    /**
     * `bytesToTree` creates an CRDTTree from the given bytes.
     */
    static func bytesToTree(bytes: Data) throws -> CRDTTree {
        guard bytes.isEmpty == false else {
            throw YorkieError(code: .errInvalidArgument, message: "bytes is empty")
        }
        
        let pbElement = try PbJSONElement(serializedBytes: bytes)
        return try fromTree(pbElement.tree)
    }

    /**
     * `treeToBytes` converts the given tree to bytes.
     */
    static func treeToBytes(_ tree: CRDTTree) throws -> Data {
        try toTree(tree).serializedData()
    }

    /**
     * `bytesToSnapshot` creates a Snapshot from the given byte array.
     */
    static func bytesToSnapshot(bytes: Data) throws -> (root: CRDTObject, presences: [ActorID: StringValueTypeDictionary]) {
        if bytes.isEmpty {
            return (CRDTObject(createdAt: TimeTicket.initial), [:])
        }
        
        let snapshot = try PbSnapshot(serializedBytes: bytes)
        return (try fromObject(snapshot.root.jsonObject), fromPresences(snapshot.presences))
    }

    /**
     * `snapshotToBytes` converts the given root and presences into a byte array. It is
     * the reverse of `bytesToSnapshot`: the produced bytes decode back into the same
     * `(root, presences)` pair via the shared `Snapshot` message.
     */
    static func snapshotToBytes(root: CRDTObject, presences: [ActorID: StringValueTypeDictionary]) throws -> Data {
        var pbPresences = [String: PbPresence]()
        for (actorID, presence) in presences {
            pbPresences[actorID] = toPresence(presence: presence)
        }

        var snapshot = PbSnapshot()
        snapshot.root = try toElement(root)
        snapshot.presences = pbPresences

        return try snapshot.serializedData()
    }

    /**
     * `versionVectorToHex` converts the given VersionVector to bytes.
     */
    static func versionVectorToHex(vector: VersionVector) throws -> String {
        let pbVersionVector = toVersionVector(vector)
        
        let serializedBytes: Data = try pbVersionVector.serializedBytes()
        
        return serializedBytes.toHexString
    }
    
    
    /**
     * `hexToVersionVector` creates a VersionVector from the given bytes.
     */
    static func hexToVersionVector(hex: String) throws -> VersionVector {
        guard let serializedBytes = hex.toData else {
            throw YorkieError(code: .errInvalidArgument, message: "hex is invalid")
        }
        let pbVersionVector = try PbVersionVector(serializedBytes: serializedBytes)
        
        return fromVersionVector(pbVersionVector)
    }
    
    /**
     * `bytesToObject` creates an JSONObject from the given byte array.
     */
    static func bytesToObject(bytes: Data) throws -> CRDTObject {
        guard bytes.isEmpty == false else {
            throw YorkieError(code: .errInvalidArgument, message: "bytes is empty")
        }

        let pbElement = try PbJSONElement(serializedBytes: bytes)
        return try fromObject(pbElement.jsonObject)
    }

    /**
     * `objectToBytes` converts the given JSONObject to byte array.
     */
    static func objectToBytes(obj: CRDTObject) throws -> Data {
        try toElement(obj).serializedData()
    }

    /**
     * `arrayToBytes` converts the given CRDTArray to byte array.
     */
    static func arrayToBytes(array: CRDTArray) throws -> Data {
        try toElement(array).serializedData()
    }
}

// MARK: Hex
extension Data {
    var toHexString: String {
        self.map { String(format: "%02x", $0) }.joined()
    }
}

extension String {
    // Same as toUint8Array in JS
    var toData: Data? {
        guard self.count % 2 == 0 else {
            return nil
        }

        var data = Data()
        for index in stride(from: 0, to: self.count, by: 2) {
            let pair = self.substring(from: index, to: index + 1)

            guard let value = UInt8(pair, radix: 16) else {
                return nil
            }

            data.append(value)
        }

        return data
    }
}

//// Extension for ActorID to convert to Data
extension ActorID {
    func toHexData() -> Data {
        return hexToBytes(self.lowercased())
    }
}

/**
 * Converts a Base64 string to Data.
 */
func base64ToByteArray(_ base64: String) -> Data? {
    return Data(base64Encoded: base64)
}

/**
 * Converts a hex string to Data.
 */
func hexToBytes(_ hex: String) -> Data {
    precondition(hex.count % 2 == 0, "Hex string must have an even length")
    
    var data = Data(capacity: hex.count / 2)
    var index = hex.startIndex
    
    while index < hex.endIndex {
        let nextIndex = hex.index(index, offsetBy: 2)
        let hexByte = String(hex[index..<nextIndex])
        
        if let byte = UInt8(hexByte, radix: 16) {
            data.append(byte)
        } else {
            fatalError("Invalid hex character in string: \(hexByte)")
        }
        
        index = nextIndex
    }
    
    return data
}

/**
 * Converts the given Data to base64 string.
 */
func uint8ArrayToBase64(_ byteArray: Data) -> String {
    return byteArray.base64EncodedString()
}

/**
 * Converts a Data to hex string.
 */
func bytesToHex(_ bytes: Data?) -> String {
    guard let bytes = bytes else { return "" }
    return bytes.map { String(format: "%02x", $0) }.joined()
}

extension Converter {
    /**
     * `fromRevisionSummary` converts a Protobuf `RevisionSummary` to a `RevisionSummary`.
     */
    static func fromRevisionSummary(_ pbRevision: PbRevisionSummary) -> RevisionSummary {
        let createdAt = pbRevision.hasCreatedAt
            ? Date(timeIntervalSince1970: TimeInterval(pbRevision.createdAt.seconds) + TimeInterval(pbRevision.createdAt.nanos) / 1_000_000_000)
            : Date()

        return RevisionSummary(id: pbRevision.id,
                               label: pbRevision.label,
                               description: pbRevision.description_p,
                               snapshot: pbRevision.snapshot,
                               createdAt: createdAt,
                               serverSeq: pbRevision.serverSeq,
                               epoch: pbRevision.epoch)
    }
}
