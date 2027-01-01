import SwiftUI

struct CallView: View {
    @EnvironmentObject private var sip: SipManager
    let call: ActiveCallState

    @State private var showDtmfPad: Bool = false
    @State private var dtmfInput: String = ""

    private let dtmfRows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        ["*", "0", "#"],
    ]

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.08, green: 0.12, blue: 0.22), Color(red: 0.03, green: 0.05, blue: 0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer(minLength: 36)

                // Caller info
                VStack(spacing: 8) {
                    Text(call.remoteName.isEmpty ? call.remoteNumber : call.remoteName)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)

                    if !call.remoteName.isEmpty {
                        Text(call.remoteNumber)
                            .font(.title3)
                            .foregroundColor(.white.opacity(0.75))
                    }

                    Text(call.statusText.isEmpty ? call.phase.label : call.statusText)
                        .font(.headline)
                        .foregroundColor(.white.opacity(0.85))
                        .monospacedDigit()

                    if !call.codec.isEmpty {
                        Text(call.codec)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.18))
                            .clipShape(Capsule())
                    }
                }

                Spacer()

                if call.phase == .incoming {
                    // Incoming slide/tap controls
                    HStack(spacing: 72) {
                        Button {
                            sip.hangup(statusCode: 486)
                        } label: {
                            VStack(spacing: 10) {
                                Image(systemName: "phone.down.fill")
                                    .font(.title)
                                    .foregroundColor(.white)
                                    .frame(width: 74, height: 74)
                                    .background(Color.red)
                                    .clipShape(Circle())
                                Text("Decline")
                                    .font(.footnote)
                                    .foregroundColor(.white.opacity(0.85))
                            }
                        }

                        Button {
                            sip.answer()
                        } label: {
                            VStack(spacing: 10) {
                                Image(systemName: "phone.fill")
                                    .font(.title)
                                    .foregroundColor(.white)
                                    .frame(width: 74, height: 74)
                                    .background(Color.green)
                                    .clipShape(Circle())
                                Text("Answer")
                                    .font(.footnote)
                                    .foregroundColor(.white.opacity(0.85))
                            }
                        }
                    }
                    .padding(.bottom, 50)
                } else {
                    if showDtmfPad {
                        VStack(spacing: 12) {
                            Text(dtmfInput.isEmpty ? "Keypad" : dtmfInput)
                                .font(.title3.monospaced())
                                .foregroundColor(.white)
                            ForEach(dtmfRows, id: \.self) { row in
                                HStack(spacing: 24) {
                                    ForEach(row, id: \.self) { key in
                                        Button {
                                            dtmfInput.append(key)
                                            sip.sendDtmf(key)
                                        } label: {
                                            Text(key)
                                                .font(.title)
                                                .foregroundColor(.white)
                                                .frame(width: 64, height: 64)
                                                .background(Color.white.opacity(0.16))
                                                .clipShape(Circle())
                                        }
                                    }
                                }
                            }
                            Button("Hide Keypad") {
                                showDtmfPad = false
                            }
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.8))
                            .padding(.top, 4)
                        }
                    } else {
                        HStack(spacing: 28) {
                            controlButton(
                                icon: call.muted ? "mic.slash.fill" : "mic.fill",
                                label: "Mute",
                                active: call.muted
                            ) {
                                sip.toggleMute()
                            }

                            controlButton(
                                icon: "circle.grid.3x3.fill",
                                label: "Keypad",
                                active: showDtmfPad
                            ) {
                                showDtmfPad = true
                            }

                            controlButton(
                                icon: "speaker.wave.3.fill",
                                label: "Speaker",
                                active: call.speaker
                            ) {
                                sip.toggleSpeaker()
                            }
                        }

                        HStack(spacing: 28) {
                            controlButton(
                                icon: "pause.fill",
                                label: call.onHold ? "Resume" : "Hold",
                                active: call.onHold
                            ) {
                                sip.toggleHold()
                            }
                            .disabled(call.phase != .confirmed)
                            .opacity(call.phase == .confirmed ? 1 : 0.45)
                        }
                    }

                    Button {
                        sip.hangup()
                    } label: {
                        Image(systemName: "phone.down.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.white)
                            .frame(width: 78, height: 78)
                            .background(Color.red)
                            .clipShape(Circle())
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 40)
                }
            }
        }
    }

    private func controlButton(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundColor(active ? .black : .white)
                    .frame(width: 66, height: 66)
                    .background(active ? Color.white : Color.white.opacity(0.16))
                    .clipShape(Circle())
                Text(label)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
            }
        }
    }
}
