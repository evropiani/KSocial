import SwiftUI

/** The first screen: what KSocial does, and the ways in. */
struct WelcomeScreen: View {
    @Environment(Router.self) private var router
    @Environment(\.ks) private var c

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 16) {
                    LogoMark(size: 104)
                    Text("KSocial")
                        .font(.largeTitle.bold())
                        .foregroundStyle(c.ink)
                    Text("Your followers on Instagram and X: who they are, who doesn't follow back, and a tidy way to clean up.")
                        .font(.body)
                        .foregroundStyle(c.ink2)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 36)

                VStack(alignment: .leading, spacing: 16) {
                    feature("person.crop.circle.badge.xmark", "See who doesn't follow you back", "And who you don't follow back, and who's mutual.")
                    feature("arrow.up.arrow.down", "Know who came and went", "Every sync notes who followed and who unfollowed you.")
                    feature("checklist", "Unfollow and remove in batches", "At a careful pace, with a daily limit, to keep your account safe.")
                    feature("square.and.arrow.up", "Export any list", "As a spreadsheet (CSV), JSON or plain usernames.")
                }
                .ksCard(c, padding: 18)

                VStack(spacing: 12) {
                    Button { router.login = .instagram } label: { Text("Sign in with Instagram") }
                        .buttonStyle(PrimaryButtonStyle())
                    Button { router.login = .x } label: { Text("Sign in with X") }
                        .buttonStyle(PrimaryButtonStyle())
                    Button { router.importing = true } label: { Text("Import a data download instead") }
                        .buttonStyle(SecondaryButtonStyle())
                }

                Text("Your sign-in and your lists stay on this iPhone. There's no KSocial server: the app talks to Instagram and X, and loads its announcements from evropiani.com.")
                    .font(.footnote)
                    .foregroundStyle(c.ink3)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 24)
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(c.background.ignoresSafeArea())
    }

    private func feature(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(c.accent)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                Text(detail).font(.footnote).foregroundStyle(c.ink2)
            }
        }
    }
}
