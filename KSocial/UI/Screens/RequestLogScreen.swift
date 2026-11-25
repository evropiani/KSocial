import SwiftUI
import UIKit

/**
 * The last requests to Instagram and X and what they answered, newest
 * first. For when something doesn't work: share it, and the answers show
 * what the platform said. Kept in memory only, and cleared when KSocial quits.
 */
struct RequestLogScreen: View {
    @Environment(\.ks) private var c
    @State private var entries: [RequestLog.Entry] = []
    @State private var copied = false

    var body: some View {
        List {
            Section {
                ForEach(entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.status.map(String.init) ?? "—")
                                .font(.caption.monospaced().weight(.bold))
                                .foregroundStyle(color(entry.status))
                            Text(entry.method)
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(c.ink)
                            PlatformBadge(platform: entry.platform)
                            Spacer()
                            Text(entry.date, style: .time)
                                .font(.caption2)
                                .foregroundStyle(c.ink3)
                        }
                        Text(entry.path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(c.ink2)
                            .lineLimit(2)
                        if !entry.note.isEmpty {
                            Text(entry.note)
                                .font(.caption2)
                                .foregroundStyle(c.ink3)
                                .lineLimit(3)
                        }
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(c.elevated)
                }
            } footer: {
                Text("Only on this iPhone, and gone when KSocial quits. It holds the addresses KSocial asked for (with account ids) and short answers, never passwords or sign-in cookies.")
            }
        }
        .ksPage(c)
        .navigationTitle("Request log")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("Nothing yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Requests show up here after a sync, unfollow or removal."))
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = RequestLog.shared.text(appVersion: Bundle.main.versionString)
                    copied = true
                    Haptics.success()
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityLabel("Copy the log")
                .disabled(entries.isEmpty)
                Menu {
                    ShareLink(item: RequestLog.shared.text(appVersion: Bundle.main.versionString)) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        RequestLog.shared.clear()
                        entries = []
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
        }
        .onAppear { entries = RequestLog.shared.all }
        .refreshable { entries = RequestLog.shared.all }
    }

    private func color(_ status: Int?) -> Color {
        guard let status else { return c.danger }
        switch status {
        case 200..<300: return c.success
        case 400..<500: return c.warning
        default: return c.danger
        }
    }
}
