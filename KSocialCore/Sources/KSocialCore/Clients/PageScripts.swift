import Foundation

/**
 * Something that can open a page of a platform's website and run a script
 * in it, the way a person uses the site. In the app it's a hidden web view
 * signed in with the account; in tests, a fake.
 *
 * The script is the body of an async function: `arguments` are its local
 * variables, and it returns a JSON string, which comes back parsed.
 */
protocol PageDriver: Sendable {
    func run(_ script: String, at url: URL, arguments: [String: String]) async throws -> JSON
}

/**
 * What KSocial does on instagram.com's pages when the website's API won't
 * take a request directly: the same taps a person would make. Instagram's
 * own code then sends whatever its current request is, with every token it
 * needs.
 *
 * Each script answers {state, detail, path, requests}: `state` says what
 * happened, `requests` lists the POSTs Instagram's code made meanwhile (the
 * hidden web view records them), for the request log. Pages are opened with
 * ?hl=en, so the buttons are in English; German labels are there in case.
 */
enum InstagramPageScripts {
    /** Helpers shared by the scripts. */
    static let common = #"""
    const FOLLOWING = ['Following', 'Requested', 'Abonniert', 'Angefragt'];
    const FOLLOW = ['Follow', 'Follow Back', 'Folgen', 'Zurückfolgen'];
    const UNFOLLOW = ['Unfollow', 'Nicht mehr folgen'];
    const REMOVE = ['Remove', 'Entfernen'];
    const NOT_NOW = ['Not Now', 'Not now', 'Jetzt nicht', 'Decline optional cookies', 'Optionale Cookies ablehnen'];
    const BLOCKED = ['Try Again Later', 'We restrict certain activity', 'Action Blocked',
                     'Versuche es später noch einmal', 'Wir schränken bestimmte Aktivitäten ein'];
    const GONE = ["Sorry, this page isn't available", 'Diese Seite ist leider nicht verfügbar'];
    const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
    const text = (el) => ((el && (el.innerText || el.textContent)) || '').replace(/\s+/g, ' ').trim();
    const clickables = (root) => Array.from((root || document).querySelectorAll('button, [role="button"], a'));
    const all = (labels, root) => clickables(root).filter((el) => labels.includes(text(el)));
    const topmost = (els) => els.slice().sort((a, b) => a.getBoundingClientRect().top - b.getBoundingClientRect().top)[0] || null;
    const dialogs = () => Array.from(document.querySelectorAll('[role="dialog"]'));
    const waitFor = async (check, ms) => {
        const end = Date.now() + ms;
        while (Date.now() < end) {
            const found = check();
            if (found) return found;
            await sleep(250);
        }
        return check();
    };
    const bodyText = () => text(document.body);
    const blocked = () => BLOCKED.find((phrase) => bodyText().includes(phrase)) || null;
    const dismissNags = () => {
        for (const dialog of dialogs()) {
            const button = all(NOT_NOW, dialog)[0];
            if (button) button.click();
        }
    };
    const requests = () => {
        try { return JSON.parse(document.documentElement.getAttribute('data-ksocial-requests') || '[]'); }
        catch (e) { return []; }
    };
    const done = (state, detail) => JSON.stringify({
        state, detail: detail || '', path: location.pathname, requests: requests().slice(-6),
    });
    const where = location.pathname.toLowerCase();
    if (where.startsWith('/accounts/login')) return done('loginRequired');
    if (where.startsWith('/challenge')) return done('challenge');
    """#

    /** On someone's profile: Following, then Unfollow (and Unfollow again if Instagram asks to confirm). */
    static let unfollow = common + #"""
    if (where.replace(/\/+$/, '') !== '/' + username.toLowerCase()) return done('wrongPage', location.pathname);
    await sleep(600);
    dismissNags();
    const found = await waitFor(() => {
        if (GONE.some((phrase) => bodyText().includes(phrase))) return { gone: true };
        const following = topmost(all(FOLLOWING));
        if (following) return { following };
        const follow = topmost(all(FOLLOW));
        if (follow) return { follow };
        return null;
    }, 15000);
    if (!found) return done('noButton', text(document.querySelector('header') || document.body).slice(0, 160));
    if (found.gone) return done('noSuchAccount');
    if (found.follow) return done('notFollowing');
    found.following.click();
    const clicked = [];
    for (let round = 0; round < 2; round++) {
        const button = await waitFor(() => {
            const fresh = (els) => els.find((el) => !clicked.includes(el) && document.contains(el));
            for (const dialog of dialogs().reverse()) {
                const inDialog = fresh(all(UNFOLLOW, dialog));
                if (inDialog) return inDialog;
            }
            return fresh(all(UNFOLLOW));
        }, round === 0 ? 6000 : 2500);
        if (!button) break;
        button.click();
        clicked.push(button);
        await sleep(900);
    }
    if (clicked.length === 0) {
        const why = blocked();
        return done(why ? 'blocked' : 'noUnfollowOption', why || '');
    }
    const outcome = await waitFor(() => {
        const why = blocked();
        if (why) return { blocked: why };
        if (all(FOLLOWING).length === 0 && all(FOLLOW).length > 0) return { ok: true };
        return null;
    }, 8000);
    if (outcome && outcome.blocked) return done('blocked', outcome.blocked);
    if (outcome && outcome.ok) return done('unfollowed');
    return done('unsure', "the Following button didn't change");
    """#

    /** In your followers: search for the name, Remove next to it, then Remove again to confirm. */
    static let removeFollower = common + #"""
    await sleep(600);
    dismissNags();
    const target = username.toLowerCase();
    const hrefOf = (a) => (a.getAttribute('href') || '').split('?')[0].toLowerCase().replace(/\/+$/, '');
    const linksTo = () => {
        const found = Array.from(document.querySelectorAll('a[href]')).filter((a) => hrefOf(a) === '/' + target);
        return found.length ? found : null;
    };
    let links = await waitFor(linksTo, 4000);
    if (!links) {
        const scope = dialogs().length ? dialogs()[dialogs().length - 1] : document;
        const input = await waitFor(() => scope.querySelector(
            'input[placeholder="Search"], input[placeholder="Suchen"], input[aria-label="Search input"], input[type="search"], input[type="text"]'
        ), 12000);
        if (!input) return done('noSearch', bodyText().slice(0, 160));
        input.focus();
        const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
        setValue.call(input, username);
        input.dispatchEvent(new Event('input', { bubbles: true }));
        links = await waitFor(linksTo, 12000);
    }
    if (!links) return done('notInList', 'nobody by that name in your followers');
    // The smallest box around the name that has a Remove button: that person's row.
    let row = links[0];
    let button = null;
    for (let level = 0; level < 10 && row && row !== document.body; level++) {
        button = all(REMOVE, row)[0] || null;
        if (button) break;
        row = row.parentElement;
    }
    if (!button) return done('noButton', 'no Remove button next to the name');
    // Never anyone else's: the row may hold no other profile.
    const names = new Set(Array.from(row.querySelectorAll('a[href]')).map(hrefOf).filter((h) => /^\/[a-z0-9._]+$/.test(h)));
    if (names.size !== 1 || !names.has('/' + target)) return done('ambiguous', Array.from(names).slice(0, 4).join(' '));
    button.click();
    const confirm = await waitFor(() => {
        for (const dialog of dialogs().reverse()) {
            const inDialog = all(REMOVE, dialog).find((el) => el !== button);
            if (inDialog) return inDialog;
        }
        return null;
    }, 6000);
    if (confirm) confirm.click();
    const outcome = await waitFor(() => {
        const why = blocked();
        if (why) return { blocked: why };
        if (!document.contains(button) || !REMOVE.includes(text(button))) return { ok: true };
        return null;
    }, 8000);
    if (outcome && outcome.blocked) return done('blocked', outcome.blocked);
    if (outcome && outcome.ok) return done('removed');
    return done('unsure', "the Remove button didn't change");
    """#
}
