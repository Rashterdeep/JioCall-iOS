import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @EnvironmentObject private var sip: SipManager
    @State private var expandedId: UUID?

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    var body: some View {
        List {
            if !sip.availableCodecs.isEmpty {
                Section("Loaded PJSIP Audio Codecs") {
                    Text(sip.availableCodecs.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }

            Section("SIP / System Log (\(sip.logs.count))") {
                if sip.logs.isEmpty {
                    Text("No logs yet. Connect or place a call to inspect SIP traffic.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(sip.logs) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.direction.rawValue)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(badgeColor(entry.direction).opacity(0.2))
                                    .foregroundColor(badgeColor(entry.direction))
                                    .cornerRadius(4)
                                Text(entry.summary)
                                    .font(.caption.monospaced())
                                    .lineLimit(expandedId == entry.id ? nil : 2)
                                Spacer()
                                Text(Self.formatter.string(from: entry.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            if expandedId == entry.id && !entry.detail.isEmpty {
                                Text(entry.detail)
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                                    .textSelection(.enabled)
                                    .padding(.top, 4)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            expandedId = expandedId == entry.id ? nil : entry.id
                        }
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    let dump = sip.logs.map { "[\(Self.formatter.string(from: $0.timestamp))] \($0.direction.rawValue) \($0.summary)\n\($0.detail)" }.joined(separator: "\n---\n")
                    UIPasteboard.general.string = dump
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                Button(role: .destructive) {
                    sip.clearLogs()
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
    }

    private func badgeColor(_ dir: SipLogEntry.Direction) -> Color {
        switch dir {
        case .tx: return .blue
        case .rx: return .green
        case .info: return .orange
        }
    }
}
