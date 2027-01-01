import AVFoundation
import CallKit
import Combine
import Contacts
import Foundation
import Network

@MainActor
final class SipManager: NSObject, ObservableObject {
    static let shared = SipManager()

    @Published var account: SipAccount?
    @Published var settings: AppSettings
    @Published var recents: [CallLogEntry]
    @Published var registrationStatus: RegistrationStatus = .unregistered
    @Published var registrationMessage: String = ""
    @Published var activeCall: ActiveCallState?
    @Published var logs: [SipLogEntry] = []
    @Published var availableCodecs: [String] = []
    @Published var showConnectSheet: Bool = false
    @Published var errorMessage: String?

    private let store = AppStore.shared
    private let jioClient = JioClient()
    private let sipEngine = PJSipEngine.shared()
    private let callKit = CallKitManager()
    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "com.rashterdeep.jiocall.netmon")
    private let contactStore = CNContactStore()

    private var contactsCache: [(name: String, digits: String, raw: String)] = []
    private var lastRenewAttempt: Date = .distantPast
    private var lastNetworkStatus: NWPath.Status?
    private var callTimer: Timer?
    private var isRefreshingCredentials = false

    private override init() {
        self.account = store.loadAccount()
        self.settings = store.loadSettings()
        self.recents = store.loadRecents()
        super.init()

        sipEngine.delegate = self
        wireCallKitCallbacks()
        startNetworkMonitor()
        loadContactsIfAuthorized()

        if let account, account.enabled, account.isUsable {
            startAndRegister(account: account)
        } else {
            showConnectSheet = (account == nil)
        }
    }

    var deviceName: String {
        let trimmed = settings.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? JioClient.defaultDeviceName() : trimmed
    }

    var deviceMac: String {
        JioRouter.deviceMac(deviceName)
    }

    var sipInstanceId: String {
        JioRouter.instanceId(deviceName)
    }

    // MARK: - Setup & Registration

    func saveAndConnect(account: SipAccount) {
        self.account = account
        store.saveAccount(account)
        appendLog(.info, summary: "Saved account \(account.username) via \(account.proxy)", detail: "instance=\(sipInstanceId)")
        startAndRegister(account: account)
    }

    func disconnectAndSignOut() {
        if let call = activeCall, call.phase.isLive {
            hangup()
        }
        sipEngine.unregisterAccount()
        account = nil
        store.saveAccount(nil)
        registrationStatus = .unregistered
        registrationMessage = "Not connected"
        appendLog(.info, summary: "Signed out and cleared saved account", detail: "")
    }

    func reconnect() {
        guard let account, account.isUsable else {
            showConnectSheet = true
            return
        }
        if sipEngine.isStarted && sipEngine.hasAccount {
            registrationStatus = .registering
            registrationMessage = "Reconnecting..."
            sipEngine.notifyNetworkChanged()
            sipEngine.refreshRegistration()
        } else {
            startAndRegister(account: account)
        }
    }

    func renewJioCredentials(force: Bool = false) async {
        guard let current = account, let prov = current.provisioning else { return }
        guard !isRefreshingCredentials else { return }
        if !force && Date().timeIntervalSince(lastRenewAttempt) < 20 { return }
        isRefreshingCredentials = true
        lastRenewAttempt = Date()
        defer { isRefreshingCredentials = false }

        appendLog(.info, summary: "Renewing Jio credentials (\(prov.mode.rawValue))...", detail: "router=\(prov.router)")
        do {
            let (router, creds) = try await jioClient.renewCredentialsAtAnyHost(
                preferredHost: prov.router,
                deviceName: deviceName,
                mode: prov.mode
            )
            var updated = JioRouter.applyCredentials(creds, router: router, to: current)
            updated.provisioning?.router = router
            updated.provisioning?.expiresAt = creds.validitySeconds.map { Date().timeIntervalSince1970 + $0 }
            self.account = updated
            store.saveAccount(updated)
            appendLog(.info, summary: "Credentials renewed from \(router)", detail: "user=\(updated.username)")
            startAndRegister(account: updated)
        } catch {
            registrationMessage = error.localizedDescription
            appendLog(.info, summary: "Credential renewal failed", detail: error.localizedDescription)
        }
    }

    func updateSettings(_ updated: AppSettings) {
        let oldCodecs = settings.audioCodecs
        let oldDevice = settings.deviceName
        settings = updated
        store.saveSettings(updated)
        if oldCodecs != updated.audioCodecs {
            sipEngine.updateCodecPriorities(updated.codecList)
            availableCodecs = sipEngine.availableAudioCodecs()
        }
        if oldDevice != updated.deviceName, let account {
            startAndRegister(account: account)
        }
    }

    func startAndRegister(account: SipAccount) {
        registrationStatus = .registering
        registrationMessage = "Starting SIP engine..."

        do {
            try sipEngine.start(
                withUserAgent: settings.userAgent,
                preferredCodecs: settings.codecList,
                echoCancellation: settings.echoCancellation
            )
            availableCodecs = sipEngine.availableAudioCodecs()
        } catch {
            registrationStatus = .failed
            registrationMessage = error.localizedDescription
            appendLog(.info, summary: "Engine start failed", detail: error.localizedDescription)
            return
        }

        let params = PJSipAccountParams()
        let baseUri = account.sipUri
        params.idUri = account.displayName.isEmpty ? "<\(baseUri)>" : "\"\(account.displayName)\" <\(baseUri)>"

        let (sHost, sPort) = PhoneUtils.splitHostPort(account.server, defaultPort: account.transport.defaultPort)
        let regHost = (sPort > 0 && sPort != account.transport.defaultPort) ? "\(sHost):\(sPort)" : sHost
        params.registrarUri = "sip:\(regHost)\(account.transport.uriSuffix)"

        let (pHost, pPort) = account.signallingTarget
        params.proxyUri = pHost.isEmpty ? "" : "sip:\(pHost):\(pPort)\(account.transport.uriSuffix);lr"
        params.username = account.authUser
        params.password = account.password
        params.realm = "*"
        params.instanceId = sipInstanceId
        params.userAgent = settings.userAgent
        params.transport = account.transport.rawValue
        params.registerRefreshSec = account.registerRefresh
        params.keepAliveSec = account.keepAlive
        params.isJio = account.isJio
        params.hideCallerId = account.hideCallerId

        do {
            try sipEngine.registerAccount(params)
            registrationMessage = "Connecting to \(pHost)..."
        } catch {
            registrationStatus = .failed
            registrationMessage = error.localizedDescription
            appendLog(.info, summary: "REGISTER failed", detail: error.localizedDescription)
        }
    }

    // MARK: - Calling

    func dial(_ rawNumber: String) {
        let cleaned = PhoneUtils.normalizeDigits(rawNumber)
        guard !cleaned.isEmpty else { return }
        guard let account, account.isUsable else {
            errorMessage = "Connect your JioFiber / AirFiber router first."
            showConnectSheet = true
            return
        }
        guard activeCall == nil || activeCall?.phase.isLive == false else {
            errorMessage = "A call is already in progress."
            return
        }

        let displayName = lookupContactName(for: cleaned)
        let targetUri = account.dialUri(for: cleaned)
        let callUUID = UUID()

        var call = ActiveCallState(
            id: callUUID,
            pjsipCallId: -1,
            remoteNumber: cleaned,
            remoteName: displayName,
            outgoing: true,
            phase: .calling,
            startedAt: Date(),
            speaker: settings.speakerByDefault,
            statusText: "Calling..."
        )
        activeCall = call

        // Ensure microphone permission & audio session before INVITE.
        requestMicrophonePermission { [weak self] granted in
            guard let self else { return }
            guard granted else {
                self.finishActiveCall(reason: "Microphone permission denied", missed: false)
                return
            }

            if self.settings.useCallKit {
                self.callKit.startOutgoingCall(uuid: callUUID, handle: cleaned, displayName: displayName)
            }
            self.callKit.configureAudioSession(speaker: self.settings.speakerByDefault)
            self.sipEngine.activateSoundDevice()

            do {
                let pjId = try self.sipEngine.makeCall(
                    toUri: targetUri,
                    isJio: account.isJio,
                    preferredUri: "<\(account.sipUri)>",
                    hideCallerId: account.hideCallerId
                )
                call.pjsipCallId = pjId.int32Value
                self.activeCall = call
            } catch {
                self.finishActiveCall(reason: error.localizedDescription, missed: false)
            }
        }
    }

    func answer() {
        guard var call = activeCall, call.phase == .incoming, call.pjsipCallId >= 0 else { return }
        requestMicrophonePermission { [weak self] granted in
            guard let self else { return }
            guard granted else {
                self.hangup(statusCode: 486)
                return
            }
            self.callKit.configureAudioSession(speaker: self.settings.speakerByDefault)
            self.sipEngine.activateSoundDevice()
            _ = self.sipEngine.answerCall(call.pjsipCallId)
            call.phase = .confirmed
            call.connectedAt = Date()
            call.statusText = "Connected"
            self.activeCall = call
            self.startCallTimer()
        }
    }

    func hangup(statusCode: Int = 0) {
        guard let call = activeCall else { return }
        if call.pjsipCallId >= 0 {
            let code = statusCode > 0 ? statusCode : (call.phase == .incoming ? 486 : 0)
            _ = sipEngine.hangupCall(call.pjsipCallId, statusCode: code)
        }
        let missed = !call.outgoing && call.connectedAt == nil
        finishActiveCall(reason: call.phase == .incoming ? "Declined" : "Call ended", missed: missed)
    }

    func toggleMute() {
        guard var call = activeCall, call.pjsipCallId >= 0 else { return }
        call.muted.toggle()
        sipEngine.setMicrophoneMuted(call.muted, forCall: call.pjsipCallId)
        activeCall = call
    }

    func toggleSpeaker() {
        guard var call = activeCall else { return }
        call.speaker.toggle()
        callKit.configureAudioSession(speaker: call.speaker)
        activeCall = call
    }

    func toggleHold() {
        guard var call = activeCall, call.pjsipCallId >= 0, call.phase == .confirmed else { return }
        call.onHold.toggle()
        _ = sipEngine.setCall(call.pjsipCallId, onHold: call.onHold)
        call.statusText = call.onHold ? "On hold" : "Connected"
        activeCall = call
    }

    func sendDtmf(_ digit: String) {
        guard let call = activeCall, call.pjsipCallId >= 0, call.phase == .confirmed else { return }
        _ = sipEngine.sendDtmf(digit, forCall: call.pjsipCallId)
    }

    // MARK: - Recents & Contacts

    func deleteRecents(at offsets: IndexSet) {
        recents.remove(atOffsets: offsets)
        store.saveRecents(recents)
    }

    func clearRecents() {
        recents.removeAll()
        store.saveRecents(recents)
    }

    func matchingContacts(for query: String) -> [(name: String, digits: String, raw: String)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        return Array(contactsCache.filter {
            PhoneUtils.matchesDigits($0.digits, query: trimmed) ||
                $0.name.localizedCaseInsensitiveContains(trimmed)
        }.prefix(5))
    }

    func requestContactsAccess() {
        contactStore.requestAccess(for: .contacts) { [weak self] granted, _ in
            if granted {
                DispatchQueue.main.async {
                    self?.loadContactsIfAuthorized()
                }
            }
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    // MARK: - Private helpers

    private func loadContactsIfAuthorized() {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let keys: [CNKeyDescriptor] = [
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor,
            ]
            var loaded: [(name: String, digits: String, raw: String)] = []
            let request = CNContactFetchRequest(keysToFetch: keys)
            try? self.contactStore.enumerateContacts(with: request) { contact, _ in
                let fullName = "\(contact.givenName) \(contact.familyName)".trimmingCharacters(in: .whitespacesAndNewlines)
                guard !fullName.isEmpty else { return }
                for phone in contact.phoneNumbers {
                    let raw = phone.value.stringValue
                    let digits = raw.filter(\.isNumber)
                    if !digits.isEmpty {
                        loaded.append((name: fullName, digits: digits, raw: raw))
                    }
                }
            }
            DispatchQueue.main.async {
                self.contactsCache = loaded
            }
        }
    }

    private func lookupContactName(for number: String) -> String {
        let digits = number.filter(\.isNumber)
        guard !digits.isEmpty else { return "" }
        let tail = String(digits.suffix(10))
        return contactsCache.first { $0.digits.hasSuffix(tail) }?.name ?? ""
    }

    private func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }

    private func wireCallKitCallbacks() {
        callKit.onAnswer = { [weak self] _ in
            Task { @MainActor in
                self?.answer()
            }
        }
        callKit.onEnd = { [weak self] _ in
            Task { @MainActor in
                self?.hangup()
            }
        }
        callKit.onMute = { [weak self] _, muted in
            Task { @MainActor in
                guard let self, var call = self.activeCall, call.pjsipCallId >= 0 else { return }
                call.muted = muted
                self.sipEngine.setMicrophoneMuted(muted, forCall: call.pjsipCallId)
                self.activeCall = call
            }
        }
        callKit.onHold = { [weak self] _, onHold in
            Task { @MainActor in
                guard let self, var call = self.activeCall, call.pjsipCallId >= 0 else { return }
                call.onHold = onHold
                _ = self.sipEngine.setCall(call.pjsipCallId, onHold: onHold)
                call.statusText = onHold ? "On hold" : "Connected"
                self.activeCall = call
            }
        }
        callKit.onDtmf = { [weak self] _, digits in
            Task { @MainActor in
                self?.sendDtmf(digits)
            }
        }
        callKit.onAudioActivated = { [weak self] in
            self?.sipEngine.activateSoundDevice()
        }
        callKit.onAudioDeactivated = { [weak self] in
            self?.sipEngine.deactivateSoundDevice()
        }
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let changed = self.lastNetworkStatus != nil && self.lastNetworkStatus != path.status
                self.lastNetworkStatus = path.status
                if changed && path.status == .satisfied, let account = self.account, account.enabled {
                    self.appendLog(.info, summary: "Network changed; refreshing SIP transport", detail: "")
                    self.sipEngine.notifyNetworkChanged()
                    if self.registrationStatus != .registered {
                        self.sipEngine.refreshRegistration()
                    }
                }
            }
        }
        pathMonitor.start(queue: pathQueue)
    }

    private func finishActiveCall(reason: String, missed: Bool) {
        stopCallTimer()
        guard let call = activeCall else { return }

        let duration = call.connectedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
        let entry = CallLogEntry(
            number: call.remoteNumber,
            name: call.remoteName,
            outgoing: call.outgoing,
            missed: missed,
            startedAt: call.startedAt,
            durationSeconds: duration
        )
        recents.insert(entry, at: 0)
        store.saveRecents(recents)

        if settings.useCallKit {
            callKit.reportCallEnded(uuid: call.id, reason: missed ? .unanswered : .remoteEnded)
        }
        sipEngine.deactivateSoundDevice()
        callKit.deactivateAudioSession()

        var ended = call
        ended.phase = .ended(reason: reason)
        ended.statusText = reason
        activeCall = ended

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.activeCall?.id == call.id {
                self?.activeCall = nil
            }
        }
    }

    private func startCallTimer() {
        stopCallTimer()
        callTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, var call = self.activeCall, call.phase == .confirmed, let start = call.connectedAt else { return }
                let secs = Int(Date().timeIntervalSince(start))
                if !call.onHold {
                    call.statusText = PhoneUtils.formatDuration(secs)
                    self.activeCall = call
                }
            }
        }
    }

    private func stopCallTimer() {
        callTimer?.invalidate()
        callTimer = nil
    }

    func appendLog(_ direction: SipLogEntry.Direction, summary: String, detail: String) {
        logs.insert(SipLogEntry(direction: direction, summary: summary, detail: detail), at: 0)
        if logs.count > 250 {
            logs.removeLast(logs.count - 250)
        }
    }
}

// MARK: - PJSipEngineDelegate

extension SipManager: PJSipEngineDelegate {
    nonisolated func sipEngineDidChangeRegistrationState(
        _ state: PJSipEngineRegState,
        statusCode: Int,
        reason: String
    ) {
        Task { @MainActor in
            switch state {
            case .unregistered:
                registrationStatus = .unregistered
                registrationMessage = reason.isEmpty ? "Offline" : reason
            case .registering:
                registrationStatus = .registering
                registrationMessage = "Registering..."
            case .registered:
                registrationStatus = .registered
                registrationMessage = account?.username ?? "Connected"
            case .failed:
                registrationStatus = .failed
                registrationMessage = statusCode > 0 ? "\(statusCode) \(reason)" : reason
                if (statusCode == 401 || statusCode == 403),
                   settings.autoRefreshRouter,
                   account?.provisioning?.mode == .temporary {
                    await renewJioCredentials(force: false)
                }
            }
        }
    }

    nonisolated func sipEngineDidReceiveIncomingCall(withId callId: Int32, remoteUri: String) {
        Task { @MainActor in
            if activeCall?.phase.isLive == true {
                _ = sipEngine.hangupCall(callId, statusCode: 486)
                return
            }
            let number = PhoneUtils.extractNumber(fromSipUri: remoteUri)
            let uriName = PhoneUtils.extractDisplayName(fromSipUri: remoteUri)
            let contactName = lookupContactName(for: number)
            let displayName = contactName.isEmpty ? uriName : contactName

            let uuid = UUID()
            activeCall = ActiveCallState(
                id: uuid,
                pjsipCallId: callId,
                remoteNumber: number.isEmpty ? "Unknown" : number,
                remoteName: displayName,
                outgoing: false,
                phase: .incoming,
                startedAt: Date(),
                statusText: "Incoming call..."
            )
            if settings.useCallKit {
                callKit.reportIncomingCall(uuid: uuid, handle: number.isEmpty ? "Unknown" : number, displayName: displayName)
            }
        }
    }

    nonisolated func sipEngineDidChangeCallState(
        _ callId: Int32,
        state: PJSipEngineCallState,
        statusCode: Int,
        reason: String,
        codecName: String
    ) {
        Task { @MainActor in
            guard var call = activeCall, call.pjsipCallId == callId || call.pjsipCallId < 0 else { return }
            call.pjsipCallId = callId
            if !codecName.isEmpty { call.codec = codecName }

            switch state {
            case .calling:
                call.phase = .calling
                call.statusText = "Calling..."
                activeCall = call
            case .early:
                call.phase = .early
                call.statusText = "Ringing..."
                if call.outgoing && settings.useCallKit {
                    callKit.reportOutgoingConnecting(uuid: call.id)
                }
                activeCall = call
            case .connecting:
                call.statusText = "Connecting..."
                activeCall = call
            case .confirmed:
                let wasConfirmed = call.phase == .confirmed
                call.phase = .confirmed
                if call.connectedAt == nil {
                    call.connectedAt = Date()
                    if call.outgoing && settings.useCallKit {
                        callKit.reportOutgoingConnected(uuid: call.id)
                    }
                    startCallTimer()
                }
                if !wasConfirmed {
                    call.statusText = "Connected"
                }
                activeCall = call
            case .disconnected:
                let missed = !call.outgoing && call.connectedAt == nil
                let text = statusCode >= 400 ? "\(statusCode) \(reason)" : (reason.isEmpty ? "Call ended" : reason)
                finishActiveCall(reason: text, missed: missed)
            default:
                break
            }
        }
    }

    nonisolated func sipEngineDidLogMessage(_ direction: String, summary: String, detail: String) {
        Task { @MainActor in
            let dir: SipLogEntry.Direction
            switch direction {
            case "TX": dir = .tx
            case "RX": dir = .rx
            default: dir = .info
            }
            appendLog(dir, summary: summary, detail: detail)
        }
    }
}
