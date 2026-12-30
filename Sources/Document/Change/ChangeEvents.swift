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

/// The name the server advertises in `ChangePack.capabilities` when it delivers a change's events
/// through the project's `DocumentChangeEvent` event webhook. Absence means a pushed event is
/// silently dropped, so events are not sent without it.
let changeEventsCapability = "change-events"

/// The most events one change may carry.
let maxChangeEvents = 10

/// The longest an event type may be.
let maxChangeEventTypeLength = 64

/// The largest an event payload may be, as UTF-8 JSON text.
let maxChangeEventPayloadBytes = 4096

/// An app-defined notice passed to `Document.update`.
public struct ChangeEventInput {
    /// The kind of the event, such as `comment.mention`: 1 to 64 characters of `a-z`, `0-9`, `.`,
    /// `_` and `-`, starting with a letter or a digit.
    public let type: String

    /// The content of the event: any value `JSONSerialization` accepts, a single string, number,
    /// boolean or `NSNull` included. It may take up to 4096 bytes as UTF-8 JSON text.
    public let payload: Any

    public init(type: String, payload: Any) {
        self.type = type
        self.payload = payload
    }
}

/// The options of `Document.update`.
public struct UpdateOptions {
    /// A description of the change.
    public var message: String?

    /// App-defined notices attached to the change, at most 10. They need a server that advertises the
    /// `change-events` capability; check ``Document/supportsChangeEvents`` first.
    public var events: [ChangeEventInput]

    public init(message: String? = nil, events: [ChangeEventInput] = []) {
        self.message = message
        self.events = events
    }
}

/// An app-defined notice attached to a ``Change``, in the form it travels in: the payload is already
/// JSON text. A server with the `change-events` capability delivers it through the event webhook
/// after the change is stored, and never stores or returns it.
///
/// yorkie-js-sdk calls it `ChangeEvent`, a name this SDK already gives to a ``DocEvent``.
struct AttachedChangeEvent: Equatable {
    let type: String
    let payload: String

    init(type: String, payload: String) {
        self.type = type
        self.payload = payload
    }

    /// Validates `input` against the limits the server enforces and serializes its payload.
    ///
    /// - Parameters:
    ///   - input: The event the app passed.
    ///   - index: The position of the event, named in the error.
    /// - Throws: ``YorkieError`` with `errInvalidArgument` when the event breaks a limit.
    init(_ input: ChangeEventInput, at index: Int) throws {
        guard Self.isValidType(input.type) else {
            throw YorkieError(code: .errInvalidArgument,
                              message: "change event \(index) has an invalid type: it must be 1-\(maxChangeEventTypeLength) characters of ^[a-z0-9][a-z0-9._-]*$")
        }

        // `data(withJSONObject:)` raises an Objective-C exception, which Swift cannot catch, for a
        // value that is not JSON. The check takes only an array or a dictionary at the top level.
        guard JSONSerialization.isValidJSONObject([input.payload]),
              let data = try? JSONSerialization.data(withJSONObject: input.payload,
                                                     options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else {
            throw YorkieError(code: .errInvalidArgument, message: "change event \(index) needs a JSON payload")
        }

        guard data.count <= maxChangeEventPayloadBytes else {
            throw YorkieError(code: .errInvalidArgument,
                              message: "change event \(index) payload is too large: \(data.count) > \(maxChangeEventPayloadBytes) bytes")
        }

        self.init(type: input.type, payload: text)
    }

    /// Refuses the events of an update whose updater recorded nothing. Events ride on the change that
    /// carries them, so they would have none to go out on, and dropping them silently would let the app
    /// believe they were sent.
    static var noChangeError: YorkieError {
        YorkieError(code: .errInvalidArgument, message: "change events need a change: the updater recorded nothing")
    }

    /// Validates and serializes the given events, stopping at the first violation.
    static func attached(from inputs: [ChangeEventInput]) throws -> [AttachedChangeEvent] {
        guard inputs.count <= maxChangeEvents else {
            throw YorkieError(code: .errInvalidArgument, message: "too many change events: \(inputs.count) > \(maxChangeEvents)")
        }
        return try inputs.enumerated().map { try AttachedChangeEvent($1, at: $0) }
    }

    /// Matches `^[a-z0-9][a-z0-9._-]*$` over at most ``maxChangeEventTypeLength`` characters.
    private static func isValidType(_ type: String) -> Bool {
        let isAlphanumeric = { (byte: UInt8) in
            (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte)
        }
        guard let first = type.utf8.first, isAlphanumeric(first), type.utf8.count <= maxChangeEventTypeLength else {
            return false
        }
        return type.utf8.allSatisfy { isAlphanumeric($0) || "._-".utf8.contains($0) }
    }
}
