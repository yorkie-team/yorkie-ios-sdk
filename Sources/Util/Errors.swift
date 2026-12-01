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

import Connect
import Foundation

/**
 * `YorkieError` is an error returned by a Yorkie operation.
 */
struct YorkieError: Error, CustomStringConvertible {
    let code: Code
    let message: String

    var description: String {
        return "[code=\(self.code.rawValue)]: \(self.message)"
    }

    enum Code: String {
        /// Ok is returned when the operation completed successfully.
        case ok

        /// ErrClientNotActivated is returned when the client is not active.
        case errClientNotActivated = "ErrClientNotActivated"

        /// ErrClientNotFound is returned when the client is not found.
        case errClientNotFound = "ErrClientNotFound"

        /// ErrUnimplemented is returned when the operation is not implemented.
        case errUnimplemented = "ErrUnimplemented"

        /// ErrInvalidType is returned when the type is invalid.
        case errInvalidType = "ErrInvalidType"

        /// ErrDummy is used to verify errors for testing purposes.
        case errDummy = "ErrDummy"

        /// ErrNotAttached is returned when the resource is not attached.
        case errNotAttached = "ErrNotAttached"

        /// ErrNotDetached is returned when the resource is not detached.
        case errNotDetached = "ErrNotDetached"

        /// ErrAlreadyAttached is returned when a document with the same key is
        /// already attached, or is being attached, to this client.
        case errAlreadyAttached = "ErrAlreadyAttached"

        /// ErrDocumentAlreadyAttached is returned by the server when this client already holds an
        /// attachment of the document. After an attach response is lost the server may still hold
        /// the attachment, so a later attach of the same key by the same client is refused with
        /// this code until the client is deactivated (yorkie-team/yorkie-js-sdk#1569).
        ///
        /// The SDK does not detach automatically to recover: a detach can remove the document
        /// under the project's `RemoveOnDetach`, and it resets the checkpoint, so a retried attach
        /// would push the pending changes a second time and duplicate them for other clients.
        case errDocumentAlreadyAttached = "ErrDocumentAlreadyAttached"

        /// ErrDocumentRemoved is returned when the document is removed.
        case errDocumentRemoved = "ErrDocumentRemoved"

        /// ErrDocumentSizeExceedsLimit is returned when the document size exceeds the limit.
        case errDocumentSizeExceedsLimit = "ErrDocumentSizeExceedsLimit"

        /// ErrChangeTooLarge is returned when a single change is too large to store.
        case errChangeTooLarge = "ErrChangeTooLarge"

        /// ErrDocumentSchemaValidationFailed is returned when the document schema validation failed.
        case errDocumentSchemaValidationFailed = "ErrDocumentSchemaValidationFailed"

        /// ErrInvalidObjectKey is returned when the object key is invalid.
        case errInvalidObjectKey = "ErrInvalidObjectKey"

        /// ErrInvalidArgument is returned when the argument is invalid.
        case errInvalidArgument = "ErrInvalidArgument"

        /// ErrNotInitialized is returned when required initialization has not been completed.
        case errNotInitialized = "ErrNotInitialized"

        /// ErrNotReady is returned when execution of following actions is not ready.
        case errNotReady = "ErrNotReady"

        /// ErrRefused is returned when the execution is rejected.
        case errRefused = "ErrRefused"

        /// ErrUnexpected is returned when an unexpected error occurred (iOS only)
        case errUnexpected = "ErrUnexpected"

        /// ErrRPC is returned when an error occurred in the RPC Request
        case errRPC = "ErrRPC"

        // ErrPermissionDenied is returned when the authorization webhook denies the request.
        case errPermissionDenied = "ErrPermissionDenied"

        // ErrUnauthenticated is returned when the request does not have valid authentication credentials.
        case errUnauthenticated = "ErrUnauthenticated"

        // ErrEpochMismatch is returned when the document has been compacted and the client's epoch no longer matches the server's epoch.
        case errEpochMismatch = "ErrEpochMismatch"
        /// Returned when an offline-persistence attach cannot take the single-active-session
        /// lock because another session already holds it for this document.
        ///
        /// Its own code rather than a generic argument error, so the condition is
        /// distinguishable without matching on message text. Note that ``YorkieError`` is
        /// internal today, so an app cannot yet read this off a caught error -- upstream
        /// exposes it and iOS should, but widening the error surface is its own change.
        case errDocumentOpenElsewhere = "ErrDocumentOpenElsewhere"

        // ErrTooManyAttachments is returned when the number of attachments exceeds the limit.
        case errTooManyAttachments = "ErrTooManyAttachments"

        // ErrTooManySubscribers is returned when the number of subscribers exceeds the limit.
        case errTooManySubscribers = "ErrTooManySubscribers"

        // ErrActorMismatch is returned when a persisted document is restored under a
        // different actor than the one that wrote it. Client-side only: the server never
        // sends this code.
        case errActorMismatch = "ErrActorMismatch"

        // ErrSessionNotFound is returned when the channel session is not found on the
        // server (e.g. reclaimed via TTL). The client clears its local session id and
        // re-attaches transparently on the next first-call RefreshChannel.
        case errSessionNotFound = "ErrSessionNotFound"

        // ErrChangeApplyFailed is returned when a change pulled from the server cannot be
        // applied to the document. The checkpoint only advances once a pack's changes have
        // been applied, so a change that throws leaves it where it was and the server
        // redelivers the same pack forever; this code names that condition so it is
        // diagnosable instead of surfacing as whatever the failing operation happened to
        // throw. Local edits (``Document/update(_:_:)``) and undo/redo are not wrapped: the
        // caller that asked for them matches on the original code.
        case errChangeApplyFailed = "ErrChangeApplyFailed"

        // ErrPresenceBaseUnavailable is returned when the server has no base to fold a presence
        // patch into, because it was evicted from the cache or never reached this server. Nothing
        // in the pack was stored: the client resends it with the patch replaced by a full put. It
        // is an expected signal rather than a failure.
        case errPresenceBaseUnavailable = "ErrPresenceBaseUnavailable"

        // ErrWatchStreamIdle is reported when a watch stream stays silent for longer than the
        // heartbeat interval the server advertised allows, which is how a half-open connection
        // is told from a quiet document.
        case errWatchStreamIdle = "ErrWatchStreamIdle"
    }
}

/**
 * `errorMetadataOf` returns the error metadata of the given connect error.
 */
func errorMetadataOf(error: ConnectError) -> [String: String] {
    // NOTE(hackerwins): Currently, we only use the first detail to represent the
    // error code.
    let infos: [ErrorInfo] = error.unpackedDetails()
    return infos.first?.metadata ?? [:]
}

/**
 * `errorCodeOf` returns the error code of the given connect error.
 */
func errorCodeOf(error: ConnectError) -> String {
    return errorMetadataOf(error: error)["code"] ?? ""
}

/**
 * `isErrorCode` checks if the error is a ConnectError with the given error code.
 */
func isErrorCode(_ error: Error, _ code: String) -> Bool {
    guard let connectError = error as? ConnectError else {
        return false
    }
    return errorCodeOf(error: connectError) == code
}

func toYorkieErrorCode(from error: Error) -> YorkieError.Code? {
    guard let yorkieError = error as? YorkieError else {
        return nil
    }
    return yorkieError.code
}

func connectError(from code: Code) -> ConnectError {
    return ConnectError.from(code: code, headers: nil, trailers: nil, source: nil)
}
