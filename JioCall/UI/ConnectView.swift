import SwiftUI

struct ConnectView: View {
    @EnvironmentObject private var sip: SipManager
    @Environment(\.dismiss) private var dismiss

    @State private var routerHost: String = "192.168.29.1"
    @State private var deviceName: String = ""
    @State private var selectedMode: JioMode = .temporary
    @State private var routerAccount: JioRouter.RouterAccount?
    @State private var otpSession: OtpSession?
    @State private var otpCode: String = ""
    @State private var isBusy: Bool = false
    @State private var statusText: String = "Connect your iPhone to your JioFiber / JioAirFiber Wi-Fi, then tap Discover Router."
    @State private var errorText: String?

    private let client = JioClient()

    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi.router.fill")
                            .font(.title2)
                            .foregroundColor(.accentColor)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("JioFiber / JioAirFiber")
                                .font(.headline)
                            Text(statusText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)

                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section("Router") {
                    TextField("Router IP (e.g. 192.168.29.1)", text: $routerHost)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    Button {
                        Task { await discoverRouter() }
                    } label: {
                        HStack {
                            Label("Auto-Discover Router", systemImage: "magnifyingglass")
                            Spacer()
                            if isBusy && routerAccount == nil {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isBusy)

                    if let info = routerAccount {
                        LabeledContent("Voice Number", value: info.msisdn)
                        if !info.mode.isEmpty {
                            LabeledContent("Router Mode", value: info.mode)
                        }
                        if !info.services.isEmpty {
                            LabeledContent("Services", value: info.services.joined(separator: ", "))
                        }
                    }
                }

                Section("Device Identity") {
                    TextField("Device Name", text: $deviceName)
                        .disableAutocorrection(true)
                    LabeledContent("Virtual MAC", value: JioRouter.deviceMac(effectiveDeviceName))
                        .font(.caption)
                    LabeledContent("SIP Instance", value: JioRouter.instanceId(effectiveDeviceName))
                        .font(.caption2)
                }

                Section("Connection Mode") {
                    Picker("Mode", selection: $selectedMode) {
                        ForEach(JioMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(otpSession != nil)

                    Text(selectedMode.subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if let session = otpSession {
                    Section("Verify OTP") {
                        if let sentTo = session.sentTo, !sentTo.isEmpty {
                            Text("OTP sent to \(sentTo)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        TextField("Enter OTP digits", text: $otpCode)
                            .keyboardType(.numberPad)

                        Button {
                            Task { await verifyOtpAndFinish(session: session) }
                        } label: {
                            HStack {
                                Spacer()
                                if isBusy { ProgressView() }
                                else { Text("Verify & Connect").fontWeight(.semibold) }
                                Spacer()
                            }
                        }
                        .disabled(isBusy || otpCode.trimmingCharacters(in: .whitespaces).isEmpty)

                        Button("Cancel OTP", role: .destructive) {
                            otpSession = nil
                            otpCode = ""
                        }
                    }
                } else {
                    Section {
                        Button {
                            Task { await connect() }
                        } label: {
                            HStack {
                                Spacer()
                                if isBusy { ProgressView() }
                                else {
                                    Text(selectedMode == .temporary ? "Connect Now" : "Send OTP & Register")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                        }
                        .disabled(isBusy || routerHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationTitle("Setup Jio Voice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                if deviceName.isEmpty {
                    deviceName = sip.deviceName
                }
                if let savedRouter = sip.account?.provisioning?.router, !savedRouter.isEmpty {
                    routerHost = savedRouter
                }
            }
        }
    }

    private var effectiveDeviceName: String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sip.deviceName : trimmed
    }

    private func discoverRouter() async {
        isBusy = true
        errorText = nil
        statusText = "Searching for Jio router on your Wi-Fi..."
        defer { isBusy = false }

        if let found = await client.discover() {
            routerHost = found.router
            routerAccount = found.account
            statusText = "Found voice line \(found.account.msisdn) at \(found.router)."
        } else {
            errorText = "No JioFiber / AirFiber router answered. Ensure you are on Jio Wi-Fi and Local Network permission is allowed in iOS Settings."
            statusText = "Discovery failed."
        }
    }

    private func connect() async {
        isBusy = true
        errorText = nil
        defer { isBusy = false }

        let host = routerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = effectiveDeviceName

        if name != sip.settings.deviceName {
            var updatedSettings = sip.settings
            updatedSettings.deviceName = name
            sip.updateSettings(updatedSettings)
        }

        do {
            statusText = "Checking voice line on \(host)..."
            let info = try await client.requestAccount(host: host)
            routerAccount = info

            if selectedMode == .temporary {
                statusText = "Requesting temporary SIP credentials..."
                let creds = try await client.renewCredentials(host: host, deviceName: name, mode: .temporary)
                let account = JioRouter.makeAccount(router: host, mode: .temporary, credentials: creds, routerAccount: info)
                sip.saveAndConnect(account: account)
                dismiss()
            } else {
                statusText = "Checking if this iPhone is already registered..."
                let answer = try await client.requestCredentials(host: host, deviceName: name, mode: .permanent)
                switch answer {
                case .credentials(let creds):
                    let account = JioRouter.makeAccount(router: host, mode: .permanent, credentials: creds, routerAccount: info)
                    sip.saveAndConnect(account: account)
                    dismiss()
                case .refused:
                    statusText = "Sending OTP to register this iPhone..."
                    otpSession = try await client.registerDevice(host: host, deviceName: name)
                    statusText = "Enter the OTP received on your registered Jio mobile number."
                }
            }
        } catch {
            errorText = error.localizedDescription
            statusText = "Setup failed."
        }
    }

    private func verifyOtpAndFinish(session: OtpSession) async {
        isBusy = true
        errorText = nil
        defer { isBusy = false }

        let host = routerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = effectiveDeviceName

        do {
            statusText = "Verifying OTP..."
            try await client.verifyOtp(host: host, session: session, otp: otpCode)
            statusText = "Fetching permanent SIP credentials..."
            let creds = try await client.renewCredentials(host: host, deviceName: name, mode: .permanent)
            let account = JioRouter.makeAccount(router: host, mode: .permanent, credentials: creds, routerAccount: routerAccount)
            sip.saveAndConnect(account: account)
            dismiss()
        } catch {
            errorText = error.localizedDescription
            statusText = "OTP verification failed."
        }
    }
}
