// Runs the page scripts KSocial uses on instagram.com (from PageScripts.swift)
// and the request watcher (from WebTransport.swift) against mock pages, so
// the JavaScript that ships is the JavaScript tested.
//
//   cd KSocialCore/Tests/PageScripts && npm install && npm test
const { JSDOM } = require('jsdom');
const assert = require('assert');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..', '..', '..');
const dedent = (s) => s.split('\n').map((l) => (l.startsWith('    ') ? l.slice(4) : l)).join('\n');
const swiftScript = (file, name) => {
  const src = fs.readFileSync(path.join(root, file), 'utf8');
  const m = src.match(new RegExp('static let ' + name + ' = (?:common \\+ )?#"""\n([\\s\\S]*?)\n    """#'));
  if (!m) throw new Error('no script ' + name + ' in ' + file);
  return dedent(m[1]);
};
const pageScripts = 'KSocialCore/Sources/KSocialCore/Clients/PageScripts.swift';
const common = swiftScript(pageScripts, 'common');
const scripts = {
  unfollow: common + '\n' + swiftScript(pageScripts, 'unfollow'),
  removeFollower: common + '\n' + swiftScript(pageScripts, 'removeFollower'),
};
const watchScript = swiftScript('KSocial/Data/WebTransport.swift', 'watchScript');


function page(url, html, setup) {
  const dom = new JSDOM(`<!DOCTYPE html><html><body>${html}</body></html>`, { url, runScripts: 'outside-only', pretendToBeVisual: true });
  const w = dom.window;
  if (setup) setup(w, w.document);
  return w;
}
async function run(w, name, args) {
  const fn = w.eval(`(async function(${Object.keys(args).join(',')}) {\n${scripts[name]}\n})`);
  const out = await fn(...Object.values(args));
  return JSON.parse(out);
}
const tests = [];
const test = (name, fn) => tests.push([name, fn]);

// --- unfollow ---------------------------------------------------------------

function profile(w, d, opts = {}) {
  const header = d.querySelector('header');
  const btn = d.getElementById('state');
  btn.addEventListener('click', () => {
    const sheet = d.createElement('div');
    sheet.setAttribute('role', 'dialog');
    sheet.innerHTML = `<div role="button">Add to close friends list</div><div role="button">Mute</div><div role="button" id="unf">Unfollow</div>`;
    d.body.appendChild(sheet);
    sheet.querySelector('#unf').addEventListener('click', () => {
      setTimeout(() => {
        sheet.remove();
        if (opts.block) {
          const b = d.createElement('div'); b.setAttribute('role', 'dialog');
          b.innerHTML = '<h3>Try Again Later</h3><p>We restrict certain activity to protect our community.</p><button>OK</button>';
          d.body.appendChild(b);
          return;
        }
        const finish = () => {
          btn.innerHTML = '<div>Follow Back</div>';
          if (opts.suggestions) header.insertAdjacentHTML('afterend', '<section><h4>Suggested for you</h4><button>Follow</button><button>Follow</button></section>');
          w.unfollowed = true;
        };
        if (opts.confirm) {
          const c = d.createElement('div'); c.setAttribute('role', 'dialog');
          c.innerHTML = '<p>Unfollow @bob?</p><button id="c2">Unfollow</button><button>Cancel</button>';
          d.body.appendChild(c);
          c.querySelector('#c2').addEventListener('click', () => { c.remove(); w.confirmed = true; finish(); });
        } else finish();
      }, 300);
    });
  });
}
const profileHTML = `<nav><a href="/">Home</a></nav><main><header><h2>bob</h2><ul><li><a href="/bob/followers/">12 followers</a></li><li><a href="/bob/following/">40 following</a></li></ul>
  <button id="state" type="button"><div>Following</div><span><svg aria-label="Down chevron icon"></svg></span></button><button>Message</button></header></main>`;

test('unfollows from the profile', async () => {
  const w = page('https://www.instagram.com/bob/?hl=en', profileHTML, (w, d) => profile(w, d, { suggestions: true }));
  const r = await run(w, 'unfollow', { username: 'bob' });
  assert.strictEqual(r.state, 'unfollowed', JSON.stringify(r));
  assert.ok(w.unfollowed);
});
test('confirms when Instagram asks a second time', async () => {
  const w = page('https://www.instagram.com/bob/', profileHTML, (w, d) => profile(w, d, { confirm: true }));
  const r = await run(w, 'unfollow', { username: 'Bob' });
  assert.strictEqual(r.state, 'unfollowed', JSON.stringify(r));
  assert.ok(w.confirmed);
});
test('notices a block', async () => {
  const w = page('https://www.instagram.com/bob/', profileHTML, (w, d) => profile(w, d, { block: true }));
  const r = await run(w, 'unfollow', { username: 'bob' });
  assert.strictEqual(r.state, 'blocked');
  assert.ok(r.detail.includes('Try Again Later'));
});
test('already not following', async () => {
  const w = page('https://www.instagram.com/bob/', '<header><button>Follow</button></header>');
  assert.strictEqual((await run(w, 'unfollow', { username: 'bob' })).state, 'notFollowing');
});
test('German labels', async () => {
  const w = page('https://www.instagram.com/bob/', '<header><button id="b">Abonniert</button></header>', (w, d) => {
    d.getElementById('b').addEventListener('click', () => {
      const s = d.createElement('div'); s.setAttribute('role', 'dialog');
      s.innerHTML = '<div role="button" id="n">Nicht mehr folgen</div>'; d.body.appendChild(s);
      s.querySelector('#n').addEventListener('click', () => { s.remove(); d.getElementById('b').textContent = 'Folgen'; });
    });
  });
  assert.strictEqual((await run(w, 'unfollow', { username: 'bob' })).state, 'unfollowed');
});
test('stays off other pages and login', async () => {
  let w = page('https://www.instagram.com/someoneelse/', profileHTML);
  assert.strictEqual((await run(w, 'unfollow', { username: 'bob' })).state, 'wrongPage');
  w = page('https://www.instagram.com/accounts/login/?next=%2Fbob%2F', '<form></form>');
  assert.strictEqual((await run(w, 'unfollow', { username: 'bob' })).state, 'loginRequired');
});
test('a missing account', async () => {
  const w = page('https://www.instagram.com/gone/', "<main><h2>Sorry, this page isn't available.</h2><a href='/'>Go back</a></main>");
  assert.strictEqual((await run(w, 'unfollow', { username: 'gone' })).state, 'noSuchAccount');
});
test('reports the requests Instagram made', async () => {
  const w = page('https://www.instagram.com/bob/', profileHTML, (w, d) => {
    profile(w, d);
    d.documentElement.setAttribute('data-ksocial-requests', JSON.stringify([{ m: 'POST', p: '/graphql/query', s: 200, n: 'usePolarisUnfollowMutation' }]));
  });
  const r = await run(w, 'unfollow', { username: 'bob' });
  assert.strictEqual(r.requests[0].n, 'usePolarisUnfollowMutation');
});

// --- remove follower --------------------------------------------------------

const row = (name) => `<div class="row"><a href="/${name}/"><img alt="${name}'s profile picture"></a><div><a href="/${name}/"><span>${name}</span></a><span>${name.toUpperCase()}</span></div><div><button class="rm">Remove</button></div></div>`;
function followers(w, d, opts = {}) {
  const list = d.getElementById('list');
  const wire = () => list.querySelectorAll('.rm').forEach((b) => b.addEventListener('click', () => {
    const c = d.createElement('div'); c.setAttribute('role', 'dialog');
    c.innerHTML = '<h3>Remove follower?</h3><p>Instagram won\'t tell them.</p><button id="ok">Remove</button><button>Cancel</button>';
    d.body.appendChild(c);
    c.querySelector('#ok').addEventListener('click', () => {
      c.remove();
      if (opts.block) { d.body.insertAdjacentHTML('beforeend', '<div role="dialog">Try Again Later</div>'); return; }
      b.textContent = 'Removed'; w.removed = b.closest('.row').querySelector('span').textContent;
    });
  }));
  wire();
  const input = d.querySelector('input');
  if (input) input.addEventListener('input', () => {
    setTimeout(() => {
      const q = input.value.toLowerCase();
      list.innerHTML = opts.everyone.filter((n) => n.includes(q)).map(row).join('');
      wire();
    }, 400);
  });
}
const followersPage = (shown) => `<div role="dialog"><h1>Followers</h1><input placeholder="Search" type="text"><div id="list">${shown.map(row).join('')}</div></div>`;

test('removes a follower found by searching', async () => {
  const everyone = ['anna', 'ben', 'zed', 'zedd'];
  const w = page('https://www.instagram.com/me/followers/?hl=en', followersPage(['anna', 'ben']), (w, d) => followers(w, d, { everyone }));
  const r = await run(w, 'removeFollower', { username: 'zed' });
  assert.strictEqual(r.state, 'removed', JSON.stringify(r));
  assert.strictEqual(w.removed, 'zed');
});
test('removes one already on screen', async () => {
  const w = page('https://www.instagram.com/me/followers/', followersPage(['anna', 'ben']), (w, d) => followers(w, d, { everyone: ['anna', 'ben'] }));
  const r = await run(w, 'removeFollower', { username: 'ben' });
  assert.strictEqual(r.state, 'removed');
  assert.strictEqual(w.removed, 'ben');
});
test('never removes someone else when the name has no button of its own', async () => {
  // Rows without buttons; one Remove button for the whole list.
  const html = `<div id="list"><div><a href="/anna/">anna</a></div><div><a href="/ben/">ben</a></div><button>Remove</button></div>`;
  const w = page('https://www.instagram.com/me/followers/', html);
  const r = await run(w, 'removeFollower', { username: 'ben' });
  assert.strictEqual(r.state, 'ambiguous', JSON.stringify(r));
});
test('says when the follower is not there', async () => {
  const w = page('https://www.instagram.com/me/followers/', followersPage(['anna']), (w, d) => followers(w, d, { everyone: ['anna'] }));
  const r = await run(w, 'removeFollower', { username: 'ghost' });
  assert.strictEqual(r.state, 'notInList');
});
test('notices a block when removing', async () => {
  const w = page('https://www.instagram.com/me/followers/', followersPage(['ben']), (w, d) => followers(w, d, { everyone: ['ben'], block: true }));
  const r = await run(w, 'removeFollower', { username: 'ben' });
  assert.strictEqual(r.state, 'blocked');
});


// --- the request watcher ------------------------------------------------------

test('the watcher notes the POSTs a page makes and changes nothing', async () => {
  const dom = new JSDOM('<!DOCTYPE html><html><body></body></html>', { url: 'https://www.instagram.com/bob/', runScripts: 'outside-only' });
  const w = dom.window;
  w.fetch = () => Promise.resolve({ status: 200, from: 'original' });
  w.eval(watchScript);
  w.eval(watchScript);
  const r = await w.fetch('/graphql/query', { method: 'POST', body: 'av=1&fb_api_req_friendly_name=usePolarisUnfollowMutation' });
  assert.strictEqual(r.from, 'original');
  await w.fetch('/api/v1/feed/');
  await w.fetch('https://graph.instagram.com/x', { method: 'POST' });
  const h = new w.Headers();
  h.set('X-FB-Friendly-Name', 'PolarisRemoveFollower');
  await w.fetch('/api/graphql', { method: 'POST', headers: h });
  await new Promise((done) => setTimeout(done, 10));
  const seen = JSON.parse(w.document.documentElement.getAttribute('data-ksocial-requests'));
  assert.deepStrictEqual(seen.map((s) => s.n), ['usePolarisUnfollowMutation', 'PolarisRemoveFollower']);
  const x = new w.XMLHttpRequest();
  x.open('POST', '/api/v1/x/');
  x.setRequestHeader('X-FB-Friendly-Name', 'Remove');
});

(async () => {
  let failed = 0;
  for (const [name, fn] of tests) {
    const started = Date.now();
    try { await fn(); console.log(`ok   ${name} (${Date.now() - started} ms)`); }
    catch (e) { failed++; console.log(`FAIL ${name}: ${e.message}`); }
  }
  console.log(failed ? `${failed} failed` : `all ${tests.length} passed`);
  process.exit(failed ? 1 : 0);
})();
