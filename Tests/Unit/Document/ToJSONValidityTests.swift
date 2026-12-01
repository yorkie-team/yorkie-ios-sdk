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

import XCTest
@testable import Yorkie

/// `Document.toJSON()` must be text that a JSON parser accepts, whatever the document holds:
/// a client that reads the document through it (the Chat example does) cannot otherwise
/// trust it. JS `escapeString` leaves `'` alone, as this SDK does now, but it emits control
/// characters raw and writes `NaN` and `Infinity`, none of which is valid JSON, so this SDK
/// writes `\u00xx` and `null` instead.
@MainActor
final class ToJSONValidityTests: XCTestCase {
    private func parsed(_ doc: Document, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let data = try XCTUnwrap(doc.toJSON().data(using: .utf8), file: file, line: line)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], "invalid JSON: \(doc.toJSON())", file: file, line: line)
    }

    func test_an_apostrophe_in_a_string_is_not_escaped() throws {
        let doc = Document(key: "json-apostrophe")
        try doc.update { root, _ in root.text = "don't" }

        XCTAssertEqual(doc.toJSON(), "{\"text\":\"don't\"}")
        XCTAssertEqual(try self.parsed(doc)["text"] as? String, "don't")
    }

    func test_control_characters_are_escaped() throws {
        let doc = Document(key: "json-control")
        let raw = "a\u{1}b\u{1F}c\u{7F}\nd\te\u{8}f\u{C}g\u{2028}h\u{2029}i\"j\\k"
        try doc.update { root, _ in root.text = raw }

        XCTAssertTrue(doc.toJSON().contains("a\\u0001b\\u001fc"))
        XCTAssertEqual(try self.parsed(doc)["text"] as? String, raw)
    }

    func test_object_keys_are_escaped() throws {
        let doc = Document(key: "json-keys")
        let keys = ["it's", "say \"hi\"", "back\\slash", "new\nline", "ctl\u{2}"]
        try doc.update { root, _ in
            for key in keys where !key.contains(".") {
                root.set(key: key, value: Int32(1))
            }
        }

        let root = try self.parsed(doc)
        XCTAssertEqual(Set(root.keys), Set(keys))
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(doc.toSortedJSON().utf8)))
    }

    func test_a_key_cannot_forge_structure() throws {
        let doc = Document(key: "json-forge")
        try doc.update { root, _ in root.set(key: "a\":1,\"b", value: Int32(2)) }

        let root = try self.parsed(doc)
        XCTAssertEqual(Array(root.keys), ["a\":1,\"b"])
    }

    func test_non_finite_doubles_are_null() throws {
        let doc = Document(key: "json-double")
        try doc.update { root, _ in
            root.nan = Double.nan
            root.inf = Double.infinity
            root.ninf = -Double.infinity
            root.fine = 1.5
        }

        let root = try self.parsed(doc)
        XCTAssertTrue(root["nan"] is NSNull)
        XCTAssertTrue(root["inf"] is NSNull)
        XCTAssertTrue(root["ninf"] is NSNull)
        XCTAssertEqual(root["fine"] as? Double, 1.5)
    }

    func test_text_and_attributes_with_special_characters_are_valid() throws {
        let doc = Document(key: "json-text")
        try doc.update { root, _ in
            root.content = JSONText()
            _ = (root.content as? JSONText)?.edit(0, 0, "it's a\u{1}b", ["k'ey": "v'al\u{1}"])
        }

        let content = try XCTUnwrap(self.parsed(doc)["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["val"] as? String, "it's a\u{1}b")
    }

    func test_tree_text_and_attributes_with_special_characters_are_valid() throws {
        let doc = Document(key: "json-tree")
        try doc.update { root, _ in
            root.tree = JSONTree(initialRoot: JSONTreeElementNode(type: "doc", children: [
                JSONTreeElementNode(type: "p", children: [JSONTreeTextNode(value: "it's\u{1}")], attributes: ["a'b": "c'd\u{1}"])
            ]))
        }

        XCTAssertNoThrow(try self.parsed(doc))
    }
}
