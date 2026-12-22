import SwiftUI
import AppKit

/// Tiny feedback form reachable from the menu bar. No backend, no
/// telemetry: Send opens the user's mail client pre-addressed to Noah with
/// the typed text and app version filled in.
struct FeedbackFormView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var hangReport: URL?

    private static let address = "support@meetmouse.com"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Send Feedback").font(.title3.bold())
                Text("Goes straight to Noah — what's working, what's annoying, what's missing?")
                    .font(.caption).foregroundStyle(.secondary)
            }

            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 140)
                .background(RoundedRectangle(cornerRadius: 8).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.secondary.opacity(0.2)))

            if let hangReport {
                HStack {
                    Text("MeetMouse froze recently and saved a report on this Mac. Attaching it to your email helps us fix it.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Show Report") {
                        NSWorkspace.shared.activateFileViewerSelecting([hangReport])
                    }
                }
            }

            HStack {
                Text(Self.address)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                Spacer()
                Button("Cancel") { dismiss() }
                Button {
                    send()
                } label: {
                    Label("Send via Email", systemImage: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 440)
        .onAppear { hangReport = HangMonitor.reports().first }
    }

    private func send() {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.address
        components.queryItems = [
            .init(name: "subject", value: "MeetMouse feedback (\(SidebarView.versionLabel))"),
            .init(name: "body", value: text),
        ]
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
        dismiss()
    }
}
