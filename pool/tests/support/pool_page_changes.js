// The places where the pool's two pages differ from the pages live since 24 December 2026:
// [as it is now, as it is live]. Taken back in this order, each page is the live page byte for
// byte (shear_pool_pages.test.js). Written by the edit that made the change: the tag box switched
// off with its notice (the Owner's ruling of 25 December 2026), and the miner page as that notice.
// And one line of the pool page's script: the pool's speed is the pool's own or a dash, never the
// chain's (the live page showed the chain's speed where the pool gave none, which the pool of this
// update does from each start until its first quarter hour). And the label of the count on the
// pool page: it is the connections (the Owner's card B-1 of 26 December 2026).
export const PAGE_CHANGES = {
 "index.html": [
  [
   "<dt>Connections</dt><dd id=\"s-miners\">",
   "<dt>Miners online</dt><dd id=\"s-miners\">"
  ],
  [
   "$('s-rate').textContent = rate(s.poolHashrate);",
   "$('s-rate').textContent = rate(s.poolHashrate != null ? s.poolHashrate : s.hashrate);"
  ],
  [
   "      <p class=\"w soon\" id=\"tag-soon\">Available in release 11.4</p>\n      <p class=\"m\" id=\"tag-help\">Until then this page shows the pool as a whole. Your miner keeps mining and your rewards are in your wallet.</p>\n",
   "      <p class=\"m\" id=\"tag-help\">In your wallet, open Flux and copy the worker tag. Never paste a pay code or a key here.</p>\n"
  ],
  [
   "<input id=\"tag\" type=\"text\" maxlength=\"32\" autocapitalize=\"off\" autocomplete=\"off\" spellcheck=\"false\" aria-describedby=\"tag-soon tag-help\" disabled/><button class=\"b\" type=\"submit\" id=\"tag-go\" disabled>",
   "<input id=\"tag\" type=\"text\" maxlength=\"32\" autocapitalize=\"off\" autocomplete=\"off\" spellcheck=\"false\" aria-describedby=\"tag-help\"/><button class=\"b\" type=\"submit\" id=\"tag-go\">"
  ],
  [
   "    <p>Looking up one miner by its worker tag comes back with release 11.4.</p>\n",
   "    <p>Type the worker tag from your wallet to see your speed and your shares.</p>\n"
  ],
  [
   ".pp .b.o{background:transparent;color:var(--t);height:48px;padding:0 22px}.pp .b[disabled]{opacity:.6;cursor:default}\n.pp input[disabled]{opacity:.6;cursor:not-allowed;border-color:var(--l);color:var(--m)}.pp .soon{font-weight:600}",
   ".pp .b.o{background:transparent;color:var(--t);height:48px;padding:0 22px}.pp .b[disabled]{opacity:.6;cursor:default}"
  ]
 ],
 "miner.html": [
  [
   "</main>\n",
   "</main>\n<script>\n(function () {\n  var $ = function (id) { return document.getElementById(id); };\n  var num = function (v) { var n = Number(v); return v == null || !isFinite(n) ? '\\u2013' : Math.floor(n).toLocaleString('en-GB'); };\n  function rate(v) {\n    var x = Number(v); if (v == null || !isFinite(x) || x < 0) return '\\u2013';\n    var u = ['Rho/s', 'kRho/s', 'MRho/s', 'GRho/s', 'TRho/s'], i = 0;\n    while (x >= 1000 && i < u.length - 1) { x /= 1000; i += 1; }\n    return (x >= 100 || i === 0 ? x.toFixed(0) : x.toFixed(1)) + ' ' + u[i];\n  }\n  function ago(at, now) {\n    at = Number(at); if (!(at > 0)) return '\\u2013';\n    var m = Math.floor(Math.max(0, now - at) / 60000);\n    if (m < 1) return 'just now';\n    if (m < 60) return m + ' min ago';\n    var h = Math.floor(m / 60); if (h < 48) return h + (h === 1 ? ' hour ago' : ' hours ago');\n    return Math.floor(h / 24) + ' days ago';\n  }\n  function good(t) { return /^[A-Za-z0-9_-]{1,32}$/.test(t) && !/^(she1|shear1|ssa1|shc1|shp1|shv1)/i.test(t) && !/^[0-9a-f]{32}$/i.test(t); }\n\n  var serverAhead = 0, shown = '', turn = 0;\n  function say(h, t, stats) { $('mine-head').textContent = h; $('mine-text').textContent = t; $('mine-stats').hidden = !stats; }\n  function look(first) {\n    var tag = shown, my = ++turn; if (!tag) return;\n    fetch('/api/miner/' + encodeURIComponent(tag), { cache: 'no-store' }).then(function (r) { if (r.status !== 404 && !r.ok) throw new Error('miner'); return r.json(); }).then(function (d) {\n      if (my !== turn || tag !== shown) return;\n      if (!d || d.ok !== true || !(Number(d.lastSeen) > 0 || d.connected)) { say('No miner found with that tag', 'Check the tag in your wallet. A new miner shows up here after it connects.', false); return; }\n      var now = Date.now() + serverAhead;\n      $('m-rate').textContent = rate(d.hashrate); $('m-ok').textContent = num(d.accepted); $('m-late').textContent = num(d.stale); $('m-no').textContent = num(d.refused); $('m-con').textContent = num(d.connections);\n      say(d.connected ? 'Your miner is connected' : 'Your miner is not connected', d.connected ? 'Quiet spells are normal on a small machine.' : 'Last seen ' + ago(d.lastSeen, now) + '. Check that it is running.', true);\n    }).catch(function () { if (my === turn && first) say('No answer from the pool just now', 'This page tries again by itself.', false); first = false; });\n  }\n\n  function open() {\n    var m = /^#tag=([^&]*)$/.exec(location.hash), t = ''; try { t = m ? decodeURIComponent(m[1]) : ''; } catch (e) { t = ''; }\n    turn += 1; shown = ''; $('mine-stats').hidden = true;\n    if (!good(t)) { say('No worker tag', 'Go back to the pool page and type the worker tag from your wallet.', false); return; }\n    shown = t; $('m-tag').textContent = t; look(true);\n  }\n  window.addEventListener('hashchange', open);\n  setInterval(function () { if (shown && !document.hidden) look(false); }, 30000); open();\n})();\n</script>\n"
  ],
  [
   "  <section class=\"hero\" style=\"padding-bottom:28px\"><p><a href=\"/\">Back to the pool</a></p><h1 id=\"mine-head\">Your miner</h1><p class=\"w\" id=\"mine-text\" role=\"status\" style=\"font-weight:600\">Available in release 11.4</p><p class=\"m\">Until then this page shows no figures for one miner, whatever worker tag a link or an address carries. Your miner keeps mining and your rewards are in your wallet.</p></section>\n",
   "  <section class=\"hero\" style=\"padding-bottom:28px\"><p><a href=\"/\">Back to the pool</a></p><h1 id=\"mine-head\">Your miner</h1><p id=\"mine-text\" role=\"status\">Asking the pool</p></section>\n  <section class=\"card\" id=\"mine-stats\" hidden><dl class=\"stats\">\n    <div><dt>Speed, last 6 hours</dt><dd id=\"m-rate\"></dd></div><div><dt>Shares accepted</dt><dd id=\"m-ok\"></dd></div>\n    <div><dt>Late</dt><dd id=\"m-late\"></dd></div><div><dt>Refused</dt><dd id=\"m-no\"></dd></div><div><dt>Connections now</dt><dd id=\"m-con\"></dd></div>\n  </dl><p class=\"m\">Worker tag: <span id=\"m-tag\" style=\"overflow-wrap:anywhere\"></span>. Anyone who knows it can open this page, so keep it to yourself.</p></section>\n"
  ]
 ]
};
