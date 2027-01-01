import SwiftUI

struct RecentsView: View {
    @EnvironmentObject private var sip: SipManager

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var body: some View {
        NavigationView {
            Group {
                if sip.recents.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock")
                            .font(.system(size: 44))
                            .foregroundColor(.secondary)
                        Text("No Recent Calls")
                            .font(.headline)
                        Text("Calls made or received on your Jio landline will appear here.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                } else {
                    List {
                        ForEach(sip.recents) { entry in
                            Button {
                                sip.dial(entry.number)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: iconName(for: entry))
                                        .foregroundColor(entry.missed ? .red : .secondary)
                                        .frame(width: 22)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.displayTitle)
                                            .font(.body.weight(.medium))
                                            .foregroundColor(entry.missed ? .red : .primary)
                                        HStack(spacing: 6) {
                                            if !entry.name.isEmpty {
                                                Text(entry.number)
                                            }
                                            Text("• \(entry.formattedDuration)")
                                        }
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    }

                                    Spacer()

                                    Text(Self.timeFormatter.string(from: entry.startedAt))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 2)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete(perform: sip.deleteRecents)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Recents")
            .toolbar {
                if !sip.recents.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Clear", role: .destructive) {
                            sip.clearRecents()
                        }
                    }
                }
            }
        }
    }

    private func iconName(for entry: CallLogEntry) -> String {
        if entry.missed { return "phone.down.fill" }
        return entry.outgoing ? "phone.arrow.up.right.fill" : "phone.arrow.down.left.fill"
    }
}
