import Foundation
import UIKit

enum CredentialsAnswer {
    case credentials(JioRouter.Credentials)
    case refused(status: Int, detail: String)
}

struct OtpSession {
    let sentTo: String?
    let cookie: String
}

/// High-level client for discovering JioFiber / JioAirFiber routers and obtaining SIP credentials.
final class JioClient {
    static func defaultDeviceName() -> String {
        let raw = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty { return raw }
        return "iPhone"
    }

    func candidates() -> [String] {
        var list: [String] = []
        list.append(contentsOf: JioRouter.fallbackIPs)
        list.append(JioRouter.routerName)
        return Array(NSOrderedSet(array: list)) as? [String] ?? list
    }

    func discover() async -> (router: String, account: JioRouter.RouterAccount)? {
        for host in candidates() {
            if let account = try? await requestAccount(host: host, retryFailures: false, timeoutSeconds: 4) {
                return (resolveNumericHost(host), account)
            }
        }
        return nil
    }

    func requestAccount(
        host: String,
        retryFailures: Bool = true,
        timeoutSeconds: TimeInterval = 8
    ) async throws -> JioRouter.RouterAccount {
        let target = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            throw JioError(message: "Enter the router's IP address (usually 192.168.29.1).")
        }

        var response: RouterHttp.Response?
        var lastError: Error?

        let attempts = retryFailures ? 3 : 1
        for attempt in 0..<attempts {
            do {
                let answer = try await RouterHttp.getAccount(
                    host: target,
                    port: JioRouter.accountPort,
                    timeoutSeconds: timeoutSeconds
                )
                response = answer
                if !(500...599).contains(answer.status) || attempt == attempts - 1 {
                    break
                }
            } catch {
                lastError = error
                if !retryFailures || attempt == attempts - 1 {
                    throw error
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(250 * (attempt + 1)) * 1_000_000)
        }

        guard let initial = response else {
            throw lastError ?? JioError(message: "\(target) did not respond.")
        }

        // Some ONT models return 400 to ureq-style headers; retry once with bare Host + Connection: close.
        let resolved: RouterHttp.Response
        if initial.status == 400,
           let retry = try? await RouterHttp.get(
               host: target,
               port: JioRouter.accountPort,
               path: "/request_account",
               secure: false,
               timeoutSeconds: timeoutSeconds
           ),
           retry.status != 400 {
            resolved = retry
        } else {
            resolved = initial
        }

        guard (200...299).contains(resolved.status) else {
            let hint = resolved.status == 400
                ? " Make sure your iPhone is connected to your JioFiber / JioAirFiber Wi-Fi (not mobile data or a guest network)."
                : ""
            throw JioError(
                message: "\(target) answered \(resolved.status)\(detailSuffix(resolved.body)).\(hint)",
                status: resolved.status
            )
        }

        guard let parsed = JioRouter.parseRouterAccount(json: resolved.body) else {
            throw JioError(message: "\(target) did not report an active SIP voice line.")
        }
        return parsed
    }

    func requestCredentials(host: String, deviceName: String, mode: JioMode) async throws -> CredentialsAnswer {
        let query = JioRouter.encodedQuery(JioRouter.credentialsQuery(name: deviceName, mode: mode, register: false))
        let response = try await httpsGetWithRetry(host: host, path: "/?\(query)")
        if response.status != 200 {
            return .refused(status: response.status, detail: shortDetail(response.body))
        }
        let creds = try JioRouter.parseCredentials(xml: response.body)
        return .credentials(creds)
    }

    func renewCredentials(host: String, deviceName: String, mode: JioMode) async throws -> JioRouter.Credentials {
        switch try await requestCredentials(host: host, deviceName: deviceName, mode: mode) {
        case .credentials(let creds):
            return creds
        case .refused(let status, let detail):
            if mode == .permanent {
                throw JioError(
                    message: "Router no longer has this iPhone registered (\(status)). Please connect again with OTP.",
                    status: status
                )
            }
            throw JioError(
                message: "Router refused temporary credentials (\(status))\(detailSuffix(detail)).",
                status: status
            )
        }
    }

    func renewCredentialsAtAnyHost(
        preferredHost: String,
        deviceName: String,
        mode: JioMode
    ) async throws -> (router: String, credentials: JioRouter.Credentials) {
        let preferred = preferredHost.trimmingCharacters(in: .whitespacesAndNewlines)
        var hosts: [String] = []
        if !preferred.isEmpty && preferred.caseInsensitiveCompare(JioRouter.routerName) != .orderedSame {
            hosts.append(preferred)
        }
        for fallback in JioRouter.fallbackIPs where !hosts.contains(fallback) {
            hosts.append(fallback)
        }
        if !hosts.contains(JioRouter.routerName) {
            hosts.append(JioRouter.routerName)
        }

        var firstError: Error?
        for (index, host) in hosts.enumerated() {
            do {
                let creds = try await renewCredentials(host: host, deviceName: deviceName, mode: mode)
                return (resolveNumericHost(host), creds)
            } catch let error as JioError {
                if error.status == 401 || error.status == 403 {
                    throw error
                }
                if index == 0 { firstError = error }
            } catch {
                if index == 0 { firstError = error }
            }
        }
        throw firstError ?? JioError(message: "No JioFiber / JioAirFiber router answered.")
    }

    func registerDevice(host: String, deviceName: String) async throws -> OtpSession {
        let query = JioRouter.encodedQuery(
            JioRouter.credentialsQuery(name: deviceName, mode: .permanent, register: true)
        ) + "&"
        let response = try await httpsGetWithRetry(host: host, path: "/?\(query)")
        guard response.status == 200 else {
            throw JioError(
                message: "Router could not start OTP registration (\(response.status))\(detailSuffix(response.body)).",
                status: response.status
            )
        }
        let cookie = response.header("Set-Cookie")?
            .split(separator: ";", maxSplits: 1)
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return OtpSession(sentTo: response.header("X-AMN"), cookie: cookie)
    }

    func verifyOtp(host: String, session: OtpSession, otp: String) async throws {
        let code = otp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, code.allSatisfy(\.isNumber) else {
            throw JioError(message: "Enter the numeric OTP code.")
        }
        let headers: [(String, String)] = session.cookie.isEmpty ? [] : [("Cookie", session.cookie)]
        let response = try await httpsGetWithRetry(host: host, path: "/?OTP=\(code)", headers: headers)
        guard response.status == 200 else {
            throw JioError(
                message: "Router rejected the OTP (\(response.status))\(detailSuffix(response.body)).",
                status: response.status
            )
        }
    }

    private func httpsGetWithRetry(
        host: String,
        path: String,
        headers: [(String, String)] = []
    ) async throws -> RouterHttp.Response {
        var lastResponse: RouterHttp.Response?
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                let response = try await RouterHttp.get(
                    host: host,
                    port: JioRouter.provisioningPort,
                    path: path,
                    headers: headers,
                    secure: true,
                    timeoutSeconds: 20
                )
                lastResponse = response
                if !(500...599).contains(response.status) {
                    return response
                }
            } catch {
                lastError = error
                if attempt == 2 { throw error }
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: UInt64(350 * (attempt + 1)) * 1_000_000)
            }
        }
        if let lastResponse { return lastResponse }
        throw lastError ?? JioError(message: "Router did not respond.")
    }

    private func resolveNumericHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        // Fast path if already an IPv4 literal.
        var addr4 = in_addr()
        if inet_pton(AF_INET, trimmed, &addr4) == 1 {
            return trimmed
        }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(trimmed, nil, &hints, &result) == 0, let first = result else {
            return trimmed
        }
        defer { freeaddrinfo(result) }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let sockaddr = first.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        var sinAddr = sockaddr.sin_addr
        if inet_ntop(AF_INET, &sinAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
            return String(cString: buf)
        }
        return trimmed
    }

    private func detailSuffix(_ body: String) -> String {
        let short = shortDetail(body)
        return short.isEmpty ? "" : ": \(short)"
    }

    private func shortDetail(_ body: String) -> String {
        let collapsed = body
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if collapsed.isEmpty || collapsed.count > 200 { return "" }
        return collapsed
    }
}
