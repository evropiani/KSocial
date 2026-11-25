import SwiftUI
import UIKit

/**
 * The KSocial logo as on the home screen: the orange K on cream, on
 * charcoal in dark mode, and on black in Midnight.
 */
struct LogoMark: View {
    @Environment(\.ks) private var c
    var size: CGFloat = 88

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(c.logoBackground)
            .overlay {
                // The glyph sits slightly right of and below centre in the icon.
                Image("LogoGlyph")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(c.logoGlyph)
                    .frame(width: size * 0.665, height: size * 0.665)
                    .offset(x: size * 0.053, y: size * 0.037)
            }
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .strokeBorder(c.line, lineWidth: c.dark && !c.midnight ? 0 : 1)
            }
            .frame(width: size, height: size)
            .accessibilityLabel("KSocial")
    }
}

/** A profile picture, or initials while it loads or when there isn't one. */
struct Avatar: View {
    @Environment(\.ks) private var c
    let url: URL?
    let name: String
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            Circle().fill(c.sand)
            Text(initials)
                .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                .foregroundStyle(c.accent)
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(c.line, lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private var initials: String {
        let clean = name.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        return clean.first.map { String($0).uppercased() } ?? "?"
    }
}

/** "Instagram" or "X", small. */
struct PlatformBadge: View {
    @Environment(\.ks) private var c
    let platform: Platform

    var body: some View {
        Text(platform.name)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(c.ink2)
            .background(c.sand, in: Capsule())
    }
}

/** A small label on a row: "Follows you", "Mutual", "Kept". */
struct Tag: View {
    @Environment(\.ks) private var c
    let text: String
    var systemImage: String?
    var accent = false

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(accent ? c.accent : c.ink3)
        .background(accent ? c.accentSoft : c.sand, in: Capsule())
    }
}

/** A number on the overview. */
struct StatCard: View {
    @Environment(\.ks) private var c
    let kind: ListKind
    let value: Int?
    var highlight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: kind.systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(highlight ? c.onAccent : c.accent)
            Spacer(minLength: 4)
            Text(value.map { $0.formatted() } ?? "–")
                .font(.title.weight(.bold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(highlight ? c.onAccent : c.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(kind.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(highlight ? c.onAccent.opacity(0.85) : c.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
        .padding(14)
        .background(highlight ? c.accent : c.elevated, in: RoundedRectangle(cornerRadius: KRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: KRadius.card, style: .continuous)
                .strokeBorder(highlight ? Color.clear : c.line, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

/** A notice in a card: a sign-in that expired, a sync that failed. */
struct Banner<Actions: View>: View {
    @Environment(\.ks) private var c
    let systemImage: String
    let title: String
    let message: String
    var tone: Tone = .warning
    @ViewBuilder var actions: () -> Actions

    enum Tone { case warning, info }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(tone == .warning ? c.warning : c.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                    Text(message).font(.footnote).foregroundStyle(c.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            actions()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ksCard(c, padding: 14)
    }
}

extension Banner where Actions == EmptyView {
    init(systemImage: String, title: String, message: String, tone: Tone = .warning) {
        self.init(systemImage: systemImage, title: title, message: message, tone: tone) { EmptyView() }
    }
}

/** One person in a list. */
struct UserRow: View {
    @Environment(\.ks) private var c
    let user: SocialUser
    var tag: String?
    var kept = false
    var selecting = false
    var selected = false

    var body: some View {
        HStack(spacing: 12) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? c.accent : c.ink4)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Avatar(url: user.avatarURL, name: user.username.isEmpty ? user.title : user.username, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(user.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    if user.isVerified {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(c.accent)
                            .accessibilityLabel("Verified")
                    }
                    if user.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(c.ink3)
                            .accessibilityLabel("Private")
                    }
                }
                Text(user.handle)
                    .font(.subheadline)
                    .foregroundStyle(c.ink3)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if kept { Tag(text: "Kept", systemImage: "pin.fill", accent: true) }
            if let tag { Tag(text: tag) }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selecting && selected ? .isSelected : [])
    }
}

/** The share sheet, for exported files. */
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/** A file waiting to be shared. */
struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}
