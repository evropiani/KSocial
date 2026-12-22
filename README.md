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
  the changes are kept under Recent changes. If Instagram or X sends a list
  that is clearly shorter than your profile says, KSocial keeps the last one
  and tells you, so nobody looks lost who isn't.
- **Batch unfollow** and **batch remove followers**. Select people (or Select
  all), confirm, and KSocial works through them one at a time. Swipe a row for
  a single one.
- **Keep list**: swipe right on someone to keep them; Select all skips them.
- **Other people's followers and following.** Tap anyone in a list to look
  through their followers and following, loaded a couple of hundred at a time
  (Load more, or Load all). Search, select, and export the usernames. People
  you already follow, or who follow you, are marked. Tap someone there to go
  one step further.
- **Export** any list, or just the selection, as CSV (opens in Numbers or
  Excel), JSON or a text file of usernames, one per line:

  ```
  @name1
  @name2
  @name3
  ```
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
   per sign-in). Your password goes only to Instagram or X. **Passkeys can't
   be used inside apps** (iOS allows them only in apps the site has
   approved): if Instagram offers yours, choose "Try another way" and use
   your password.
2. KSocial keeps the session cookies in the **keychain** (this iPhone only, not
   in backups) and makes the same requests instagram.com and x.com make in
   Safari, with your session.
   - **Instagram** turns away requests that don't come from a browser, so
     they're sent from inside a hidden web view on instagram.com with
     `fetch()`: Safari's own requests, with its cookies, headers and
     connection. Only endpoints the website itself uses are called.
   - **Unfollowing and removing followers on Instagram** happen on the
     website's own pages, in a second hidden web view: KSocial opens the
     person's profile and taps Following → Unfollow, or opens your followers,
     searches for the name and taps Remove → Remove. Instagram's own code then
     sends whatever request it currently uses, so changes to its internal API
     don't break KSocial. The requests the page made are noted in the request
     log. A Remove is only tapped in a row that holds that one person.
   - **X** accepts direct requests, which are sent the usual way.
3. Lists, snapshots and changes are stored as files in the app's own storage.
   There is no KSocial server; your lists and sign-ins go nowhere but to
   Instagram and X. When it opens, KSocial also loads its announcements from
   evropiani.com (or kultr.cc if that can't be reached). Nothing about you is
   sent; like any website, they see your IP address.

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

Instagram moves its endpoints now and then, so each action has a few ways to
be done (the website's current one first) and a "done" answer is checked for
the change actually having been made. If the first three people of a batch, or
any five in a row, don't work, the batch stops rather than keep sending
requests that fail.

### When something doesn't work

Settings → **Request log** lists the last requests to Instagram and X and
what they answered (kept in memory only, never passwords or cookies). Copy
or share it, or tap **Copy details** on a batch that stopped, and send it
along.

## Install

Every push to `main` builds an unsigned **KSocial.ipa** and
publishes it as a GitHub release (`v` + the version). Install it with
Sideloadly, AltStore or SideStore; the steps are the same as for Kultr
([guide](https://github.com/evropiani/Kultr_iOS/blob/main/docs/INSTALL.md)).

Requires iOS 17 or later.

## Building

Open `KSocial.xcodeproj` in Xcode 16 or later and run the **KSocial** scheme.

- `KSocial/` is the app: SwiftUI screens, the theme, the sign-in web view,
  the hidden web view that sends Instagram's requests (`Data/WebTransport.swift`)
  and the keychain.
- `KSocialCore/` is everything else, with no UI: the Instagram and X clients,
  snapshots and what they say, the batch runner, export and import. The app
  compiles these sources directly; the package exists so they can be tested:

  ```sh
  swift test --package-path KSocialCore
  ```

  (This also runs on Linux.) The page scripts used on instagram.com are
  tested against mock pages with jsdom:

  ```sh
  cd KSocialCore/Tests/PageScripts && npm ci && npm test
  ```

CI (`.github/workflows/ios.yml`) runs the core tests, builds for the
simulator, takes screenshots of a demo account in light, dark and Midnight
(pushed to the `ci-screenshots` branch), sends one real request to Instagram
through the hidden web view as a self-test (its result is in the log and in
`webtest.txt` on that branch), builds the IPA, and on `main` (or a
manual run) publishes the release.

