/*
 * Copyright 2025 The Yorkie Authors. All rights reserved.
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
import NIO
import NIOHTTP1

/// Records every auth webhook request, so a test can count what the server asked while a token
/// refresh was failing (JS `webhookCalls`).
final class WebhookCallLog: @unchecked Sendable {
    struct Call: Equatable {
        let token: String
        let method: String
    }

    static let shared = WebhookCallLog()

    private let lock = NSLock()
    private var recorded = [Call]()

    var calls: [Call] { self.lock.withLock { self.recorded } }

    func record(token: String, method: String) {
        self.lock.withLock { self.recorded.append(Call(token: token, method: method)) }
    }
}

/// Records the body of every event webhook request.
final class EventWebhookLog: @unchecked Sendable {
    static let shared = EventWebhookLog()

    private let lock = NSLock()
    private var recorded = [[String: Any]]()

    /// Returns the `attributes` of the requests of the given type about the given document, in the
    /// order they arrived.
    func attributes(ofType type: String, documentKey: String) -> [[String: Any]] {
        self.lock.withLock { self.recorded }
            .filter { $0["type"] as? String == type }
            .compactMap { $0["attributes"] as? [String: Any] }
            .filter { $0["key"] as? String == documentKey }
    }

    func record(_ body: [String: Any]) {
        self.lock.withLock { self.recorded.append(body) }
    }
}

final class WebhookServer {
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private var channel: Channel?
    private let port: Int

    init(port: Int = 3004) {
        self.port = port
    }

    func start() throws {
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline().flatMap {
                    channel.pipeline.addHandler(WebhookRequestHandler())
                }
            }

            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 16)
            .childChannelOption(ChannelOptions.recvAllocator, value: AdaptiveRecvByteBufferAllocator())

        // Bind on 0.0.0.0 so the server is reachable both from the host (CI runs
        // yorkie natively) and from a Docker-hosted yorkie via host.docker.internal.
        self.channel = try bootstrap.bind(host: "0.0.0.0", port: self.port).wait()
        print("✅ Webhook server started on port \(self.port) (advertising host: \(Self.advertisedHost))")
    }

    func stop() {
        try? self.channel?.close().wait()
        try? self.group.syncShutdownGracefully()
        print("🛑 Webhook server stopped")
    }

    var authWebhookUrl: String {
        return "http://\(Self.advertisedHost):\(self.port)/auth-webhook"
    }

    var eventWebhookUrl: String {
        return "http://\(Self.advertisedHost):\(self.port)/event-webhook"
    }

    /// Host that the *yorkie server* will use to reach this webhook.
    /// Defaults to `127.0.0.1` (works for the native server on the same host,
    /// matching CI). When yorkie is running inside Docker, export
    /// `WEBHOOK_HOST=host.docker.internal` before `swift test`.
    private static let advertisedHost: String = {
        let override = ProcessInfo.processInfo.environment["WEBHOOK_HOST"] ?? ""
        return override.isEmpty ? "127.0.0.1" : override
    }()
}

final class WebhookRequestHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private var buffer: ByteBuffer?
    private var headers: HTTPHeaders?
    private var keepAlive = false
    private var uri: String?

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let reqPart = self.unwrapInboundIn(data)

        switch reqPart {
        case .head(let requestHead):
            self.uri = requestHead.uri
            self.headers = requestHead.headers
            self.buffer = context.channel.allocator.buffer(capacity: 0)
            self.keepAlive = requestHead.isKeepAlive

        case .body(var byteBuffer):
            self.buffer?.writeBuffer(&byteBuffer)

        case .end:
            if self.uri == "/event-webhook" {
                self.receiveEvent(context: context)
                return
            }

            guard self.uri == "/auth-webhook",
                  let buffer = self.buffer,
                  let bytes = buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes)
            else {
                self.sendResponse(context: context, status: .badRequest, body: #"{"allowed": false, "reason": "invalid body"}"#)
                return
            }

            let bodyData = Data(bytes)
            guard let json = try? JSONSerialization.jsonObject(with: bodyData, options: []) as? [String: Any],
                  let token = json["token"] as? String
            else {
                self.sendResponse(context: context, status: .unauthorized, body: #"{"allowed": false, "reason": "invalid token"}"#)
                return
            }

            WebhookCallLog.shared.record(token: token, method: (json["method"] as? String) ?? "")

            if token.hasPrefix("token") {
                let parts = token.split(separator: "-")
                if parts.count >= 2, let expiry = Double(parts[1]), expiry < Date().timeIntervalSince1970 {
                    self.sendResponse(context: context, status: .unauthorized, body: #"{"allowed": false, "reason": "expired token"}"#)
                    return
                }
                self.sendResponse(context: context, status: .ok, body: #"{"allowed": true}"#)
            } else if token == "not-allowed-token" {
                self.sendResponse(context: context, status: .forbidden, body: #"{"allowed": false}"#)
            } else {
                self.sendResponse(context: context, status: .unauthorized, body: #"{"allowed": false, "reason": "invalid token"}"#)
            }
        }
    }

    private func receiveEvent(context: ChannelHandlerContext) {
        let body = self.buffer.map { Data($0.readableBytesView) } ?? Data()
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            self.sendResponse(context: context, status: .badRequest, body: "{}")
            return
        }
        EventWebhookLog.shared.record(json)
        self.sendResponse(context: context, status: .ok, body: "{}")
    }

    private func sendResponse(context: ChannelHandlerContext, status: HTTPResponseStatus, body: String) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: "application/json")
        headers.add(name: "Content-Length", value: "\(body.utf8.count)")
        let head = HTTPResponseHead(version: .http1_1, status: status, headers: headers)

        context.write(self.wrapOutboundOut(.head(head)), promise: nil)

        var buffer = context.channel.allocator.buffer(capacity: body.utf8.count)
        buffer.writeString(body)
        context.write(self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)

        let end = self.keepAlive ? HTTPServerResponsePart.end(nil) : .end(nil)
        context.writeAndFlush(self.wrapOutboundOut(end), promise: nil)
    }
}
