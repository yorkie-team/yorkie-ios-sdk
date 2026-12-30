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

/// Attaching app-defined events to a change. Kept in its own file, apart from the `Document` class
/// body, to stay within this project's `type_body_length` budget.
public extension Document {
    /**
     * `update` executes the given updater to update this document.
     */
    func update(
        _ updater: (_ root: JSONObject, _ presence: inout Presence) throws -> Void,
        _ message: String? = nil
    ) throws {
        try self.update(updater, UpdateOptions(message: message))
    }

    /// Whether `update` can attach events to a change: the document is
    /// attached, and the server it is attached to advertises the `change-events` capability.
    ///
    /// It describes the last pack the server returned, so it does not promise delivery: events queued
    /// before the server loses the capability are dropped silently when they are pushed.
    var supportsChangeEvents: Bool {
        self.status == .attached && self.changeEventsSupported
    }
}

extension Document {
    /// Checks the events of an update before anything is applied: their limits, and that the server
    /// this document is attached to delivers them.
    ///
    /// - Parameter inputs: The events the app passed.
    /// - Returns: The events with their payloads serialized.
    /// - Throws: ``YorkieError`` with `errInvalidArgument` when an event breaks a limit,
    ///   `errNotAttached` when the document is not attached, or `errUnimplemented` when the server does
    ///   not advertise the capability.
    func prepareChangeEvents(_ inputs: [ChangeEventInput]) throws -> [AttachedChangeEvent] {
        let events = try AttachedChangeEvent.attached(from: inputs)
        guard !events.isEmpty else {
            return []
        }

        guard self.status == .attached else {
            throw YorkieError(code: .errNotAttached,
                              message: "\(self.getKey()) is not attached: change events need a server that advertises the \"\(changeEventsCapability)\" capability")
        }
        guard self.changeEventsSupported else {
            throw YorkieError(code: .errUnimplemented,
                              message: "the server does not advertise the \"\(changeEventsCapability)\" capability, so it would drop change events")
        }
        return events
    }

    /// Takes the `change-events` capability from a pack the server returned. Absence means
    /// unsupported, so a reply from an older server during a rolling upgrade turns it off.
    ///
    /// - Returns: The previous answer, to put back if the pack fails to apply.
    @discardableResult
    func learnChangeEventsCapability(_ pack: ChangePack) -> Bool {
        defer { self.changeEventsSupported = pack.hasCapability(changeEventsCapability) }
        return self.changeEventsSupported
    }
}
