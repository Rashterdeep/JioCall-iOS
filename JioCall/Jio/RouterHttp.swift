import Foundation
import Network
import Security
import zlib

/// Raw HTTP/1.1 client over Network.framework matching the exact request shapes
/// expected by JioFiber / JioAirFiber ONTs:
/// - Port 8080 (`getAccount`): lowercase headers in `ureq/3.4.2` order, keep-alive, gzip.
/// - Port 8443 (`get`): bare `Host` (no port), `Connection: close`, self-signed TLS
///   accepted strictly for local/private addresses.
enum RouterHttp {
    struct Response {
        let status: Int
        let headers: [(String, String)]
        let body: String

        func header(_ name: String) -> String? {
            headers.last { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
        }
    }

    static let ureqAgent = "ureq/3.4.2"

    static func get(
        host: String,
        port: Int,
        path: String,
        headers: [(String, String)] = [],
        secure: Bool = false,
        timeoutSeconds: TimeInterval = 15
    ) async throws -> Response {
        let target = host.trimmingCharacters(in: .whitespacesAndNewlines)
        var head = "GET \(path) HTTP/1.1\r\n"
        head += "Host: \(JioRouter.urlHost(target))\r\n"
        head += "Connection: close\r\n"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        return try await exchange(host: target, port: port, requestHead: head, secure: secure, timeoutSeconds: timeoutSeconds)
    }

    static func getAccount(
        host: String,
        port: Int,
        path: String = "/request_account",
        timeoutSeconds: TimeInterval = 8
    ) async throws -> Response {
        let target = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = "GET \(path) HTTP/1.1\r\n"
            + "accept-encoding: gzip\r\n"
            + "user-agent: \(ureqAgent)\r\n"
            + "accept: */*\r\n"
            + "host: \(JioRouter.urlHost(target)):\(port)\r\n"
            + "\r\n"
        return try await exchange(host: target, port: port, requestHead: head, secure: false, timeoutSeconds: timeoutSeconds)
    }

    // MARK: - Transport

    private static func exchange(
        host: String,
        port: Int,
        requestHead: String,
        secure: Bool,
        timeoutSeconds: TimeInterval
    ) async throws -> Response {
        guard !host.isEmpty else {
            throw JioError(message: "Enter the router's address.")
        }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw JioError(message: "Invalid port: \(port)")
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.connectionTimeout = 4

        let parameters: NWParameters
        if secure {
            let tlsOptions = NWProtocolTLS.Options()
            let allowSelfSigned = isLocalOrRouterHost(host)
            if allowSelfSigned {
                sec_protocol_options_set_verify_block(
                    tlsOptions.securityProtocolOptions,
                    { _, _, complete in
                        complete(true)
                    },
                    DispatchQueue.global(qos: .userInitiated)
                )
            }
            // Some Jio ONTs use older TLS 1.2 cipher suites; allow TLS 1.2+.
            sec_protocol_options_set_min_tls_protocol_version(
                tlsOptions.securityProtocolOptions,
                .TLSv12
            )
            parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        } else {
            parameters = NWParameters(tls: nil, tcp: tcpOptions)
        }

        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        let queue = DispatchQueue(label: "com.rashterdeep.jiocall.routerhttp")

        return try await withCheckedThrowingContinuation { continuation in
            let state = ExchangeState(continuation: continuation, connection: connection, host: host)

            let timeoutItem = DispatchWorkItem {
                state.finish(with: .failure(JioError(message: "\(host) took too long to answer.")))
            }
            state.timeoutItem = timeoutItem
            queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

            connection.stateUpdateHandler = { connState in
                switch connState {
                case .ready:
                    // Extra guard for resolved IPv4/IPv6 when hostname was used.
                    if secure, let remoteEndpoint = connection.currentPath?.remoteEndpoint,
                       case let .hostPort(remoteHost, _) = remoteEndpoint {
                        if !isLocalOrRouterHost("\(remoteHost)") && !isLocalOrRouterHost(host) {
                            state.finish(with: .failure(JioError(message: "Refusing insecure TLS to non-local host \(host).")))
                            return
                        }
                    }
                    let payload = Data(requestHead.utf8)
                    connection.send(content: payload, completion: .contentProcessed { sendError in
                        if let sendError {
                            state.finish(with: .failure(JioError(message: "Cannot send request to \(host): \(sendError.localizedDescription)")))
                            return
                        }
                        receiveNextChunk(connection: connection, state: state, host: host)
                    })
                case .failed(let error):
                    state.finish(with: .failure(JioError(message: "Cannot reach \(host): \(error.localizedDescription)")))
                case .waiting(let error):
                    // Fail promptly on definitive unreachable/refused errors.
                    if case .posix(let code) = error, code == .ECONNREFUSED || code == .ENETUNREACH || code == .EHOSTUNREACH {
                        state.finish(with: .failure(JioError(message: "Cannot reach \(host): \(error.localizedDescription)")))
                    }
                case .cancelled:
                    state.finish(with: .failure(JioError(message: "Connection to \(host) cancelled.")))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private static func receiveNextChunk(connection: NWConnection, state: ExchangeState, host: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                state.buffer.append(data)
                if isResponseComplete(state.buffer) {
                    do {
                        let parsed = try parseResponse(state.buffer)
                        state.finish(with: .success(parsed))
                    } catch {
                        state.finish(with: .failure(error))
                    }
                    return
                }
            }

            if isComplete || error != nil {
                // Jio ONTs frequently close TLS without close_notify after sending full body.
                if !state.buffer.isEmpty {
                    do {
                        let parsed = try parseResponse(state.buffer)
                        state.finish(with: .success(parsed))
                    } catch {
                        state.finish(with: .failure(error))
                    }
                } else if let error {
                    state.finish(with: .failure(JioError(message: "Cannot read response from \(host): \(error.localizedDescription)")))
                } else {
                    state.finish(with: .failure(JioError(message: "No response from \(host).")))
                }
                return
            }

            receiveNextChunk(connection: connection, state: state, host: host)
        }
    }

    // MARK: - HTTP parsing

    static func parseResponse(_ raw: Data) throws -> Response {
        guard let splitRange = raw.range(of: Data("\r\n\r\n".utf8)) else {
            throw JioError(message: "Router response has no HTTP header terminator.")
        }
        let headData = raw.subdata(in: 0..<splitRange.lowerBound)
        guard let headText = String(data: headData, encoding: .isoLatin1) else {
            throw JioError(message: "Cannot decode HTTP headers from router.")
        }
        let lines = headText.components(separatedBy: "\r\n")
        let statusLine = lines.first ?? ""
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let status = Int(parts[1]) else {
            throw JioError(message: "Unexpected HTTP response: \(statusLine)")
        }

        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                headers.append((name, value))
            }
        }

        var bodyData = raw.subdata(in: splitRange.upperBound..<raw.count)

        let isChunked = headers.contains {
            $0.0.caseInsensitiveCompare("Transfer-Encoding") == .orderedSame &&
                $0.1.localizedCaseInsensitiveContains("chunked")
        }
        if isChunked {
            bodyData = dechunk(bodyData)
        }

        let isGzipped = headers.contains {
            $0.0.caseInsensitiveCompare("Content-Encoding") == .orderedSame &&
                $0.1.localizedCaseInsensitiveContains("gzip")
        }
        if isGzipped && !bodyData.isEmpty {
            if let inflated = gunzip(bodyData) {
                bodyData = inflated
            }
        }

        let body = String(data: bodyData, encoding: .utf8)
            ?? String(data: bodyData, encoding: .isoLatin1)
            ?? ""
        return Response(status: status, headers: headers, body: body)
    }

    private static func isResponseComplete(_ raw: Data) -> Bool {
        let separator = Data("\r\n\r\n".utf8)
        guard let splitRange = raw.range(of: separator) else { return false }
        let headData = raw.subdata(in: 0..<splitRange.lowerBound)
        guard let headText = String(data: headData, encoding: .isoLatin1) else { return false }
        let lines = headText.components(separatedBy: "\r\n")
        if let first = lines.first {
            let parts = first.split(separator: " ")
            if parts.count >= 2, let code = Int(parts[1]),
               (100...199).contains(code) || code == 204 || code == 304 {
                return true
            }
        }

        var contentLength: Int?
        var chunked = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name.caseInsensitiveCompare("Content-Length") == .orderedSame {
                contentLength = Int(value)
            } else if name.caseInsensitiveCompare("Transfer-Encoding") == .orderedSame &&
                        value.localizedCaseInsensitiveContains("chunked") {
                chunked = true
            }
        }

        let bodyStart = splitRange.upperBound
        if chunked {
            let crlf = Data("\r\n".utf8)
            var pos = bodyStart
            while true {
                guard let lineEnd = raw.range(of: crlf, in: pos..<raw.count) else { return false }
                let sizeData = raw.subdata(in: pos..<lineEnd.lowerBound)
                guard let sizeLine = String(data: sizeData, encoding: .isoLatin1) else { return false }
                let hex = sizeLine.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
                guard let size = Int(hex, radix: 16) else { return false }
                pos = lineEnd.upperBound
                if size == 0 {
                    while true {
                        guard let trailerEnd = raw.range(of: crlf, in: pos..<raw.count) else { return false }
                        if trailerEnd.lowerBound == pos { return true }
                        pos = trailerEnd.upperBound
                    }
                }
                pos += size + 2
                if pos > raw.count { return false }
            }
        }

        if let contentLength {
            return raw.count - bodyStart >= contentLength
        }
        return false
    }

    private static func dechunk(_ data: Data) -> Data {
        let crlf = Data("\r\n".utf8)
        var out = Data()
        var offset = 0
        while offset < data.count {
            guard let lineEnd = data.range(of: crlf, in: offset..<data.count) else { break }
            let sizeData = data.subdata(in: offset..<lineEnd.lowerBound)
            guard let sizeLine = String(data: sizeData, encoding: .isoLatin1) else { break }
            let hex = sizeLine.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let size = Int(hex, radix: 16), size > 0 else { break }
            let start = lineEnd.upperBound
            guard start + size <= data.count else { break }
            out.append(data.subdata(in: start..<(start + size)))
            offset = start + size + 2
        }
        return out
    }

    private static func gunzip(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        var status = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data(capacity: max(data.count * 2, 1024))
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let success = data.withUnsafeBytes { rawPtr -> Bool in
            guard let base = rawPtr.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            repeat {
                let res: Int32 = buffer.withUnsafeMutableBytes { outRaw in
                    stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                status = res
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while status == Z_OK

            return status == Z_STREAM_END
        }
        return success ? output : nil
    }

    private static func isLocalOrRouterHost(_ rawHost: String) -> Bool {
        let host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .split(separator: "%").first.map(String.init) ?? ""

        if host == JioRouter.routerName || host.hasSuffix(".local") || host == "localhost" {
            return true
        }
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasPrefix("127.") || host.hasPrefix("169.254.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        // RFC 6598 CGNAT / Tailscale / NetBird tunnel range (100.64.0.0/10)
        if host.hasPrefix("100.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (64...127).contains(second) {
                return true
            }
        }
        if host == "::1" || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80:") {
            return true
        }
        return false
    }
}

private final class ExchangeState {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<RouterHttp.Response, Error>
    private let connection: NWConnection
    var buffer = Data()
    var timeoutItem: DispatchWorkItem?

    init(
        continuation: CheckedContinuation<RouterHttp.Response, Error>,
        connection: NWConnection,
        host: String
    ) {
        self.continuation = continuation
        self.connection = connection
    }

    func finish(with result: Result<RouterHttp.Response, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let item = timeoutItem
        timeoutItem = nil
        lock.unlock()

        item?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
    }
}
