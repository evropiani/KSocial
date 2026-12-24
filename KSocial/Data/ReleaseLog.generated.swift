// Made by .github/scripts/release-log.py from .github/release-notes; don't edit by hand.

/** Every released version's notes (Markdown), newest first. */
let RELEASE_LOG: [(version: String, notes: String)] = [
    ("1.3.2", ####"""
A small clean-up, with nothing new to learn.

## Changed

- **Announcements come only from evropiani.com.** The old site, kultr.cc, is gone, so KSocial no longer asks it when evropiani.com can't be reached. The privacy text says so too.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.3.1", ####"""
This version makes sure nobody is wrongly shown as gone, or unfollowed by mistake.

## Fixed

- **Incomplete lists are caught.** Now and then Instagram or X sends only part of a list, or none at all. KSocial took that for the whole list, so real followers could show up under Lost followers and Not following back. It now compares every list with your profile's numbers, keeps the last good one and tells you. If a shorter list really is right, you can still use it.
- **Kept people stay kept** after importing a data download, and after signing in to an account you imported before.
- **Unfollows and removals on X are checked.** Someone only counts as done when X confirms it.
- **People you remove yourself** no longer show under Lost followers.
- **The sign-in page shows which site you're really on**, and warns you when a link leads away from Instagram or X.
- Two imported accounts with almost the same name, such as `a.b` and `a_b`, no longer share their lists.
- A nonsensical number in an answer from Instagram or X can't crash the app any more.

## Changed

- Removing an account says that the sign-in stays open on Instagram's or X's side, and where to end it.
- The privacy text mentions the announcements, which KSocial loads from evropiani.com or kultr.cc when it opens. Nothing about you is sent.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.3.0", ####"""
KSocial tells you what's new after each update, and its new home is evropiani.com.

## New

- **What's new.** After each update, KSocial shows once what the new version brings (and what came in any versions you skipped). Settings → About → **What's new** opens it again.

## Changed

- **Announcements come from evropiani.com.** The short notes KSocial shows now and then are read from the new site first, and from kultr.cc when it can't be reached.
- **The SideStore, AltStore and FlareStore source** is now `https://evropiani.com/apps.json`. The old link keeps working.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.2.0", ####"""
News about the K apps, shown right in KSocial.

## New

- **Announcements.** Now and then KSocial shows a short note when you open it, for example about a new K app to try or an update worth getting. Tap **Close** (or the note's button) and that note is gone for good; the next new one shows up without updating KSocial. KSocial looks for them at kultr.cc when it opens and when you come back to it. Offline, nothing shows.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.1.0", ####"""
Look through other people's followers and following, and export the usernames.

## New

- **Other people's lists.** Tap anyone in a list (followers, following, not following back…) to open their followers and following. They load a couple of hundred at a time, with **Load more** and **Load all**, and a count of how many there are.
- **Select and export.** Search the loaded names, tap **Select**, pick people or **Select all**, and tap **Export usernames**: a text file with one @username per line, ready for Files, AirDrop, Notes or anything else in the share sheet. CSV and JSON are in the export menu too.
- People you already follow, or who follow you, are marked in their lists. Tap someone there to look through *their* lists.
- Long-press anyone for **Open profile** and **Copy @username**.

## Changed

- **Text exports now write @username**, one per line, everywhere in KSocial:

  ```
  @name1
  @name2
  @name3
  ```

- Tapping a person now opens their lists instead of their profile; **Open profile** is in the long-press menu and on their page.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.0.3", ####"""
Unfollowing and removing followers on Instagram, done the way the website does it.

## Fixed

- **Unfollowing on Instagram didn't work.** Instagram has retired the web endpoints for it: one now answers with the website instead of data, the other with "Page Not Found". KSocial now does it on Instagram's own pages, in a hidden browser: it opens the person's profile and taps **Following → Unfollow**, as you would. Instagram's own code sends the request, with everything it needs, so changes to its internal API don't break this.
- **Removing followers** works the same way: KSocial opens your followers, searches for the name and taps **Remove → Remove**. It only ever taps Remove in a row that holds that one person.

## Also

- The request log shows each page action (what the page showed, and the requests Instagram's own code made), so if Instagram changes its pages, it's clear where.
- If Instagram shows "Try Again Later" on the page, the batch stops at once.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.0.2", ####"""
Fixes unfollowing and removing followers on Instagram.

## Fixed

- **Unfollowing and removing followers didn't go through on Instagram.** Each now tries the website's current way first and falls back to the older ones when Instagram has moved or retired an endpoint (before, only a narrow set of answers led to a second try). An "OK" from Instagram is checked for the change actually having been made.
- **KSocial now opens instagram.com once before acting**, as the website does, and sends the site's build number with its requests.
- **A refused request no longer shows up as "signed out"**, and a retired endpoint no longer shows up as "The account could not be found".
- **The progress sheet opens reliably** after you confirm a batch.
- **A batch stops by itself** when the first three people, or any five in a row, don't work, instead of sending the same failing request for everyone.

## New

- **Settings → Request log**: the last requests to Instagram and X and what they answered. A stopped batch has a **Copy details** button. If something doesn't work, send those along.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.0.1", ####"""
Fixes signing in to Instagram.

## Fixed

- **Instagram sign-in stopped at "Too many requests".** Signing in worked, but Instagram turned away KSocial's first request because it didn't come from a browser. Instagram's requests now go through a hidden web view on instagram.com, so they are Safari's own (same cookies, headers and connection), and only endpoints the website itself uses are called.
- **A profile that can't be read no longer blocks signing in or syncing.** The account is added, the lists still load, and the name fills in on a later sync. Only an expired session or a security check stops them.

## Good to know

- **Passkeys can't be used inside apps** (iOS only allows them in apps the site has approved). If Instagram offers your passkey, choose "Try another way" and sign in with your password. The sign-in page now says so.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
    ("1.0.0", ####"""
The first KSocial: a follower tracker for Instagram and X.

## What's in it

- **Followers and following** for each of your Instagram and X accounts, read with your own sign-in.
- **Not following back**: people you follow who don't follow you, plus fans (you don't follow them back) and mutuals.
- **New and lost followers** between syncs, kept under Recent changes.
- **Batch unfollow and batch remove followers**, one at a time at a careful pace, with a daily limit and an automatic stop at the first rate limit or block.
- **Keep list**: pin people so "Select all" never picks them.
- **Export** any list as CSV, JSON or plain usernames.
- **Import a data download** (Instagram's "Download your information", X's archive) to use KSocial without signing in.
- **Light, Dark and Midnight**: Kultr's cream, charcoal and orange; Midnight is pure black and switches the app icon to black.

## Install

Download **KSocial.ipa** below and install it with Sideloadly (Windows, Mac), AltStore or SideStore.
"""####),
]
