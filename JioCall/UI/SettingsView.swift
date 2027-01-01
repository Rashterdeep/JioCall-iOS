import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var sip: SipManager
    @State private var isRenewing: Bool = false

    var body: some View {
        NavigationView {
            Form {
                Section("Jio Account") {
                    if let account = sip.account {
                        LabeledContent("Status", value: sip.registrationStatus.label)
                        if let msisdn = account.provisioning?.msisdn, !msisdn.isEmpty {
                            LabeledContent("Landline Number", value: msisdn)
                        }
                        LabeledContent("SIP User", value: account.username)
                            .font(.caption)
                        LabeledContent("Router Proxy", value: account.proxy)
                            .font(.caption)
                        if let mode = account.provisioning?.mode {
                            LabeledContent("Auth Mode", value: mode.title)
                        }

                        Button("Reconnect SIP") {
                            sip.reconnect()
                        }

                        if account.provisioning != nil {
                            Button {
                                isRenewing = true
                                Task {
                                    await sip.renewJioCredentials(force: true)
                                    isRenewing = false
                                }
                            } label: {
                                HStack {
                                    Text("Renew Router Credentials")
                                    Spacer()
                                    if isRenewing { ProgressView() }
                                }
                            }
                            .disabled(isRenewing)
                        }

                        Button("Re-run Jio Setup Wizard") {
                            sip.showConnectSheet = true
                        }

                        Button("Sign Out", role: .destructive) {
                            sip.disconnectAndSignOut()
                        }
                    } else {
                        Text("No JioFiber / JioAirFiber account configured.")
                            .foregroundColor(.secondary)
                        Button("Connect JioFiber / AirFiber") {
                            sip.showConnectSheet = true
                        }
                    }
                }

                Section("Device Identity") {
                    LabeledContent("Device Name", value: sip.deviceName)
                    LabeledContent("Virtual MAC", value: sip.deviceMac)
                        .font(.caption)
                    LabeledContent("SIP Instance", value: sip.sipInstanceId)
                        .font(.caption2)
                }

                Section("Audio & Calls") {
                    Toggle("Speaker by Default", isOn: binding(for: \.speakerByDefault))
                    Toggle("Echo Cancellation", isOn: binding(for: \.echoCancellation))
                    Toggle("Use CallKit UI", isOn: binding(for: \.useCallKit))
                    Toggle("Auto-Renew Temp Credentials", isOn: binding(for: \.autoRefreshRouter))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Audio Codec Order")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("AMR-WB/16000/1 AMR/8000/1 PCMA/8000/1", text: binding(for: \.audioCodecs))
                            .font(.caption.monospaced())
                            .autocapitalization(.allCharacters)
                            .disableAutocorrection(true)
                    }
                }

                Section("Diagnostics") {
                    NavigationLink("SIP Wire Logs & Codecs") {
                        DiagnosticsView()
                    }
                }

                Section("Sideloading Note") {
                    Text("Because Apple restricts PushKit VoIP background pushes for free sideloaded IPAs, outgoing calls and incoming calls while the app is open work reliably. Lock-screen wake for incoming calls requires a paid Apple Developer account with a VoIP push server.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func binding<T>(for keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { sip.settings[keyPath: keyPath] },
            set: { newValue in
                var updated = sip.settings
                updated[keyPath: keyPath] = newValue
                sip.updateSettings(updated)
            }
        )
    }
}
