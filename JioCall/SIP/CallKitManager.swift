import AVFoundation
import CallKit
import Foundation

final class CallKitManager: NSObject, CXProviderDelegate {
    private let provider: CXProvider
    private let controller = CXCallController()
    private var activeCallUUID: UUID?

    var onAnswer: ((UUID) -> Void)?
    var onEnd: ((UUID) -> Void)?
    var onMute: ((UUID, Bool) -> Void)?
    var onHold: ((UUID, Bool) -> Void)?
    var onDtmf: ((UUID, String) -> Void)?
    var onAudioActivated: (() -> Void)?
    var onAudioDeactivated: (() -> Void)?

    override init() {
        let config = CXProviderConfiguration(localizedName: "JioCall")
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber, .generic]
        config.includesCallsInRecents = true
        self.provider = CXProvider(configuration: config)
        super.init()
        self.provider.setDelegate(self, queue: .main)
    }

    func reportIncomingCall(uuid: UUID, handle: String, displayName: String, completion: ((Error?) -> Void)? = nil) {
        activeCallUUID = uuid
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .phoneNumber, value: handle)
        update.localizedCallerName = displayName.isEmpty ? handle : displayName
        update.hasVideo = false
        provider.reportNewIncomingCall(with: uuid, update: update) { error in
            completion?(error)
        }
    }

    func startOutgoingCall(uuid: UUID, handle: String, displayName: String) {
        activeCallUUID = uuid
        let cxHandle = CXHandle(type: .phoneNumber, value: handle)
        let start = CXStartCallAction(call: uuid, handle: cxHandle)
        start.isVideo = false
        start.contactIdentifier = displayName
        let transaction = CXTransaction(action: start)
        controller.request(transaction) { _ in }
    }

    func reportOutgoingConnecting(uuid: UUID) {
        provider.reportOutgoingCall(with: uuid, startedConnectingAt: Date())
    }

    func reportOutgoingConnected(uuid: UUID) {
        provider.reportOutgoingCall(with: uuid, connectedAt: Date())
    }

    func reportCallEnded(uuid: UUID, reason: CXCallEndedReason = .remoteEnded) {
        if activeCallUUID == uuid {
            activeCallUUID = nil
        }
        provider.reportCall(with: uuid, endedAt: Date(), reason: reason)
    }

    func endCall(uuid: UUID) {
        let action = CXEndCallAction(call: uuid)
        controller.request(CXTransaction(action: action)) { _ in }
    }

    func configureAudioSession(speaker: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            let options: AVAudioSession.CategoryOptions = speaker
                ? [.allowBluetooth, .defaultToSpeaker]
                : [.allowBluetooth]
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
            try session.setActive(true)
            try session.overrideOutputAudioPort(speaker ? .speaker : .none)
        } catch {
            NSLog("[JioCall] AVAudioSession error: %@", error.localizedDescription)
        }
    }

    func deactivateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - CXProviderDelegate

    func providerDidReset(_ provider: CXProvider) {
        if let uuid = activeCallUUID {
            activeCallUUID = nil
            onEnd?(uuid)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        configureAudioSession(speaker: false)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        configureAudioSession(speaker: false)
        onAnswer?(action.callUUID)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        onEnd?(action.callUUID)
        if activeCallUUID == action.callUUID {
            activeCallUUID = nil
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        onMute?(action.callUUID, action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        onHold?(action.callUUID, action.isOnHold)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        onDtmf?(action.callUUID, action.digits)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        onAudioActivated?()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        onAudioDeactivated?()
    }
}
