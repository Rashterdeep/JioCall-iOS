import Foundation

enum SipTransport: String, Codable, CaseIterable, Identifiable {
    case udp
    case tcp
    case tls

    var id: String { rawValue }

    var label: String { rawValue.uppercased() }

    var defaultPort: Int {
        switch self {
        case .udp, .tcp: return 5060
        case .tls: return 5061
        }
    }

    var uriSuffix: String {
        switch self {
        case .udp: return ""
        case .tcp: return ";transport=tcp"
        case .tls: return ";transport=tls"
        }
    }
}

enum JioMode: String, Codable, CaseIterable, Identifiable {
    /// Issued immediately without OTP; expires periodically and can be auto-renewed.
    case temporary
    /// Requires one-time OTP registration of this device; long-lived.
    case permanent

    var id: String { rawValue }

    var wireValue: String {
        switch self {
        case .temporary: return "eth"
        case .permanent: return "wifi"
        }
    }

    var title: String {
        switch self {
        case .temporary: return "Temporary (No OTP)"
        case .permanent: return "Permanent (OTP)"
        }
    }

    var subtitle: String {
        switch self {
        case .temporary: return "Instant setup over Wi-Fi; renews automatically when expired."
        case .permanent: return "Registers this iPhone once via SMS OTP to your registered mobile."
        }
    }
}

struct ProvisioningInfo: Codable, Equatable {
    var router: String = ""
    var mode: JioMode = .temporary
    var autoRefresh: Bool = true
    var expiresAt: TimeInterval? = nil
    var msisdn: String = ""
    var routerMode: String = ""
    var services: [String] = []
}

struct SipAccount: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var label: String = "JioFiber"
    var server: String = ""
    var proxy: String = ""
    var domain: String = ""
    var username: String = ""
    var authId: String = ""
    var password: String = ""
    var displayName: String = ""
    var transport: SipTransport = .tls
    var registerRefresh: Int = 300
    var keepAlive: Int = 15
    var hideCallerId: Bool = false
    var enabled: Bool = true
    var provisioning: ProvisioningInfo? = nil

    var isJio: Bool {
        provisioning != null ||
            domain.localizedCaseInsensitiveContains("jio") ||
            server.localizedCaseInsensitiveContains("jio")
    }

    var number: String {
        let stripped = SipAccount.stripScheme(username)
        return stripped.split(separator: "@", maxSplits: 1).first.map(String.init) ?? stripped
    }

    var sipUri: String {
        let user = SipAccount.stripScheme(username)
        let host = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        if user.contains("@") || host.isEmpty {
            return "sip:\(user)"
        }
        return "sip:\(user)@\(host)"
    }

    var authUser: String {
        let trimmed = authId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        var user = number
        if user.hasPrefix("+") { user.removeFirst() }
        return user
    }

    var isUsable: Bool {
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (!server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
             !domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var title: String {
        for candidate in [label, displayName, username, server] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "JioFiber"
    }

    var dialHost: String {
        let trimmed = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let user = SipAccount.stripScheme(username)
        if user.contains("@") {
            return String(user.split(separator: "@", maxSplits: 1)[1])
        }
        return server.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func dialUri(for number: String) -> String {
        let base = number.contains("@") ? "sip:\(number)" : "sip:\(number)@\(dialHost)"
        if base.localizedCaseInsensitiveContains("transport=") {
            return "<\(base)>"
        }
        return "<\(base)\(transport.uriSuffix)>"
    }

    var signallingTarget: (host: String, port: Int) {
        let firstProxy = proxy
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .first
        let target = firstProxy ?? (server.isEmpty ? domain : server)
        return PhoneUtils.splitHostPort(target, defaultPort: transport.defaultPort)
    }

    private static func stripScheme(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("sips:") {
            return String(trimmed.dropFirst(5))
        }
        if lower.hasPrefix("sip:") {
            return String(trimmed.dropFirst(4))
        }
        return trimmed
    }
}

enum RegistrationStatus: String, Equatable {
    case disabled
    case unregistered
    case registering
    case registered
    case failed

    var label: String {
        switch self {
        case .disabled: return "Disabled"
        case .unregistered: return "Offline"
        case .registering: return "Connecting..."
        case .registered: return "Connected"
        case .failed: return "Failed"
        }
    }
}

enum ActiveCallPhase: Equatable {
    case idle
    case incoming
    case calling
    case early
    case confirmed
    case ended(reason: String)

    var isLive: Bool {
        switch self {
        case .incoming, .calling, .early, .confirmed: return true
        case .idle, .ended: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return ""
        case .incoming: return "Incoming call..."
        case .calling: return "Calling..."
        case .early: return "Ringing..."
        case .confirmed: return "Connected"
        case .ended(let reason): return reason.isEmpty ? "Call ended" : reason
        }
    }
}

struct ActiveCallState: Identifiable, Equatable {
    var id: UUID = UUID()
    var pjsipCallId: Int32 = -1
    var remoteNumber: String = ""
    var remoteName: String = ""
    var outgoing: Bool = true
    var phase: ActiveCallPhase = .idle
    var startedAt: Date = Date()
    var connectedAt: Date? = nil
    var muted: Bool = false
    var speaker: Bool = false
    var onHold: Bool = false
    var codec: String = ""
    var statusText: String = ""
}

struct CallLogEntry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var number: String
    var name: String = ""
    var outgoing: Bool
    var missed: Bool
    var startedAt: Date = Date()
    var durationSeconds: Int = 0

    var displayTitle: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedName.isEmpty ? number : trimmedName
    }

    var formattedDuration: String {
        if durationSeconds <= 0 { return missed ? "Missed" : "0s" }
        let mins = durationSeconds / 60
        let secs = durationSeconds % 60
        return mins > 0 ? "\(mins)m \(secs)s" : "\(secs)s"
    }

    var dayBucket: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(startedAt) { return "Today" }
        if calendar.isDateInYesterday(startedAt) { return "Yesterday" }
        return "Earlier"
    }
}

struct AppSettings: Codable, Equatable {
    var deviceName: String = ""
    var userAgent: String = "JUICEJFV-1.3.32"
    var audioCodecs: String = "AMR-WB/16000/1 AMR/8000/1 PCMA/8000/1 PCMU/8000/1"
    var speakerByDefault: Bool = false
    var echoCancellation: Bool = true
    var autoRefreshRouter: Bool = true
    var useCallKit: Bool = true
    var customDialPlan: String = ""

    var codecList: [String] {
        audioCodecs
            .components(separatedBy: CharacterSet(charactersIn: ", \t\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
    }
}

struct SipLogEntry: Identifiable, Equatable {
    enum Direction: String {
        case tx = "TX"
        case rx = "RX"
        case info = "SYS"
    }

    let id: UUID = UUID()
    let timestamp: Date = Date()
    let direction: Direction
    let summary: String
    let detail: String
}

// MARK: - Swift compatibility helper
private let null: ProvisioningInfo? = nil
