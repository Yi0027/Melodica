// MCP,MCPHTTPServer.swift
// Zero-dependency loopback-only Streamable HTTP server powered by Network.framework (NWListener) for local MCP clients.

#if os(macOS)
import Foundation
import Network
import Security

/// Localhost-only HTTP/1.1 Streamable MCP server enforcing loopback, Host/Origin, and constant-time Bearer checks.
nonisolated final class MCPHTTPServer: @unchecked Sendable {

    typealias ToolListProvider = @Sendable () async -> [MCPJSONValue]
    typealias ToolCallHandler = @Sendable (_ name: String, _ arguments: [String: MCPJSONValue]) async -> MCPToolCallOutcome
    typealias ResourceListProvider = @Sendable () async -> [MCPJSONValue]
    typealias ResourceReadHandler = @Sendable (_ uri: String) async -> Result<[MCPJSONValue], MCPError>
    typealias PromptListProvider = @Sendable () async -> [MCPJSONValue]
    typealias PromptGetHandler = @Sendable (_ name: String, _ arguments: [String: String]) async -> Result<MCPJSONValue, MCPError>
    typealias StateChangeHandler = @Sendable (_ isRunning: Bool, _ port: UInt16?, _ errorMessage: String?) -> Void

    private static let maxHeaderBytes = 16 * 1024
    private static let maxBodyBytes = 2 * 1024 * 1024
    private static let readTimeoutSeconds: TimeInterval = 15

    private let queue = DispatchQueue(label: "com.melodica.mcp.http", qos: .userInitiated)
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: ConnectionSession] = [:]
    private var sessions: Set<String> = []

    private var port: UInt16
    private var requireBearerToken: Bool
    private var expectedToken: String

    private let toolListProvider: ToolListProvider
    private let toolCallHandler: ToolCallHandler
    private let resourceListProvider: ResourceListProvider
    private let resourceReadHandler: ResourceReadHandler
    private let promptListProvider: PromptListProvider
    private let promptGetHandler: PromptGetHandler
    private let stateChangeHandler: StateChangeHandler

    init(
        port: UInt16,
        requireBearerToken: Bool,
        expectedToken: String,
        toolListProvider: @escaping ToolListProvider,
        toolCallHandler: @escaping ToolCallHandler,
        resourceListProvider: @escaping ResourceListProvider,
        resourceReadHandler: @escaping ResourceReadHandler,
        promptListProvider: @escaping PromptListProvider,
        promptGetHandler: @escaping PromptGetHandler,
        stateChangeHandler: @escaping StateChangeHandler
    ) {
        self.port = port
        self.requireBearerToken = requireBearerToken
        self.expectedToken = expectedToken
        self.toolListProvider = toolListProvider
        self.toolCallHandler = toolCallHandler
        self.resourceListProvider = resourceListProvider
        self.resourceReadHandler = resourceReadHandler
        self.promptListProvider = promptListProvider
        self.promptGetHandler = promptGetHandler
        self.stateChangeHandler = stateChangeHandler
    }

    func updateAuth(requireBearerToken: Bool, expectedToken: String) {
        queue.async {
            self.requireBearerToken = requireBearerToken
            self.expectedToken = expectedToken
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopInternal(notify: false)

            guard let nwPort = NWEndpoint.Port(rawValue: self.port) else {
                self.stateChangeHandler(false, nil, "Invalid port \(self.port)")
                return
            }

            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.enableKeepalive = false
            tcpOptions.noDelay = true

            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.allowLocalEndpointReuse = true
            params.acceptLocalOnly = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: .ipv4(.loopback),
                port: nwPort
            )

            do {
                let listener = try NWListener(using: params)
                self.listener = listener
                let configuredPort = self.port

                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let actualPort = listener.port?.rawValue ?? configuredPort
                        self.stateChangeHandler(true, actualPort, nil)
                    case .failed(let error):
                        self.stopInternal(notify: false)
                        self.stateChangeHandler(false, nil, Self.friendlyListenerError(error, port: configuredPort))
                    case .cancelled:
                        self.stateChangeHandler(false, nil, nil)
                    default:
                        break
                    }
                }

                listener.newConnectionHandler = { [weak self] connection in
                    self?.handleNewConnection(connection)
                }

                listener.start(queue: self.queue)
            } catch {
                self.stateChangeHandler(false, nil, Self.friendlyListenerError(error, port: self.port))
            }
        }
    }

    func stop() {
        queue.async {
            self.stopInternal(notify: true)
        }
    }

    private func stopInternal(notify: Bool) {
        listener?.cancel()
        listener = nil
        for (_, session) in activeConnections {
            session.cancel()
        }
        activeConnections.removeAll()
        sessions.removeAll()
        if notify {
            stateChangeHandler(false, nil, nil)
        }
    }

    private static func friendlyListenerError(_ error: Error, port: UInt16) -> String {
        if case NWError.posix(let code) = error, code == .EADDRINUSE {
            return String(format: NSLocalizedString("mcp_error_port_in_use", comment: ""), Int(port))
        }
        return error.localizedDescription
    }

    // MARK: - Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        guard Self.isLoopbackEndpoint(connection.endpoint) else {
            connection.cancel()
            return
        }

        let session = ConnectionSession(connection: connection, queue: queue)
        let key = ObjectIdentifier(session)
        activeConnections[key] = session

        session.onComplete = { [weak self, key] in
            self?.activeConnections.removeValue(forKey: key)
        }
        session.onRequest = { [weak self] request, respond in
            guard let self else {
                respond(HTTPResponse.text(status: 503, reason: "Service Unavailable", body: "Server stopped"))
                return
            }
            self.handleHTTPRequest(request, respond: respond)
        }
        session.start()
    }

    private static func isLoopbackEndpoint(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let addr):
            return addr == .loopback || addr.debugDescription == "127.0.0.1"
        case .ipv6(let addr):
            return addr == .loopback || addr.debugDescription == "::1"
        case .name(let name, _):
            return name == "127.0.0.1" || name == "localhost" || name == "::1"
        @unknown default:
            return false
        }
    }

    // MARK: - HTTP Request Routing & Security Gate

    private func handleHTTPRequest(_ req: HTTPRequest, respond: @escaping @Sendable (HTTPResponse) -> Void) {
        // 1. Validate Host header against DNS rebinding
        guard let host = req.headers["host"]?.lowercased(), isAllowedHostHeader(host) else {
            respond(HTTPResponse.jsonError(status: 403, reason: "Forbidden", message: "Invalid Host header"))
            return
        }

        // 2. Reject browser-originated cross-origin requests (CSRF defense)
        if let origin = req.headers["origin"], !origin.isEmpty {
            respond(HTTPResponse.jsonError(status: 403, reason: "Forbidden", message: "Origin header is not allowed on local MCP bridge"))
            return
        }

        // 3. Bearer token verification (constant-time)
        if requireBearerToken {
            let auth = req.headers["authorization"] ?? ""
            guard let providedToken = extractBearerToken(from: auth),
                  Self.constantTimeEquals(providedToken, expectedToken) else {
                respond(HTTPResponse(
                    status: 401,
                    reason: "Unauthorized",
                    headers: [
                        "WWW-Authenticate": "Bearer realm=\"Melodica MCP\"",
                        "Content-Type": "application/json; charset=utf-8"
                    ],
                    body: Data("{\"error\":\"Unauthorized\"}".utf8)
                ))
                return
            }
        }

        // 4. Route path
        let path = req.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? req.path
        guard path == "/mcp" else {
            respond(HTTPResponse.jsonError(status: 404, reason: "Not Found", message: "Endpoint not found. Use /mcp"))
            return
        }

        switch req.method {
        case "POST":
            handleMCPPost(req, respond: respond)
        case "DELETE":
            if let sid = req.headers["mcp-session-id"] {
                sessions.remove(sid)
            }
            respond(HTTPResponse(status: 204, reason: "No Content", headers: [:], body: Data()))
        case "GET":
            respond(HTTPResponse(
                status: 405,
                reason: "Method Not Allowed",
                headers: ["Allow": "POST, DELETE", "Content-Type": "application/json; charset=utf-8"],
                body: Data("{\"error\":\"Method Not Allowed\"}".utf8)
            ))
        default:
            respond(HTTPResponse(
                status: 405,
                reason: "Method Not Allowed",
                headers: ["Allow": "POST, DELETE"],
                body: Data()
            ))
        }
    }

    private func isAllowedHostHeader(_ host: String) -> Bool {
        let p = String(port)
        return host == "127.0.0.1:\(p)"
            || host == "localhost:\(p)"
            || host == "127.0.0.1"
            || host == "localhost"
            || host == "[::1]:\(p)"
            || host == "[::1]"
    }

    private func extractBearerToken(from header: String) -> String? {
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        return String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        let maxLen = max(aBytes.count, bBytes.count)
        var diff: UInt8 = aBytes.count == bBytes.count ? 0 : 1
        for i in 0..<maxLen {
            let x = i < aBytes.count ? aBytes[i] : 0
            let y = i < bBytes.count ? bBytes[i] : 0
            diff |= (x ^ y)
        }
        return diff == 0 && !aBytes.isEmpty
    }

    // MARK: - Streamable HTTP MCP Protocol

    private func handleMCPPost(_ req: HTTPRequest, respond: @escaping @Sendable (HTTPResponse) -> Void) {
        let incomingSession = req.headers["mcp-session-id"]
        let sessionID: String
        if let incomingSession, !incomingSession.isEmpty {
            sessionID = incomingSession
            sessions.insert(incomingSession)
        } else {
            sessionID = UUID().uuidString
            sessions.insert(sessionID)
        }

        let decoder = JSONDecoder()
        guard let rpc = try? decoder.decode(MCPJSONRPCRequest.self, from: req.body) else {
            let body = encodeRPCError(id: .null, code: -32700, message: "Parse error: invalid JSON-RPC 2.0 request")
            respond(HTTPResponse.json(status: 400, reason: "Bad Request", sessionID: sessionID, body: body))
            return
        }

        // JSON-RPC Notification (no `id`) -> 202 Accepted
        if rpc.id == nil && rpc.method.hasPrefix("notifications/") {
            respond(HTTPResponse(
                status: 202,
                reason: "Accepted",
                headers: ["Mcp-Session-Id": sessionID],
                body: Data()
            ))
            return
        }

        let rpcID = rpc.id ?? .null
        let listProvider = self.toolListProvider
        let callHandler = self.toolCallHandler
        let resListProvider = self.resourceListProvider
        let resReadHandler = self.resourceReadHandler
        let prmListProvider = self.promptListProvider
        let prmGetHandler = self.promptGetHandler

        Task {
            let responseBody: Data
            switch rpc.method {
            case "initialize":
                let clientProto = rpc.params?.objectValue?["protocolVersion"]?.stringValue
                let negotiatedProto = (clientProto == "2024-11-05" || clientProto == "2025-03-26")
                    ? clientProto!
                    : "2025-03-26"
                let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                let result: MCPJSONValue = .object([
                    "protocolVersion": .string(negotiatedProto),
                    "capabilities": .object([
                        "tools": .object(["listChanged": .bool(false)]),
                        "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)]),
                        "prompts": .object(["listChanged": .bool(false)])
                    ]),
                    "serverInfo": .object([
                        "name": .string("Melodica"),
                        "version": .string(appVersion)
                    ])
                ])
                responseBody = Self.encodeRPCResult(id: rpcID, result: result)

            case "ping", "notifications/initialized":
                responseBody = Self.encodeRPCResult(id: rpcID, result: .object([:]))

            case "tools/list":
                let tools = await listProvider()
                responseBody = Self.encodeRPCResult(id: rpcID, result: .object([
                    "tools": .array(tools)
                ]))

            case "tools/call":
                guard let paramsObj = rpc.params?.objectValue,
                      let toolName = paramsObj["name"]?.stringValue, !toolName.isEmpty else {
                    responseBody = Self.encodeRPCError(id: rpcID, code: -32602, message: "Missing required parameter: name")
                    break
                }
                let args = paramsObj["arguments"]?.objectValue ?? [:]
                let outcome = await callHandler(toolName, args)
                let result: MCPJSONValue = .object([
                    "content": .array(outcome.content),
                    "isError": .bool(outcome.isError)
                ])
                responseBody = Self.encodeRPCResult(id: rpcID, result: result)

            case "resources/list":
                let resources = await resListProvider()
                responseBody = Self.encodeRPCResult(id: rpcID, result: .object([
                    "resources": .array(resources)
                ]))

            case "resources/read":
                guard let paramsObj = rpc.params?.objectValue,
                      let uri = paramsObj["uri"]?.stringValue, !uri.isEmpty else {
                    responseBody = Self.encodeRPCError(id: rpcID, code: -32602, message: "Missing required parameter: uri")
                    break
                }
                switch await resReadHandler(uri) {
                case .success(let contents):
                    responseBody = Self.encodeRPCResult(id: rpcID, result: .object([
                        "contents": .array(contents)
                    ]))
                case .failure(let err):
                    responseBody = Self.encodeRPCError(id: rpcID, code: err.code, message: err.message)
                }

            case "prompts/list":
                let prompts = await prmListProvider()
                responseBody = Self.encodeRPCResult(id: rpcID, result: .object([
                    "prompts": .array(prompts)
                ]))

            case "prompts/get":
                guard let paramsObj = rpc.params?.objectValue,
                      let promptName = paramsObj["name"]?.stringValue, !promptName.isEmpty else {
                    responseBody = Self.encodeRPCError(id: rpcID, code: -32602, message: "Missing required parameter: name")
                    break
                }
                var coercedArgs: [String: String] = [:]
                if let rawArgs = paramsObj["arguments"]?.objectValue {
                    for (k, v) in rawArgs {
                        switch v {
                        case .string(let s): coercedArgs[k] = s
                        case .int(let i): coercedArgs[k] = String(i)
                        case .double(let d): coercedArgs[k] = String(d)
                        case .bool(let b): coercedArgs[k] = String(b)
                        default: break
                        }
                    }
                }
                switch await prmGetHandler(promptName, coercedArgs) {
                case .success(let promptResult):
                    responseBody = Self.encodeRPCResult(id: rpcID, result: promptResult)
                case .failure(let err):
                    responseBody = Self.encodeRPCError(id: rpcID, code: err.code, message: err.message)
                }

            default:
                responseBody = Self.encodeRPCError(id: rpcID, code: -32601, message: "Method not found: \(rpc.method)")
            }

            respond(HTTPResponse.json(status: 200, reason: "OK", sessionID: sessionID, body: responseBody))
        }
    }

    private static func encodeRPCResult(id: MCPJSONValue, result: MCPJSONValue) -> Data {
        let payload: MCPJSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
        return (try? JSONEncoder().encode(payload)) ?? Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"result\":{}}".utf8)
    }

    private static func encodeRPCError(id: MCPJSONValue, code: Int, message: String) -> Data {
        let payload: MCPJSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(code),
                "message": .string(message)
            ])
        ])
        return (try? JSONEncoder().encode(payload)) ?? Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}".utf8)
    }

    private func encodeRPCError(id: MCPJSONValue, code: Int, message: String) -> Data {
        Self.encodeRPCError(id: id, code: code, message: message)
    }
}

// MARK: - HTTP Wire Parsing & Connection Session

nonisolated private struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

nonisolated private struct HTTPResponse: Sendable {
    let status: Int
    let reason: String
    let headers: [String: String]
    let body: Data

    static func json(status: Int, reason: String, sessionID: String, body: Data) -> HTTPResponse {
        HTTPResponse(
            status: status,
            reason: reason,
            headers: [
                "Content-Type": "application/json; charset=utf-8",
                "Mcp-Session-Id": sessionID
            ],
            body: body
        )
    }

    static func jsonError(status: Int, reason: String, message: String) -> HTTPResponse {
        let obj: MCPJSONValue = .object(["error": .string(message)])
        let data = (try? JSONEncoder().encode(obj)) ?? Data("{\"error\":\"Error\"}".utf8)
        return HTTPResponse(
            status: status,
            reason: reason,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: data
        )
    }

    static func text(status: Int, reason: String, body: String) -> HTTPResponse {
        HTTPResponse(
            status: status,
            reason: reason,
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(body.utf8)
        )
    }

    func serialize() -> Data {
        var headerText = "HTTP/1.1 \(status) \(reason)\r\n"
        headerText += "Content-Length: \(body.count)\r\n"
        headerText += "Connection: close\r\n"
        headerText += "Cache-Control: no-store\r\n"
        for (k, v) in headers {
            headerText += "\(k): \(v)\r\n"
        }
        headerText += "\r\n"
        var data = Data(headerText.utf8)
        data.append(body)
        return data
    }
}

nonisolated private final class ConnectionSession: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private var headerEndIndex: Int?
    private var parsedMethod: String = ""
    private var parsedPath: String = ""
    private var parsedHeaders: [String: String] = [:]
    private var expectedBodyLength: Int?
    private var isChunked = false
    private var didFinish = false
    private var timeoutWorkItem: DispatchWorkItem?

    var onRequest: ((HTTPRequest, @escaping @Sendable (HTTPResponse) -> Void) -> Void)?
    var onComplete: (() -> Void)?

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() {
        let timeout = DispatchWorkItem { [weak self] in
            self?.sendErrorAndClose(HTTPResponse.jsonError(status: 408, reason: "Request Timeout", message: "Request timed out"))
        }
        self.timeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + 15, execute: timeout)

        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.finish()
            } else if case .cancelled = state {
                self?.finish()
            }
        }
        connection.start(queue: queue)
        receiveNext()
    }

    func cancel() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        didFinish = true
        connection.cancel()
    }

    private func receiveNext() {
        guard !didFinish else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !self.didFinish else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                if self.tryProcessBuffer() {
                    return
                }
            }
            if let error {
                _ = error
                self.finish()
                return
            }
            if isComplete {
                // Handle EOF when no Content-Length was provided and headers already parsed
                if let bodyStart = self.headerEndIndex {
                    let body = self.buffer.subdata(in: bodyStart..<self.buffer.count)
                    self.dispatchParsedRequest(body: body)
                } else {
                    self.finish()
                }
                return
            }
            self.receiveNext()
        }
    }

    /// Returns true once a complete HTTP request has been dispatched or rejected.
    private func tryProcessBuffer() -> Bool {
        if headerEndIndex == nil {
            if buffer.count > 16 * 1024 {
                sendErrorAndClose(HTTPResponse.jsonError(status: 431, reason: "Request Header Fields Too Large", message: "Headers too large"))
                return true
            }
            let delimiter = Data("\r\n\r\n".utf8)
            guard let range = buffer.range(of: delimiter) else {
                return false
            }

            let headerData = buffer.subdata(in: 0..<range.lowerBound)
            guard let headerString = String(data: headerData, encoding: .utf8) else {
                sendErrorAndClose(HTTPResponse.jsonError(status: 400, reason: "Bad Request", message: "Malformed HTTP headers"))
                return true
            }

            let lines = headerString.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else {
                sendErrorAndClose(HTTPResponse.jsonError(status: 400, reason: "Bad Request", message: "Missing request line"))
                return true
            }
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2 else {
                sendErrorAndClose(HTTPResponse.jsonError(status: 400, reason: "Bad Request", message: "Malformed request line"))
                return true
            }

            parsedMethod = String(parts[0]).uppercased()
            parsedPath = String(parts[1])
            parsedHeaders = [:]
            for line in lines.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    parsedHeaders[key] = val
                }
            }

            headerEndIndex = range.upperBound

            if let te = parsedHeaders["transfer-encoding"]?.lowercased(), te.contains("chunked") {
                isChunked = true
            } else if let cl = parsedHeaders["content-length"], let len = Int(cl), len >= 0 {
                if len > 2 * 1024 * 1024 {
                    sendErrorAndClose(HTTPResponse.jsonError(status: 413, reason: "Payload Too Large", message: "Body exceeds 2 MB limit"))
                    return true
                }
                expectedBodyLength = len
            } else {
                expectedBodyLength = 0
            }
        }

        guard let bodyStart = headerEndIndex else { return false }
        let available = buffer.count - bodyStart

        if isChunked {
            let chunkSlice = buffer.subdata(in: bodyStart..<buffer.count)
            switch decodeChunkedBody(chunkSlice) {
            case .incomplete:
                if available > 2 * 1024 * 1024 {
                    sendErrorAndClose(HTTPResponse.jsonError(status: 413, reason: "Payload Too Large", message: "Body exceeds 2 MB limit"))
                    return true
                }
                return false
            case .malformed:
                sendErrorAndClose(HTTPResponse.jsonError(status: 400, reason: "Bad Request", message: "Malformed chunked body"))
                return true
            case .complete(let decodedBody):
                dispatchParsedRequest(body: decodedBody)
                return true
            }
        }

        let targetLength = expectedBodyLength ?? 0
        if available < targetLength {
            return false
        }

        let body = buffer.subdata(in: bodyStart..<(bodyStart + targetLength))
        dispatchParsedRequest(body: body)
        return true
    }

    private enum ChunkedDecodeState {
        case incomplete
        case malformed
        case complete(Data)
    }

    private func decodeChunkedBody(_ data: Data) -> ChunkedDecodeState {
        var offset = data.startIndex
        var output = Data()
        let crlf = Data("\r\n".utf8)

        while true {
            guard let lineRange = data.range(of: crlf, in: offset..<data.endIndex) else {
                return .incomplete
            }
            let sizeLineData = data.subdata(in: offset..<lineRange.lowerBound)
            guard let sizeLine = String(data: sizeLineData, encoding: .ascii)?
                .split(separator: ";", maxSplits: 1)
                .first?
                .trimmingCharacters(in: .whitespaces),
                  let chunkSize = Int(sizeLine, radix: 16),
                  chunkSize >= 0 else {
                return .malformed
            }

            offset = lineRange.upperBound
            if chunkSize == 0 {
                // Consume trailing CRLF after last-chunk if available
                return .complete(output)
            }
            if output.count + chunkSize > 2 * 1024 * 1024 {
                return .malformed
            }
            guard data.endIndex - offset >= chunkSize + 2 else {
                return .incomplete
            }
            output.append(data.subdata(in: offset..<(offset + chunkSize)))
            offset += chunkSize + 2
        }
    }

    private func dispatchParsedRequest(body: Data) {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let req = HTTPRequest(method: parsedMethod, path: parsedPath, headers: parsedHeaders, body: body)
        let queue = self.queue
        let conn = self.connection
        let closeSession: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            queue.async {
                self.finish()
            }
        }
        onRequest?(req) { response in
            queue.async {
                let wire = response.serialize()
                conn.send(content: wire, completion: .contentProcessed { _ in
                    closeSession()
                })
            }
        }
    }

    private func sendErrorAndClose(_ response: HTTPResponse) {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let wire = response.serialize()
        connection.send(content: wire, completion: .contentProcessed { [weak self] _ in
            self?.finish()
        })
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        connection.cancel()
        onComplete?()
    }
}
#endif
