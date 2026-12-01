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
import SwiftProtobuf
import XCTest
@testable import Yorkie

final class DocumentAlreadyAttachedErrorTests: XCTestCase {
    func test_server_refusal_of_a_second_attach_is_recognised() {
        var info = Google_Rpc_ErrorInfo()
        info.metadata = ["code": "ErrDocumentAlreadyAttached"]
        let error = ConnectError(
            code: .failedPrecondition,
            message: "document already attached",
            details: [ConnectError.Detail(type: "google.rpc.ErrorInfo", payload: (try? info.serializedData()) ?? Data())]
        )

        XCTAssertEqual(YorkieError.Code(rawValue: errorCodeOf(error: error)), .errDocumentAlreadyAttached)
        XCTAssertTrue(isErrorCode(error, YorkieError.Code.errDocumentAlreadyAttached.rawValue))
    }
}
