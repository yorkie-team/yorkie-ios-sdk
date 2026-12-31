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
import SwiftProtobuf
import XCTest
@testable import Yorkie

/// Ports `packages/sdk/test/unit/client/retryable_test.ts` from yorkie-js-sdk v0.7.33
/// (yorkie-js-sdk#1595 "Recover React providers from a transient activate or attach failure").
final class RetryableTests: XCTestCase {
    private struct TokenAPIFailure: Error {}

    /// Builds a server error carrying the given Yorkie code where `errorCodeOf(error:)` reads it.
    private func serverError(_ code: YorkieError.Code, _ connectCode: Connect.Code) -> ConnectError {
        var info = Google_Rpc_ErrorInfo()
        info.metadata = ["code": code.rawValue]
        let payload = (try? info.serializedData()) ?? Data()
        return ConnectError(code: connectCode,
                            message: code.rawValue,
                            details: [ConnectError.Detail(type: "google.rpc.ErrorInfo", payload: payload)])
    }

    private func transportError(_ code: Connect.Code) -> ConnectError {
        ConnectError(code: code, message: "down", exception: nil, details: [], metadata: [:])
    }

    func test_retries_the_transport_failures() {
        // `deadlineExceeded` is what connect-swift reports for `URLError.timedOut`.
        for code in [Connect.Code.canceled, .unknown, .resourceExhausted, .unavailable, .deadlineExceeded] {
            XCTAssertTrue(isRetryableError(self.transportError(code)), "\(code)")
        }
    }

    func test_does_not_retry_a_request_refused_on_its_content_or_on_a_project_limit() {
        // The server sends these as `resourceExhausted`, a transport code that is otherwise retried.
        for code in [YorkieError.Code.errDocumentSizeExceedsLimit, .errChangeTooLarge, .errTooManyAttachments] {
            XCTAssertFalse(isRetryableError(self.serverError(code, .resourceExhausted)), code.rawValue)
        }
    }

    func test_retries_errUnauthenticated_and_errTooManySubscribers() {
        // Neither Connect code is a transport one, so the Yorkie code decides.
        XCTAssertTrue(isRetryableError(self.serverError(.errUnauthenticated, .unauthenticated)))
        XCTAssertTrue(isRetryableError(self.serverError(.errTooManySubscribers, .failedPrecondition)))
    }

    func test_does_not_retry_any_other_server_error() {
        XCTAssertFalse(isRetryableError(self.serverError(.errPermissionDenied, .permissionDenied)))
        XCTAssertFalse(isRetryableError(self.serverError(.errClientNotFound, .notFound)))
        XCTAssertFalse(isRetryableError(self.transportError(.invalidArgument)))
    }

    func test_retries_an_injectors_error_whatever_its_type() {
        // A token API that is itself a Connect service fails with its own codes; they say nothing about
        // the Yorkie server.
        XCTAssertTrue(isRetryableError(InjectorError.mark(self.transportError(.internalError))))
        XCTAssertFalse(isRetryableError(self.transportError(.internalError)))
    }

    func test_does_not_retry_an_sdk_misuse_except_errUnauthenticated() {
        XCTAssertFalse(isRetryableError(YorkieError(code: .errClientNotActivated, message: "inactive")))
        XCTAssertTrue(isRetryableError(YorkieError(code: .errUnauthenticated, message: "no token")))
    }

    func test_retries_an_error_from_outside_the_sdk() {
        XCTAssertTrue(isRetryableError(TokenAPIFailure()))
        XCTAssertTrue(isRetryableError(URLError(.notConnectedToInternet)))
    }
}
