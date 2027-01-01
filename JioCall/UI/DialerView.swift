import SwiftUI

struct DialerView: View {
    @EnvironmentObject private var sip: SipManager
    @State private var number: String = ""

    private let keys: [[(digit: String, letters: String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")],
    ]

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                statusBanner

                Spacer(minLength: 4)

                // Contact match suggestions
                let matches = sip.matchingContacts(for: number)
                if !matches.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(Array(matches.prefix(2).enumerated()), id: \.offset) { _, item in
                            Button {
                                number = item.raw
                            } label: {
                                HStack {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(item.raw)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .background(Color(.secondarySystemBackground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 24)
                }

                // Entered number display
                Text(number.isEmpty ? " " : number)
                    .font(.system(size: 34, weight: .regular, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)

                // Keypad grid
                VStack(spacing: 14) {
                    ForEach(0..<keys.count, id: \.self) { row in
                        HStack(spacing: 22) {
                            ForEach(keys[row], id: \.digit) { key in
                                Button {
                                    number.append(key.digit)
                                } label: {
                                    VStack(spacing: 1) {
                                        Text(key.digit)
                                            .font(.system(size: 30, weight: .regular, design: .rounded))
                                            .foregroundColor(.primary)
                                        Text(key.letters.isEmpty ? " " : key.letters)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(.secondary)
                                    }
                                    .frame(width: 78, height: 78)
                                    .background(Color(.secondarySystemBackground))
                                    .clipShape(Circle())
                                }
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                        if key.digit == "0" {
                                            if number.hasSuffix("0") { number.removeLast() }
                                            number.append("+")
                                        }
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(.top, 4)

                // Call + Backspace row
                HStack(spacing: 22) {
                    Color.clear.frame(width: 78, height: 78)

                    Button {
                        let target = number.isEmpty ? (sip.recents.first?.number ?? "") : number
                        if !target.isEmpty {
                            number = target
                            sip.dial(target)
                        }
                    } label: {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.white)
                            .frame(width: 78, height: 78)
                            .background(sip.registrationStatus == .registered ? Color.green : Color.green.opacity(0.65))
                            .clipShape(Circle())
                    }

                    Button {
                        if !number.isEmpty { number.removeLast() }
                    } label: {
                        Image(systemName: "delete.left.fill")
                            .font(.title2)
                            .foregroundColor(number.isEmpty ? .clear : .secondary)
                            .frame(width: 78, height: 78)
                    }
                    .disabled(number.isEmpty)
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                            number = ""
                        }
                    )
                }
                .padding(.top, 4)

                Spacer(minLength: 8)
            }
            .navigationTitle("JioCall")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        sip.reconnect()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                sip.requestContactsAccess()
            }
        }
    }

    private var statusBanner: some View {
        Button {
            if sip.account == nil {
                sip.showConnectSheet = true
            } else {
                sip.reconnect()
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 9, height: 9)
                Text(statusTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                if !sip.registrationMessage.isEmpty && sip.registrationStatus == .failed {
                    Text("• \(sip.registrationMessage)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemBackground))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }

    private var statusColor: Color {
        switch sip.registrationStatus {
        case .registered: return .green
        case .registering: return .orange
        case .failed: return .red
        case .unregistered, .disabled: return .gray
        }
    }

    private var statusTitle: String {
        if sip.account == nil {
            return "Tap to connect JioFiber / AirFiber"
        }
        switch sip.registrationStatus {
        case .registered:
            return sip.account?.provisioning?.msisdn.isEmpty == false
                ? "Ready • \(sip.account!.provisioning!.msisdn)"
                : "Ready"
        case .registering:
            return "Connecting..."
        case .failed:
            return "Offline (tap to retry)"
        case .unregistered, .disabled:
            return "Not registered"
        }
    }
}
