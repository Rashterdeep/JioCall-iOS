import Foundation

/// Pure JioFiber / JioAirFiber provisioning logic ported from ap415274-cmyk/JioCall.
enum JioRouter {
    static let routerName = "jiofiber.local.html"
    static let fallbackIPs = ["192.168.29.1", "192.168.31.1"]

    static let accountPort = 8080
    static let provisioningPort = 8443
    static let sipPort = 5068

    /// pjproject's unsigned 32-bit string hash: `hash = hash * 33 + byte`.
    static func deviceHash(_ name: String) -> UInt32 {
        var hash: UInt32 = 0
        for byte in name.utf8 {
            hash = hash &* 33 &+ UInt32(byte)
        }
        return hash
    }

    /// Virtual MAC derived from the device name hash (little-endian bytes, lowercase hex).
    static func deviceMac(_ name: String) -> String {
        let hash = deviceHash(name)
        let b0 = hash & 0xFF
        let b1 = (hash >> 8) & 0xFF
        let b2 = (hash >> 16) & 0xFF
        let b3 = (hash >> 24) & 0xFF
        return String(format: "00:00:%02x:%02x:%02x:%02x", b0, b1, b2, b3)
    }

    /// Deterministic `+sip.instance` value expected by Jio ONTs (uppercase hex, NO `urn:uuid:` prefix).
    static func instanceId(_ name: String) -> String {
        let hash = deviceHash(name)
        let b0 = hash & 0xFF
        let b1 = (hash >> 8) & 0xFF
        let b2 = (hash >> 16) & 0xFF
        let b3 = (hash >> 24) & 0xFF
        let tail = String(format: "%02X%02X%02X%02X", b0, b1, b2, b3)
        return "00000000-0000-1000-8000-0000\(tail)"
    }

    /// Exact query parameter list and order required by the Jio ONT provisioning service (:8443).
    static func credentialsQuery(name: String, mode: JioMode, register: Bool) -> [(String, String)] {
        var query: [(String, String)] = [
            ("terminal_sw_version", "RCSAndrd"),
            ("terminal_vendor", name),
            ("terminal_model", name),
            ("SMS_port", "0"),
            ("act_type", "volatile"),
            ("IMSI", ""),
            ("msisdn", ""),
            ("IMEI", ""),
            ("vers", "0"),
            ("token", ""),
            ("rcs_state", "0"),
            ("rcs_version", "5.1B"),
            ("rcs_profile", "joyn_blackbird"),
            ("client_vendor", "JUIC"),
            ("default_sms_app", "2"),
            ("default_vvm_app", "0"),
            ("device_type", "vvm"),
            ("client_version", "JSEAndrd-1.0"),
            ("mac_address", deviceMac(name)),
            ("alias", name),
            ("nwk_intf", mode.wireValue),
        ]
        if register {
            query.append(("op_type", "add"))
        }
        return query
    }

    struct RouterAccount: Equatable {
        let msisdn: String
        let imsi: String
        let mode: String
        let serialNumber: String
        let macAddress: String
        let services: [String]
    }

    struct Credentials: Equatable {
        let username: String
        let password: String
        let homeDomain: String
        let realm: String
        let validitySeconds: TimeInterval?
    }

    static func parseRouterAccount(json: String) -> RouterAccount? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        func text(_ key: String) -> String {
            if let str = object[key] as? String {
                return str.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let num = object[key] as? NSNumber {
                return num.stringValue
            }
            return ""
        }

        let msisdn = text("msisdn")
        guard !msisdn.isEmpty else { return nil }

        let serviceFlags: [(String, String)] = [
            ("VoiceMailSupport", "Voice mail"),
            ("CentralizedCallWaiting", "Call waiting"),
            ("CentralizedCallBlocking", "Call blocking"),
            ("JTCAutoWhitelist", "Auto whitelist"),
        ]
        let services = serviceFlags.compactMap { key, label in
            text(key).caseInsensitiveCompare("true") == .orderedSame ? label : nil
        }

        return RouterAccount(
            msisdn: msisdn,
            imsi: text("imsi"),
            mode: text("mode"),
            serialNumber: text("SerialNumber"),
            macAddress: text("mac_address"),
            services: services
        )
    }

    static func parseCredentials(xml: String) throws -> Credentials {
        guard let data = xml.data(using: .utf8) else {
            throw JioError(message: "Router response is not valid UTF-8 XML.")
        }
        let delegate = ParmXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "invalid XML"
            throw JioError(message: "Router response is not valid XML: \(reason)")
        }

        let username = delegate.values["username"] ?? ""
        let password = delegate.values["userpwd"] ?? ""
        let homeDomain = delegate.values["home_network_domain_name"] ?? ""
        let realm = delegate.values["realm"] ?? ""
        let validity: TimeInterval?
        if let raw = delegate.values["validity"], let parsed = TimeInterval(raw), parsed > 0 {
            validity = parsed
        } else {
            validity = nil
        }

        guard !username.isEmpty, !password.isEmpty, !homeDomain.isEmpty else {
            throw JioError(message: "Router response did not include SIP user, password, or server.")
        }

        return Credentials(
            username: username,
            password: password,
            homeDomain: homeDomain,
            realm: realm,
            validitySeconds: validity
        )
    }

    static func applyCredentials(_ credentials: Credentials, router: String, to base: SipAccount) -> SipAccount {
        let proxy = "\(router):\(sipPort)"
        var user = credentials.username.trimmingCharacters(in: .whitespacesAndNewlines)
        while user.hasPrefix("+") {
            user.removeFirst()
        }
        var updated = base
        updated.server = credentials.homeDomain
        updated.proxy = proxy
        updated.domain = proxy
        updated.username = "+\(user)"
        updated.authId = user
        updated.password = credentials.password
        updated.transport = .tls
        updated.registerRefresh = min(max(updated.registerRefresh, 60), 300)
        return updated
    }

    static func makeAccount(
        router: String,
        mode: JioMode,
        credentials: Credentials,
        routerAccount: RouterAccount?
    ) -> SipAccount {
        let base = SipAccount(
            label: routerAccount?.mode.isEmpty == false ? "Jio \(routerAccount!.mode)" : "JioFiber",
            registerRefresh: 300,
            keepAlive: 15,
            enabled: true
        )
        var account = applyCredentials(credentials, router: router, to: base)
        let expiresAt = credentials.validitySeconds.map { Date().timeIntervalSince1970 + $0 }
        account.provisioning = ProvisioningInfo(
            router: router,
            mode: mode,
            autoRefresh: mode == .temporary,
            expiresAt: expiresAt,
            msisdn: routerAccount?.msisdn ?? "",
            routerMode: routerAccount?.mode ?? "",
            services: routerAccount?.services ?? []
        )
        return account
    }

    /// Form percent-encoding keeping RFC 3986 unreserved chars (`A-Za-z0-9-._~`).
    static func percentEncode(_ value: String) -> String {
        var result = ""
        for byte in value.utf8 {
            if (byte >= 0x41 && byte <= 0x5A) || // A-Z
               (byte >= 0x61 && byte <= 0x7A) || // a-z
               (byte >= 0x30 && byte <= 0x39) || // 0-9
               byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E {
                result.append(Character(UnicodeScalar(byte)))
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    static func encodedQuery(_ query: [(String, String)]) -> String {
        query.map { "\($0.0)=\(percentEncode($0.1))" }.joined(separator: "&")
    }

    static func urlHost(_ host: String) -> String {
        if host.contains(":") && !host.hasPrefix("[") {
            return "[\(host)]"
        }
        return host
    }
}

private final class ParmXMLParserDelegate: NSObject, XMLParserDelegate {
    var values: [String: String] = [:]

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName.caseInsensitiveCompare("parm") == .orderedSame else { return }
        var name: String?
        var value: String?
        for (k, v) in attributeDict {
            if k.caseInsensitiveCompare("name") == .orderedSame {
                name = v.lowercased()
            } else if k.caseInsensitiveCompare("value") == .orderedSame {
                value = v.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let name, let value {
            values[name] = value
        }
    }
}

struct JioError: LocalizedError {
    let message: String
    let status: Int

    init(message: String, status: Int = 0) {
        self.message = message
        self.status = status
    }

    var errorDescription: String? { message }
}
