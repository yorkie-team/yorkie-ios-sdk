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

import Connect
import Foundation

/// Marks what `authTokenInjector` threw, as the client recorded it where it awaits the injector.
///
/// The type or code of such an error says nothing about the SDK: an injector may throw a
/// `ConnectError` of its own token client, whose code would otherwise read as a server refusal. The
/// mark is attached to the instance that was thrown, so it lives as long as the error does and leaves
/// the error itself unchanged for the app.
enum InjectorError {
    private nonisolated(unsafe) static var markKey: UInt8 = 0

    /// Records `error` as a rejection of `authTokenInjector` and returns it, for the client to rethrow.
    @discardableResult
    static func mark(_ error: Error) -> Error {
        // Bridging returns the box the error travels in, so the mark is found again on the error the app
        // catches.
        objc_setAssociatedObject(error as NSError, &self.markKey, true, .OBJC_ASSOCIATION_RETAIN)
        return error
    }

    /// Reports whether `error` was recorded by ``mark(_:)``.
    static func isMarked(_ error: Error) -> Bool {
        objc_getAssociatedObject(error as NSError, &self.markKey) != nil
    }
}

/// The server codes for a request refused on its content or on a project limit: the same request is
/// refused again. They are checked before the transport code, because the server sends some of them as
/// `resourceExhausted`.
private let unretryableCodes: [YorkieError.Code] = [
    .errDocumentSizeExceedsLimit,
    .errChangeTooLarge,
    .errTooManyAttachments
]

/// Tells whether a failed one-shot call, such as ``Client/activate()`` or
/// ``Client/attach(_:_:_:)``, may succeed if the app calls it again later without changing anything.
///
/// It has no side effects: it neither refreshes the auth token nor deactivates the client, so an app
/// can use it to decide whether to schedule a retry.
///
/// - An error `authTokenInjector` threw (a token endpoint returning 5xx or 429, a network blip, a
///   device that just woke up) is retryable whatever its type. An app whose injector can fail for good,
///   such as for a signed-out user, should check for that error of its own first.
/// - A `ConnectError` is retryable when it is a transport failure (`canceled`, `unknown`,
///   `resourceExhausted`, `unavailable`, or `deadlineExceeded` for a request that timed out, which JS
///   does not list), when the token was refused (it is refreshed on the next call), or when the document
///   has too many subscribers. A request refused on its content or on a project limit, and every other
///   server error, is not.
/// - An error the SDK itself raises on a misuse or an invalid state is not retryable.
/// - Any other error comes from outside the SDK and is retryable.
///
/// Pass the error as it was caught (`catch { isRetryableError(error) }`). One cast to its concrete
/// type first is a copy, which no longer tells that the injector threw it.
///
/// - Parameter error: The error the call threw.
/// - Returns: Whether calling again later may succeed.
public func isRetryableError(_ error: Error) -> Bool {
    if let yorkieError = error as? YorkieError {
        return yorkieError.code == .errUnauthenticated
    }

    if InjectorError.isMarked(error) {
        return true
    }

    guard let connectError = error as? ConnectError else {
        return true
    }

    let code = YorkieError.Code(rawValue: errorCodeOf(error: connectError))
    if let code, unretryableCodes.contains(code) {
        return false
    }

    switch connectError.code {
    case .canceled, .unknown, .resourceExhausted, .unavailable, .deadlineExceeded:
        return true
    default:
        return code == .errUnauthenticated || code == .errTooManySubscribers
    }
}
