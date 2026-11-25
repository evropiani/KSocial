# KSocial for iOS

<img src="docs/logo.png" alt="KSocial icon" width="112" align="right">

A follower tracker for **Instagram** and **X** on the iPhone. See who follows
you, who you follow, who doesn't follow you back, and who came and went since
your last sync; unfollow or remove followers in batches at a safe pace; and
export any list.

It looks like [Kultr](https://github.com/evropiani/Kultr_iOS): cream pages and
warm black text in light mode, warm charcoal in dark, and one orange for
whatever you can tap.

## Features

- **Followers and following** for each account, several accounts at once.
- **Not following back**, plus **fans** (they follow you, you don't follow
  back) and **mutuals**.
- **New and lost followers**: every sync is compared with the one before, and
  the changes are kept under Recent changes.
- **Batch unfollow** and **batch remove followers**. Select people (or Select
  all), confirm, and KSocial works through them one at a time. Swipe a row for
  a single one.
- **Keep list**: swipe right on someone to keep them; Select all skips them.
- **Export** any list, or just the selection, as CSV (opens in Numbers or
  Excel), JSON or plain usernames, through the share sheet.
- **Import a data download** instead of signing in: Instagram's "Download
  your information" (JSON) or X's archive. The lists, non-followers and
  exports all work from it.
- **Light, Dark and Midnight**. Dark is warm charcoal; **Midnight** is pure
  black for OLED screens and switches the app icon to a black background.
  Without Midnight, the icon follows the iPhone: cream normally, charcoal when
  the Home Screen is dark.

<p>
  <img src="docs/logo.png" alt="Light icon" width="72">
  <img src="docs/logo-dark.png" alt="Dark icon" width="72">
  <img src="docs/logo-midnight.png" alt="Midnight icon" width="72">
</p>

## How it works

Neither Instagram nor X has an official way for an app to read your follower
lists of a personal account or to unfollow for you (X charges for its API and
has no "remove follower" at all). So KSocial does what their websites do:

1. You sign in on the platform's own page, inside KSocial (a private web view
   per sign-in). Your password goes only to Instagram or X.
2. KSocial keeps the session cookies in the **keychain** (this iPhone only, not
   in backups) and makes the same requests instagram.com and x.com make in
   Safari, with your session.
3. Lists, snapshots and changes are stored as files in the app's own storage.
   There is no KSocial server and nothing is sent anywhere else.

For X, the ids of its web requests change with every release of the site;
KSocial reads the current ones from x.com's script each time, as the site does.

**Use it knowing** this is against both platforms' terms of use, like every
follower app of its kind, and that either can change its website and break it.

### Staying safe

Both platforms restrict accounts that unfollow too much too fast ("Try again
later", sometimes for days). A batch therefore:

- waits a random while between people and rests after every few,
- stops at a daily limit per account (counted across batches and restarts),
- stops by itself at the first rate limit, block or security check.

| Pace (Settings → Safety) | Between people | Rest | Daily limit |
|---|---|---|---|
| Careful | 30–60 s | 8–12 min after every 10 | 100 |
| Balanced (default) | 15–30 s | 3–6 min after every 15 | 200 |
| Fast | 6–12 s | 1–2 min after every 25 | 400 |

Keep KSocial open while a batch runs: the screen stays on, and iOS pauses apps
in the background (the batch carries on when you come back).

## Install

Every push to the default branch builds an unsigned **KSocial.ipa** and
publishes it as a GitHub release (`v` + the version). Install it with
Sideloadly, AltStore or SideStore; the steps are the same as for Kultr
([guide](https://github.com/evropiani/Kultr_iOS/blob/main/docs/INSTALL.md)).

Requires iOS 17 or later.

## Building

Open `KSocial.xcodeproj` in Xcode 16 or later and run the **KSocial** scheme.

- `KSocial/` is the app: SwiftUI screens, the theme, the sign-in web view and
  the keychain.
- `KSocialCore/` is everything else, with no UI: the Instagram and X clients,
  snapshots and what they say, the batch runner, export and import. The app
  compiles these sources directly; the package exists so they can be tested:

  ```sh
  swift test --package-path KSocialCore
  ```

  (This also runs on Linux.)

CI (`.github/workflows/ios.yml`) runs the core tests, builds for the
simulator, takes screenshots of a demo account in light, dark and Midnight
(pushed to the `ci-screenshots` branch), builds the IPA, and on the default
branch (or a manual run) publishes the release.

