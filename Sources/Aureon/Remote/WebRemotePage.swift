import Foundation
import CryptoKit

/// The one page the phone sees. Everything is inline, nothing is fetched from anywhere else, and all text is set with textContent.
enum WebRemotePage {
    static let style = """
    :root{color-scheme:light dark;--bg:#f6f3ee;--ink:#1b1a18;--dim:#6d6962;--panel:#ebe6de;--gold:#a8853f}
    @media(prefers-color-scheme:dark){:root{--bg:#121110;--ink:#f1ede6;--dim:#9b958b;--panel:#1d1b19;--gold:#c9a75c}}
    *{box-sizing:border-box}
    body{margin:0 auto;max-width:480px;padding:20px;background:var(--bg);color:var(--ink);font:15px -apple-system,system-ui,sans-serif}
    h1{font:500 22px ui-serif,Georgia,serif;margin:14px 0 2px}
    h2{font:500 17px ui-serif,Georgia,serif;margin:24px 0 8px}
    .dim{color:var(--dim);margin:0}
    img{width:100%;aspect-ratio:1;object-fit:cover;border-radius:12px;background:var(--panel)}
    input[type=range]{width:100%;accent-color:var(--gold)}
    input[type=text],input[type=search]{width:100%;padding:12px;border:0;border-radius:10px;background:var(--panel);color:var(--ink);font:inherit}
    button{border:0;border-radius:999px;background:var(--panel);color:var(--ink);font:inherit;padding:12px 18px}
    .row{display:flex;gap:12px;justify-content:center;margin:12px 0}
    .main{background:var(--gold);color:#121110;min-width:110px}
    .times{display:flex;justify-content:space-between;font-size:12px;color:var(--dim)}
    ul{list-style:none;padding:0;margin:0}
    li{display:flex;gap:8px;align-items:center;border-bottom:1px solid var(--panel);padding:10px 0}
    li span{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    li.on span{color:var(--gold)}
    li button{padding:8px 12px;font-size:13px}
    """

    static let script = """
    'use strict';
    const $ = i => document.getElementById(i);
    let token = localStorage.getItem('aureon.token') || '', shown = '', coverURL = '', seeking = false, sliding = false;
    function headers(json) {
      const h = {'X-Aureon': '1'};
      if (token) h['Authorization'] = 'Bearer ' + token;
      if (json) h['Content-Type'] = 'application/json';
      return h;
    }
    function pairing(on) { $('pair').hidden = !on; $('player').hidden = on; }
    async function pair(code) {
      const r = await fetch('/api/pair', {method: 'POST', headers: headers(true), body: JSON.stringify({code: code, name: /iPad/.test(navigator.userAgent) ? 'iPad' : /iPhone/.test(navigator.userAgent) ? 'iPhone' : /Android/.test(navigator.userAgent) ? 'Android' : 'Browser'})});
      if (r.status === 429) { $('why').textContent = 'Too many tries. Wait a minute.'; return; }
      if (!r.ok) { $('why').textContent = 'That code did not work. Ask for a new one on the Mac.'; return; }
      token = (await r.json()).token;
      localStorage.setItem('aureon.token', token);
      pairing(false); refresh();
    }
    async function get(path) {
      const r = await fetch(path, {headers: headers(false)});
      if (r.status === 401) { token = ''; localStorage.removeItem('aureon.token'); pairing(true); throw new Error('unpaired'); }
      if (!r.ok) throw new Error('failed');
      return r;
    }
    async function send(cmd, extra) {
      await fetch('/api/cmd', {method: 'POST', headers: headers(true), body: JSON.stringify(Object.assign({cmd: cmd}, extra || {}))});
      setTimeout(refresh, 250);
    }
    const clock = s => Math.floor(s / 60) + ':' + String(Math.floor(s % 60)).padStart(2, '0');
    function row(title, sub, actions, on) {
      const li = document.createElement('li'), span = document.createElement('span');
      span.textContent = sub ? title + ' · ' + sub : title;
      if (on) li.className = 'on';
      li.appendChild(span);
      for (const a of actions) {
        const b = document.createElement('button');
        b.textContent = a[0]; b.addEventListener('click', a[1]); li.appendChild(b);
      }
      return li;
    }
    async function cover(id) {
      if (coverURL) URL.revokeObjectURL(coverURL);
      coverURL = ''; $('cover').removeAttribute('src');
      if (!id) return;
      try { coverURL = URL.createObjectURL(await (await get('/api/cover?id=' + encodeURIComponent(id))).blob()); $('cover').src = coverURL; } catch (e) {}
    }
    async function refresh() {
      if (!token) return;
      let s;
      try { s = await (await get('/api/state')).json(); $('lost').hidden = true; } catch (e) { $('lost').hidden = false; return; }
      $('title').textContent = s.title || 'Nothing queued';
      $('artist').textContent = [s.artist, s.album].filter(x => x).join(' · ');
      $('toggle').textContent = s.playing ? 'Pause' : 'Play';
      if (!seeking) { $('seek').max = s.duration || 1; $('seek').value = s.position; $('seek').disabled = !s.duration; }
      $('now').textContent = clock(s.position); $('end').textContent = s.duration ? clock(s.duration) : '';
      $('volbox').hidden = !s.hasVolume;
      if (!sliding) { $('volume').max = s.limit; $('volume').value = s.volume; }
      $('queue').replaceChildren(...s.queue.map(q => row(q.title, q.artist, [['Play', () => send('jump', {id: q.id})]], q.current)));
      if (s.id !== shown) { shown = s.id; cover(s.id); }
    }
    let wait = 0;
    function search() {
      clearTimeout(wait);
      wait = setTimeout(async () => {
        const q = $('q').value.trim();
        if (!q) { $('found').replaceChildren(); return; }
        try {
          const r = await (await get('/api/search?q=' + encodeURIComponent(q))).json();
          $('found').replaceChildren(...r.tracks.map(t => row(t.title, t.artist, [['Play', () => send('play', {id: t.id})], ['Queue', () => send('queue', {id: t.id})]], false)));
        } catch (e) {}
      }, 300);
    }
    $('go').addEventListener('click', () => pair($('code').value.trim()));
    $('toggle').addEventListener('click', () => send('toggle'));
    $('prev').addEventListener('click', () => send('previous'));
    $('next').addEventListener('click', () => send('next'));
    $('seek').addEventListener('input', () => { seeking = true; });
    $('seek').addEventListener('change', () => { seeking = false; send('seek', {value: Number($('seek').value)}); });
    $('volume').addEventListener('input', () => { sliding = true; });
    $('volume').addEventListener('change', () => { sliding = false; send('volume', {value: Number($('volume').value)}); });
    $('q').addEventListener('input', search);
    const given = /code=(\\d{8})/.exec(location.hash);
    if (given) history.replaceState(null, '', '/');
    pairing(!token);
    if (given && !token) pair(given[1]); else refresh();
    setInterval(() => { if (!document.hidden) refresh(); }, 1500);
    """

    static let html = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Aureon</title><style>\(style)</style></head><body>
    <section id="pair" hidden><h1>Pair with Aureon</h1><p class="dim">On the Mac: Rooms, Phone remote, Pair a phone.</p>
    <p><input id="code" type="text" inputmode="numeric" maxlength="8" placeholder="8-digit code"></p>
    <button id="go" class="main">Pair</button><p id="why" class="dim"></p></section>
    <main id="player" hidden><p id="lost" class="dim" hidden>Cannot reach the Mac.</p>
    <img id="cover" alt=""><h1 id="title"></h1><p id="artist" class="dim"></p>
    <input id="seek" type="range" min="0" max="1" step="1" value="0" aria-label="Position"><div class="times"><span id="now"></span><span id="end"></span></div>
    <div class="row"><button id="prev">Previous</button><button id="toggle" class="main">Play</button><button id="next">Next</button></div>
    <div id="volbox" hidden><p class="dim">Volume</p><input id="volume" type="range" min="0" max="1" step="0.01" value="0" aria-label="Volume"></div>
    <h2>Library</h2><input id="q" type="search" placeholder="Search"><ul id="found"></ul>
    <h2>Queue</h2><ul id="queue"></ul></main>
    <script>\(script)</script></body></html>
    """

    private static func digest(_ s: String) -> String { "'sha256-" + Data(SHA256.hash(data: Data(s.utf8))).base64EncodedString() + "'" }

    static var contentSecurityPolicy: String {
        "default-src 'none'; script-src \(digest(script)); style-src \(digest(style)); img-src blob:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    }

    static var reply: HTTPReply {
        HTTPReply(headers: [("Content-Type", "text/html; charset=utf-8"), ("Content-Security-Policy", contentSecurityPolicy), ("Referrer-Policy", "no-referrer"), ("Cache-Control", "no-store")],
                  body: Data(html.utf8))
    }
}
