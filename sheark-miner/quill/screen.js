// The miner's live window. It draws only figures it was given. A missing figure is left
// out. Temperature is left out until a reading is given. Speeds are Rho/s.
// The claim tag, the pickup key, a secret, and the machine's own address are refused.
// A pool block stays "Sentinels committing your block" until a later job's prev is the
// block this miner found. That job's prev is the block the pool is building on.

import { blockWork, shareFloorTier, shareTopTier, tierWork } from '../../crypto/qr/share_dag.js';
import { pickTier } from '../../sentinel/src/solo.js';

const PRIVATE_KEYS = new Set(['claimKey', 'pickupKey', 'secret', 'commitment', 's', 'machineAddress', 'sharesPath']);
const NOTICE_MS = 30_000;
const OPEN_MS = 180_000;
const MAX_WORK_BITS = 62;

export function rateText(n) {
  if (typeof n !== 'number' || !Number.isFinite(n)) return null;
  if (n >= 1000) return `${(n / 1000).toFixed(1)} kRho/s`;
  return `${n.toFixed(1)} Rho/s`;
}

function two(n) {
  return String(n).padStart(2, '0');
}

function durationText(ms) {
  const s = Math.floor(Math.max(0, ms) / 1000);
  const d = Math.floor(s / 86_400);
  const h = Math.floor((s % 86_400) / 3_600);
  const m = Math.floor((s % 3_600) / 60);
  const sec = s % 60;
  if (d > 0) return `${d}d${two(h)}h${two(m)}m`;
  if (h > 0) return `${h}h${two(m)}m${two(sec)}s`;
  if (m > 0) return `${m}m${two(sec)}s`;
  return `${sec}s`;
}

function clockText(date) {
  return `${two(date.getUTCHours())}:${two(date.getUTCMinutes())}:${two(date.getUTCSeconds())}`;
}

function scrub(text) {
  return String(text)
    .replace(/\/home\/[^\s]+/g, 'a file')
    .replace(/\/Users\/[^\s]+/g, 'a file')
    .replace(/[A-Za-z]:\\Users\\[^\s]+/g, 'a file')
    .replace(/\\Users\\[^\s]+/g, 'a file');
}

// A tag-shaped word is left out of the window. It is never a reason to stop.
export function hideTagText(text) {
  return String(text).replace(/shc1|shp1/ig, '');
}

function assertPublic(value, key) {
  if (key && PRIVATE_KEYS.has(key)) throw new Error('sheark_screen_private');
  if (typeof value === 'string') return hideTagText(value);
  if (Array.isArray(value)) {
    for (let i = 0; i < value.length; i += 1) {
      const next = assertPublic(value[i], null);
      if (typeof next === 'string') value[i] = next;
    }
    return;
  }
  if (value && typeof value === 'object' && !(value instanceof Date) && !Buffer.isBuffer(value)) {
    for (const [k, v] of Object.entries(value)) {
      const next = assertPublic(v, k);
      if (typeof next === 'string') value[k] = next;
    }
  }
}

// One short line, with control codes taken out, for anything a pool or a node said.
export function publicLine(text) {
  const flat = scrub(hideTagText(text ?? '')).replace(/\p{Cc}/gu, '');
  const one = flat.replace(/\s+/g, ' ').trim();
  return one.length > 60 ? one.slice(0, 60) : one;
}

function reasonText(reason) {
  const clean = publicLine(reason);
  if (clean === 'share_work') return 'the work was not enough';
  if (clean === 'share_stale' || clean === 'job_stale') return 'the chain had moved on';
  if (clean === 'job_unknown') return 'that job is gone';
  return clean;
}

function group(n) {
  return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
}

// A big difficulty stays short: 33554432 is 33.6 M, and 159991272 is 160.0 M.
export function workText(n) {
  let v = n;
  if (typeof v !== 'bigint') {
    if (typeof v !== 'number' || !Number.isFinite(v)) return null;
    v = BigInt(Math.trunc(v));
  }
  if (v < 0n) return null;
  const million = 1_000_000n;
  const thousand = 1_000n;
  if (v >= million) return `${oneDecimal(v, million)} M`;
  if (v >= thousand) return `${oneDecimal(v, thousand)} k`;
  return group(v);
}

function oneDecimal(n, unit) {
  const scaled = (n * 10n + unit / 2n) / unit;
  return `${scaled / 10n}.${scaled % 10n}`;
}

function minuteText(ms) {
  const minutes = Math.round(ms / 60_000);
  if (minutes >= 60) {
    const h = Math.floor(minutes / 60);
    const m = minutes % 60;
    return m === 0 ? `${h}h` : `${h}h ${m}m`;
  }
  return `${minutes}m`;
}

export function terminalKind(platform, env = {}) {
  if (platform !== 'win32') return 'linux';
  if (env.WT_SESSION || env.TERM_PROGRAM === 'vscode') return 'windows-terminal';
  return 'windows-cmd';
}

function modeText(mode) {
  if (mode === 'jit-full') return 'fast mode (jit-full)';
  if (mode === 'jit') return 'light mode (jit)';
  if (typeof mode === 'string' && mode.length > 0) return `hash mode ${mode}`;
  return null;
}

export function pagesText(pages) {
  if (!pages || typeof pages !== 'object') return null;
  if (typeof pages.datasetLarge !== 'number') return null;
  return pages.datasetLarge > 0 ? 'large pages on' : 'large pages off';
}

function windowRate(samples, windowMs) {
  if (samples.length < 2) return null;
  const last = samples[samples.length - 1];
  let from = samples[0];
  if (windowMs != null) {
    const cut = last.t - windowMs;
    for (const s of samples) {
      if (s.t <= cut) from = s;
    }
  }
  if (last.t <= from.t) return null;
  return ((last.hashes - from.hashes) * 1000) / (last.t - from.t);
}

function wrap(text, columns) {
  const width = Math.max(1, columns);
  const raw = String(text);
  if (raw.length <= width) return [raw];
  const words = raw.split(' ');
  const lines = [];
  let cur = '';
  const pushToken = (token) => {
    if (token.length <= width) {
      lines.push(token);
      return;
    }
    for (let i = 0; i < token.length; i += width) lines.push(token.slice(i, i + width));
  };
  for (const word of words) {
    if (word.length > width) {
      if (cur) lines.push(cur);
      cur = '';
      pushToken(word);
      continue;
    }
    const next = cur ? `${cur} ${word}` : word;
    if (next.length > width) {
      if (cur) lines.push(cur);
      cur = word;
    } else {
      cur = next;
    }
  }
  if (cur) lines.push(cur);
  return lines.length ? lines : [''];
}

function idText(id) {
  if (Buffer.isBuffer(id)) return id.toString('hex');
  if (typeof id === 'string' && /^[0-9a-fA-F]{2,}$/.test(id)) return id.toLowerCase();
  return null;
}

function timeMsOf(value) {
  if (typeof value === 'bigint') {
    const n = Number(value);
    return Number.isSafeInteger(n) ? n : null;
  }
  if (typeof value === 'number' && Number.isSafeInteger(value)) return value;
  if (typeof value === 'string' && /^[0-9]+$/.test(value)) {
    const n = Number(value);
    return Number.isSafeInteger(n) ? n : null;
  }
  return null;
}

function workOf(bits) {
  if (!Number.isInteger(bits) || bits < 0 || (bits >>> 16) > MAX_WORK_BITS) return null;
  return blockWork(bits);
}

function expectMs(work, rate) {
  const per = BigInt(Math.round(rate));
  if (per <= 0n || typeof work !== 'bigint') return null;
  const ms = Number((work * 1000n) / per);
  return Number.isFinite(ms) ? ms : null;
}

function listText(block) {
  if (block.phase === 'built-on') return 'Committed to the chain: the next block is being built on yours';
  if (block.phase === 'committed') {
    const height = block.committedHeight ?? block.height;
    return `Committed to the chain at height ${group(height)}`;
  }
  if (block.phase === 'lost') {
    const height = block.committedHeight ?? block.height;
    let line = `Another miner's block was committed at height ${group(height)}`;
    if (block.shareCounts === true) line += ', your share still counts';
    if (block.shareCounts === false) line += ', your share does not count';
    return line;
  }
  if (block.phase === 'unconfirmed') return 'sent, not confirmed here';
  return 'Sentinels committing your block';
}

function noticeStep(block) {
  if (block.phase === 'unconfirmed' || block.phase === 'committing') return 'Sentinels committing your block';
  return listText(block);
}

function threadSummary(rates) {
  if (!Array.isArray(rates)) return null;
  const nums = rates.filter((n) => typeof n === 'number' && Number.isFinite(n)).sort((a, b) => a - b);
  if (nums.length === 0) return null;
  const low = nums[0];
  const high = nums[nums.length - 1];
  const mid = nums[Math.floor((nums.length - 1) / 2)];
  return `per thread   low ${rateText(low)}   middle ${rateText(mid)}   high ${rateText(high)}`;
}

export function plainStatus(s) {
  const rate = rateText(s.rate);
  const head = rate == null ? '' : `${rate}, `;
  if (Object.hasOwn(s, 'accepted')) {
    const left = Number.isInteger(s.left) ? `, ${s.left} sealed secrets left for your wallet` : '';
    return `${head}${s.accepted} shares taken, ${s.stale} too late, ${s.refused} refused${left}`;
  }
  const tip = s.tip == null ? 'none: no node answers' : String(s.tip);
  const blocks = `${s.blocks} ${s.blocks === 1 ? 'block' : 'blocks'}`;
  return `${head}${s.shares} shares, ${blocks}, ${s.refused} refused, tip ${tip}`;
}

export function openScreen({
  columns = 80,
  rows = 24,
  theme = 'dark',
  terminal = 'linux',
  plain = false,
  noColor = false,
  now = () => new Date(),
} = {}) {
  const startedAt = now();
  const state = {
    columns,
    rows,
    theme,
    terminal,
    plain,
    noColor,
    version: null,
    network: null,
    worker: null,
    threads: null,
    cpus: null,
    processor: null,
    hashMode: null,
    pages: null,
    memoryUsed: null,
    temperature: null,
    threadRates: null,
    pool: null,
    node: null,
    bits: null,
    jobTimeMs: null,
    answerMs: null,
    workHeight: null,
    samples: [],
    events: [],
    shareTimes: [],
    accepted: 0,
    stale: 0,
    refused: 0,
    blocks: [],
    best: null,
    openedAt: null,
    nextMinute: 0,
    newBlocks: null,
    tipHeight: undefined,
    bellSent: false,
    needsClear: false,
  };

  function layoutOf() {
    if (state.plain || state.noColor) return 'plain';
    if (state.columns < 60 || state.rows < 24) return 'small';
    if (state.columns < 78) return 'stacked';
    return 'wide';
  }

  function pushEvent(text) {
    state.events.push({ at: now(), text });
    if (state.events.length > 10) state.events.shift();
  }

  function shown(block, t) {
    if (block.phase === 'committing' || block.phase === 'unconfirmed') return t - block.at.getTime() < OPEN_MS;
    const from = block.confirmedAt || block.at;
    return t - from.getTime() < NOTICE_MS;
  }

  function activeBlock() {
    const t = now().getTime();
    for (let i = state.blocks.length - 1; i >= 0; i--) {
      if (shown(state.blocks[i], t)) return state.blocks[i];
    }
    return null;
  }

  function hashesAt(t) {
    let found = null;
    for (const s of state.samples) {
      if (s.t <= t) found = s;
      else break;
    }
    return found;
  }

  // A full minute, counted from the first sample. A tick inside it is not a speed.
  function closeFullMinutes() {
    if (state.samples.length < 2 || state.openedAt == null) return;
    const last = state.samples[state.samples.length - 1].t;
    const start = state.openedAt;
    let k = state.nextMinute;
    while (start + (k + 1) * 60_000 <= last) {
      const t0 = start + k * 60_000;
      const a = hashesAt(t0);
      const b = hashesAt(t0 + 60_000);
      if (a && b) {
        const rate = ((b.hashes - a.hashes) * 1000) / 60_000;
        if (rate > 0 && (state.best === null || rate > state.best)) state.best = rate;
      }
      k += 1;
    }
    state.nextMinute = k;
  }

  function nowRate() {
    if (state.samples.length < 2 || state.openedAt == null) return null;
    const last = state.samples[state.samples.length - 1].t;
    if (last - state.openedAt < 10_000) return null;
    return windowRate(state.samples, 10_000);
  }

  function averageGap() {
    if (state.shareTimes.length < 2) return null;
    let sum = 0;
    for (let i = 1; i < state.shareTimes.length; i++) sum += state.shareTimes[i] - state.shareTimes[i - 1];
    return sum / (state.shareTimes.length - 1);
  }

  function rates() {
    return {
      now: nowRate(),
      minute: windowRate(state.samples, 60_000),
      fifteen: windowRate(state.samples, 15 * 60_000),
      since: windowRate(sinceSamples(), null),
      best: state.best,
    };
  }

  function speedRate(r) {
    if (r.now != null && r.now > 0) return r.now;
    if (r.since != null && r.since > 0) return r.since;
    return null;
  }

  function glyphs() {
    if (state.terminal === 'windows-cmd') {
      return {
        tl: '+', tr: '+', bl: '+', br: '+', h: '-', v: '|',
        gtl: '+', gtr: '+', gbl: '+', gbr: '+', gh: '=', gv: '|',
      };
    }
    return {
      tl: '╭', tr: '╮', bl: '╰', br: '╯', h: '─', v: '│',
      gtl: '╔', gtr: '╗', gbl: '╚', gbr: '╝', gh: '═', gv: '║',
    };
  }

  function seal(spans, pin = false, dropFirst = false) {
    const w = state.columns;
    const out = spans.map((s) => ({ t: s.t, role: s.role, ratio: s.ratio }));
    let len = out.reduce((n, s) => n + s.t.length, 0);
    if (len < w) out.push({ t: ' '.repeat(w - len), role: 'frame' });
    else if (len > w) {
      let over = len - w;
      for (let i = out.length - 1; i >= 0 && over > 0; i -= 1) {
        const cut = Math.min(over, out[i].t.length);
        out[i] = { ...out[i], t: out[i].t.slice(0, out[i].t.length - cut) };
        over -= cut;
      }
    }
    return { text: out.map((s) => s.t).join(''), spans: out, pin, dropFirst };
  }

  function spreadText(left, right, inner) {
    const l = left || '';
    const r = right || '';
    if (!r) return l.length > inner ? null : l;
    if (l.length + 1 + r.length > inner) return null;
    return l + ' '.repeat(inner - l.length - r.length) + r;
  }

  function pushWrapped(rows, g, text, w) {
    const inner = Math.max(1, contentWidth(w));
    for (const part of wrap(String(text), inner)) rows.push(seal(textRowSpans(g, part, w)));
  }

  function expandRows(rows, w) {
    const inner = Math.max(1, contentWidth(w));
    const out = [];
    const list = rows.length ? rows : [{ text: '' }];
    for (const row of list) {
      if (row.kind === 'stale') {
        out.push(row);
        continue;
      }
      if (row.text == null && row.label != null) {
        const label = String(row.label);
        const value = String(row.value ?? '');
        if (label.length + 1 + value.length <= inner) {
          out.push(row);
          continue;
        }
        const wrapped = wrap(`${label} ${value}`.trim(), inner);
        for (const text of wrapped) out.push({ text, role: row.role, pin: row.pin, drop: row.drop });
        continue;
      }
      for (const text of wrap(String(row.text ?? ''), inner)) out.push({ ...row, text });
    }
    return out;
  }

  function topSpans(g, title, w) {
    const left = `${g.tl}${g.h} ${title} `;
    const dashes = w - left.length - 1;
    if (dashes < 0) {
      return [{ t: left.slice(0, Math.max(0, w - 1)), role: 'frame' }, { t: g.tr, role: 'frame' }];
    }
    return [
      { t: `${g.tl}${g.h} `, role: 'frame' },
      { t: title, role: 'title' },
      { t: ` ${g.h.repeat(dashes)}${g.tr}`, role: 'frame' },
    ];
  }

  function botSpans(g, w) {
    return [{ t: g.bl + g.h.repeat(Math.max(0, w - 2)) + g.br, role: 'frame' }];
  }

  function contentWidth(w) {
    return Math.max(0, w - 4);
  }

  function textRowSpans(g, text, w, role = 'value') {
    const inner = contentWidth(w);
    let body = String(text);
    if (body.length > inner) body = body.slice(0, inner);
    return [
      { t: `${g.v} `, role: 'frame' },
      { t: body, role },
      { t: ' '.repeat(inner - body.length), role: 'frame' },
      { t: ` ${g.v}`, role: 'frame' },
    ];
  }

  function kvSpans(g, label, value, w, valueRole = 'value') {
    const inner = contentWidth(w);
    const l = String(label);
    const v = String(value);
    if (l.length + 1 + v.length > inner) return textRowSpans(g, `${l} ${v}`, w, 'label');
    return [
      { t: `${g.v} `, role: 'frame' },
      { t: l, role: 'label' },
      { t: ' '.repeat(inner - l.length - v.length), role: 'frame' },
      { t: v, role: valueRole },
      { t: ` ${g.v}`, role: 'frame' },
    ];
  }

  function rowSpans(g, row, w) {
    if (row.kind === 'stale') {
      const label = 'stale / refused';
      const a = String(state.stale);
      const b = String(state.refused);
      const inner = contentWidth(w);
      const gap = inner - label.length - a.length - 3 - b.length;
      if (gap < 1) return kvSpans(g, label, `${a} / ${b}`, w, 'value');
      return [
        { t: `${g.v} `, role: 'frame' },
        { t: label, role: 'label' },
        { t: ' '.repeat(gap), role: 'frame' },
        { t: a, role: 'warn' },
        { t: ' / ', role: 'label' },
        { t: b, role: 'bad' },
        { t: ` ${g.v}`, role: 'frame' },
      ];
    }
    if (row.text != null) return textRowSpans(g, row.text, w, row.role || 'value');
    return kvSpans(g, row.label, row.value, w, row.role || 'value');
  }

  function box(g, title, rows, w) {
    const lines = [seal(topSpans(g, title, w))];
    for (const row of expandRows(rows, w)) lines.push(seal(rowSpans(g, row, w), row.pin === true, row.drop === true));
    lines.push(seal(botSpans(g, w)));
    return lines;
  }

  function pair(g, leftTitle, leftRows, rightTitle, rightRows) {
    const leftW = Math.floor((state.columns - 2) / 2);
    const rightW = state.columns - 2 - leftW;
    const left = expandRows(leftRows, leftW);
    const right = expandRows(rightRows, rightW);
    const n = Math.max(left.length, right.length, 1);
    const gap = { t: '  ', role: 'frame' };
    const lines = [seal([...topSpans(g, leftTitle, leftW), gap, ...topSpans(g, rightTitle, rightW)])];
    for (let i = 0; i < n; i += 1) {
      const L = rowSpans(g, left[i] || { text: '' }, leftW);
      const R = rowSpans(g, right[i] || { text: '' }, rightW);
      lines.push(seal([...L, gap, ...R]));
    }
    lines.push(seal([...botSpans(g, leftW), gap, ...botSpans(g, rightW)]));
    return lines;
  }

  function workHeight() {
    if (Number.isInteger(state.workHeight)) return state.workHeight;
    if (Number.isInteger(state.tipHeight)) return state.tipHeight;
    return null;
  }

  function stateWord(block) {
    if (block.phase === 'built-on' || block.phase === 'committed') return 'committed to the chain';
    if (block.phase === 'lost') return "another miner's block";
    if (block.phase === 'unconfirmed') return 'sent, not confirmed here';
    return 'committing';
  }

  const BARS = '▁▂▃▄▅▆▇█';

  function hourSlots(samples) {
    const slots = Array.from({ length: 60 }, () => ({ ch: ' ', ratio: 0 }));
    if (samples.length < 2) return slots;
    const last = samples[samples.length - 1];
    const start = last.t - 60 * 60_000;
    const bins = Array(60).fill(0);
    let best = 0;
    for (let i = 1; i < samples.length; i += 1) {
      const a = samples[i - 1];
      const b = samples[i];
      if (b.t <= a.t) continue;
      const rate = ((b.hashes - a.hashes) * 1000) / (b.t - a.t);
      const idx = Math.min(59, Math.floor((b.t - start - 1) / 60_000));
      if (idx < 0) continue;
      if (rate > bins[idx]) bins[idx] = rate;
      if (rate > best) best = rate;
    }
    if (!(best > 0)) return slots;
    for (let i = 0; i < 60; i += 1) {
      if (!(bins[i] > 0)) continue;
      const ratio = bins[i] / best;
      const level = Math.max(1, Math.min(8, Math.ceil(ratio * 8)));
      slots[i] = { ch: BARS[level - 1], ratio };
    }
    return slots;
  }

  function headerLines(g, withMachine) {
    const w = state.columns;
    const inner = contentWidth(w);
    const left = [];
    if (state.network === 'regtest') left.push('test chain');
    if (state.version) left.push(`v${state.version}`);
    if (state.worker) left.push(`worker ${state.worker}`);
    const right = `running ${durationText(now().getTime() - startedAt.getTime())}`;
    const rows = [];
    let modePacked = false;
    if (withMachine) {
      const extra = [modeText(state.hashMode), pagesText(state.pages)].filter(Boolean);
      const base = left.join('  ');
      // One space makes "large pages on" read as part of "running". Keep two, and
      // leave the mode off this line when the window cannot hold that gap.
      for (let drop = 0; drop <= extra.length; drop += 1) {
        const kept = extra.slice(drop);
        const text = kept.length ? `${base} ${kept.join(' ')}`.trim() : base;
        if (text.length + 2 + right.length > inner) continue;
        const packed = spreadText(text, right, inner);
        if (packed == null) continue;
        rows.push({ text: packed });
        modePacked = true;
        break;
      }
    }
    if (!modePacked) {
      const spread = spreadText(left.join('   '), right, inner);
      if (spread == null) {
        if (left.length) rows.push({ text: left.join('   ') });
        rows.push({ text: right });
      } else rows.push({ text: spread });
    }
    if (withMachine) rows.push(...(modePacked ? machineIdentityRows() : machineRows()));
    return box(g, 'SHEARK MINER', rows, w);
  }

  function speedLines(g, r, blank) {
    const w = state.columns;
    const rows = [];
    if (r.now != null || r.best != null) {
      const left = [];
      if (r.now != null) left.push({ t: rateText(r.now), role: 'now' }, { t: ' now', role: 'label' });
      const right = [];
      if (r.best != null) right.push({ t: 'best ', role: 'label' }, { t: rateText(r.best), role: 'value' });
      const leftLen = left.reduce((n, s) => n + s.t.length, 0);
      const rightLen = right.reduce((n, s) => n + s.t.length, 0);
      const inner = [...left];
      const gap = w - 4 - leftLen - rightLen;
      if (gap > 0) inner.push({ t: ' '.repeat(gap), role: 'frame' });
      if (rightLen && gap > 0) inner.push(...right);
      rows.push(seal([{ t: `${g.v} `, role: 'frame' }, ...inner, { t: ` ${g.v}`, role: 'frame' }]));
    }
    const bits = [];
    if (r.minute != null) bits.push(`1 min ${rateText(r.minute)}`);
    if (r.fifteen != null) bits.push(`15 min ${rateText(r.fifteen)}`);
    if (r.since != null) bits.push(`since start ${rateText(r.since)}`);
    const threadCount = state.threads != null ? `${state.threads} threads` : '';
    if (bits.length || threadCount) {
      const spread = spreadText(bits.join('    '), threadCount, contentWidth(w));
      if (spread == null) {
        if (bits.length) pushWrapped(rows, g, bits.join('    '), w);
        if (threadCount && blank) pushWrapped(rows, g, threadCount, w);
      } else rows.push(seal(textRowSpans(g, spread, w)));
    }
    if (state.samples.length >= 2) {
      if (blank) rows.push(seal(textRowSpans(g, '', w)));
      const innerW = contentWidth(w);
      const slots = hourSlots(state.samples);
      const label = ' last hour';
      const withLabel = innerW >= slots.length + label.length;
      const body = !withLabel && slots.length > innerW ? slots.slice(slots.length - innerW) : slots;
      const spans = [{ t: `${g.v} `, role: 'frame' }];
      for (const slot of body) spans.push({ t: slot.ch, role: slot.ch === ' ' ? 'frame' : 'bar', ratio: slot.ratio });
      let used = body.length;
      if (withLabel) {
        spans.push({ t: label, role: 'label' });
        used += label.length;
      }
      if (used < innerW) spans.push({ t: ' '.repeat(innerW - used), role: 'frame' });
      spans.push({ t: ` ${g.v}`, role: 'frame' });
      rows.push(seal(spans));
    }
    const threads = threadSummary(state.threadRates);
    if (threads) pushWrapped(rows, g, threads, w);
    if (!rows.length) return [];
    return [seal(topSpans(g, 'SPEED', w)), ...rows, seal(botSpans(g, w))];
  }

  function goldBar(g, w, bottom) {
    const a = bottom ? g.gbl : g.gtl;
    const c = bottom ? g.gbr : g.gtr;
    return seal([{ t: a + g.gh.repeat(Math.max(0, w - 2)) + c, role: 'gold' }], true);
  }

  function goldCenter(g, text, focus) {
    const w = state.columns;
    const inner = contentWidth(w);
    let body = String(text);
    if (body.length > inner) body = body.slice(0, inner);
    const pad = inner - body.length;
    const left = Math.floor(pad / 2);
    const spans = [{ t: `${g.gv} `, role: 'gold' }, { t: ' '.repeat(left), role: 'gold' }];
    if (focus && body.includes(focus)) {
      const at = body.indexOf(focus);
      if (at > 0) spans.push({ t: body.slice(0, at), role: 'gold' });
      spans.push({ t: focus, role: 'gold' });
      if (at + focus.length < body.length) spans.push({ t: body.slice(at + focus.length), role: 'gold' });
    } else if (body.length) spans.push({ t: body, role: 'gold' });
    spans.push({ t: ' '.repeat(pad - left), role: 'gold' }, { t: ` ${g.gv}`, role: 'gold' });
    return seal(spans, true);
  }

  function goldBox(g, block) {
    const inner = Math.max(1, contentWidth(state.columns));
    const lines = [goldBar(g, state.columns, false)];
    const add = (text, focus) => {
      const parts = text === '' ? [''] : wrap(text, inner);
      for (const part of parts) lines.push(goldCenter(g, part, focus));
    };
    add('');
    const mark = state.terminal === 'windows-cmd' ? '*' : '★';
    add(`${mark} ${mark} ${mark}   BLOCK FOUND!!   ${mark} ${mark} ${mark}`, 'BLOCK FOUND!!');
    add('');
    if (Number.isInteger(block.height)) add(`height ${group(block.height)}   ${clockText(block.at)}`);
    add(noticeStep(block));
    add('');
    lines.push(goldBar(g, state.columns, true));
    return lines;
  }

  function sinceSamples() {
    const last = state.samples[state.samples.length - 1];
    if (!state.sinceSample || !last || last === state.sinceSample) return state.samples;
    return [state.sinceSample, last];
  }

  function shareRows(r) {
    const rows = [
      { label: 'accepted', value: String(state.accepted), role: 'ok' },
      { kind: 'stale' },
    ];
    if (state.shareTimes.length) {
      const last = state.shareTimes[state.shareTimes.length - 1];
      rows.push({ label: 'last share', value: `${durationText(now().getTime() - last)} ago` });
    }
    const gap = averageGap();
    if (gap != null) rows.push({ label: 'average between shares', value: durationText(gap) });
    const rate = speedRate(r);
    if (rate > 0 && Number.isInteger(state.bits)) {
      const tier = pickTier({ floor: shareFloorTier(state.bits), top: shareTopTier(state.bits), hashesPerSec: rate });
      const ms = expectMs(tierWork(tier), rate);
      if (ms != null) rows.push({ label: 'next, on average', value: durationText(ms) });
    }
    return rows;
  }

  function blockRows(r) {
    const rows = [{ label: 'found', value: String(state.blocks.length) }];
    const latest = state.blocks[state.blocks.length - 1];
    if (latest && Number.isInteger(latest.height)) rows.push({ label: 'last', value: `height ${group(latest.height)}` });
    if (latest) {
      const good = latest.phase === 'built-on' || latest.phase === 'committed';
      rows.push({ label: 'state', value: stateWord(latest), role: good ? 'good' : 'value' });
    }
    const rate = speedRate(r);
    const block = workOf(state.bits);
    if (block != null && rate > 0) {
      const ms = expectMs(block, rate);
      if (ms != null) rows.push({ label: 'next, on average', value: durationText(ms) });
    }
    return rows;
  }

  function workRows(r) {
    const rows = [];
    const height = workHeight();
    if (height != null) rows.push({ label: 'building height', value: group(height), pin: true });
    if (state.jobTimeMs != null) {
      const age = now().getTime() - state.jobTimeMs;
      if (age >= 0) rows.push({ label: 'job age', value: durationText(age) });
    }
    if (state.newBlocks !== null) rows.push({ label: 'new blocks', value: String(state.newBlocks) });
    const block = workOf(state.bits);
    if (block != null) rows.push({ label: 'block difficulty', value: workText(block) });
    const rate = speedRate(r);
    if (block != null && rate > 0) {
      const tier = pickTier({ floor: shareFloorTier(state.bits), top: shareTopTier(state.bits), hashesPerSec: rate });
      rows.push({ label: 'share difficulty', value: workText(tierWork(tier)) });
    }
    if (!state.pool && Number.isFinite(state.answerMs)) rows.push({ label: 'answer time', value: `${state.answerMs} ms` });
    return rows;
  }

  function sideBox() {
    if (state.pool) {
      const p = state.pool;
      const rows = [];
      if (p.name) rows.push({ text: p.name });
      if (p.linkedSince instanceof Date) rows.push({ label: 'linked', value: durationText(now().getTime() - p.linkedSince.getTime()) });
      const answer = Number.isFinite(p.answerMs) ? p.answerMs : state.answerMs;
      if (Number.isFinite(answer)) rows.push({ label: 'answer time', value: `${answer} ms` });
      if (p.feeText) rows.push({ label: 'fee', value: p.feeText });
      if (Number.isInteger(p.reconnects)) rows.push({ label: 'reconnects', value: String(p.reconnects) });
      return rows.length ? { title: 'POOL', rows } : null;
    }
    if (state.node) return { title: 'NODE', rows: [{ text: 'your node' }] };
    return null;
  }

  function spreadRows(leftText, rightText) {
    const inner = contentWidth(state.columns);
    if (!leftText && !rightText) return [];
    const line = spreadText(leftText, rightText, inner);
    if (line == null) {
      const rows = [];
      if (leftText) rows.push({ text: leftText });
      if (rightText) rows.push({ text: rightText });
      return rows;
    }
    return [{ text: line }];
  }

  function machineIdentityRows() {
    const left = [];
    if (state.processor) left.push(state.processor);
    if (state.threads != null && state.cpus != null) left.push(`${state.threads} of ${state.cpus} threads`);
    else if (state.threads != null) left.push(`${state.threads} threads`);
    const right = [];
    if (state.temperature) right.push(`temperature ${state.temperature}`);
    if (state.memoryUsed) right.push(state.memoryUsed);
    if (!left.length && !right.length) return [];
    return spreadRows(left.join(', '), right.join('  '));
  }

  function machineRows() {
    const rows = machineIdentityRows();
    const mode = modeText(state.hashMode);
    const pages = pagesText(state.pages);
    if (mode || pages) rows.push(...spreadRows(mode || '', pages || ''));
    return rows;
  }

  function blockSentenceRows() {
    const inner = Math.max(1, contentWidth(state.columns));
    const rows = [];
    for (const block of state.blocks) {
      const sentence = listText(block);
      const when = clockText(block.at);
      const height = Number.isInteger(block.height) ? `height ${group(block.height)}  ` : '';
      const stamp = `${when}  ${height}`;
      let text = `${stamp}${sentence}`;
      if (text.length > inner) text = `${stamp}${sentence.replace(/^Committed to the chain: the next block is /, '')}`;
      if (text.length > inner) text = text.slice(0, inner);
      const good = block.phase === 'built-on' || block.phase === 'committed';
      rows.push({ text, role: good ? 'good' : 'value', pin: true });
    }
    return rows;
  }

  function eventRows(timedCap, sentenceCap) {
    let pinned = blockSentenceRows();
    if (sentenceCap === 0) pinned = [];
    else if (sentenceCap != null) pinned = pinned.slice(-sentenceCap);
    let timed = [...state.events].reverse().map((event) => ({
      text: `${clockText(event.at)}  ${event.text}`,
      drop: true,
    }));
    if (timedCap != null) timed = timed.slice(0, timedCap);
    return [...pinned, ...timed];
  }

  function footerLines() {
    const words = 'The pool passes work and shares. Sentinels decide on blocks.';
    const width = Math.max(1, state.columns - 2);
    return wrap(words, width).map((part) => seal([{ t: `  ${part}`, role: 'label' }], true));
  }

  function compose(r, opt) {
    const g = glyphs();
    const lines = [...headerLines(g, opt.compact && opt.machine)];
    const notice = activeBlock();
    if (notice) lines.push(...goldBox(g, notice));
    else lines.push(...speedLines(g, r, !opt.compact));
    if (opt.wide) lines.push(...pair(g, 'SHARES', shareRows(r), 'BLOCKS', blockRows(r)));
    else {
      lines.push(...box(g, 'SHARES', shareRows(r), state.columns));
      lines.push(...box(g, 'BLOCKS', blockRows(r), state.columns));
    }
    const work = opt.work ? workRows(r) : [];
    const side = opt.pool ? sideBox() : null;
    if (opt.wide && work.length && side) lines.push(...pair(g, 'WORK', work, side.title, side.rows));
    else {
      if (work.length) lines.push(...box(g, 'WORK', work, state.columns));
      if (side) lines.push(...box(g, side.title, side.rows, state.columns));
    }
    if (opt.machine && !opt.compact) {
      const machine = machineRows();
      if (machine.length) lines.push(...box(g, 'MACHINE', machine, state.columns));
    }
    const events = eventRows(opt.timed, opt.sentences);
    if (events.length) lines.push(...box(g, 'EVENTS', events, state.columns));
    lines.push(...footerLines());
    return lines;
  }

  function framedItems(r) {
    const wide = layoutOf() === 'wide';
    const sentenceCount = blockSentenceRows().length;
    const full = compose(r, { wide, compact: false, machine: true, work: true, pool: true, timed: null, sentences: null });
    if (full.length <= state.rows) return full;
    let compact = wide;
    let machine = true;
    let work = true;
    let pool = true;
    let timed = wide ? (sentenceCount ? 0 : 1) : state.events.length;
    let sentences = sentenceCount;
    const build = () => compose(r, { wide, compact, machine, work, pool, timed, sentences });
    let lines = build();
    const shrink = () => {
      if (machine) {
        machine = false;
        return true;
      }
      if (work) {
        work = false;
        return true;
      }
      if (pool) {
        pool = false;
        return true;
      }
      if (timed > 0) {
        timed -= 1;
        return true;
      }
      if (sentences > 0) {
        sentences -= 1;
        return true;
      }
      return false;
    };
    while (lines.length > state.rows && shrink()) lines = build();
    return lines;
  }

  function plainItems(r) {
    const lines = [];
    if (state.network === 'regtest') lines.push('test chain');
    const head = ['ShearK-Miner'];
    if (state.version) head.push(state.version);
    head.push(durationText(now().getTime() - startedAt.getTime()));
    if (r.now != null) head.push(rateText(r.now));
    if (state.worker) head.push(`worker ${state.worker}`);
    lines.push(head.join(' '));
    if (state.threads != null && state.cpus != null) lines.push(`threads ${state.threads} of ${state.cpus}`);
    else if (state.threads != null) lines.push(`threads ${state.threads}`);
    lines.push(`accepted ${state.accepted} stale ${state.stale} refused ${state.refused} found ${state.blocks.length}`);
    const notice = activeBlock();
    if (notice) {
      const height = Number.isInteger(notice.height) ? ` height ${group(notice.height)}` : '';
      lines.push(`BLOCK FOUND!!${height}`);
      lines.push(noticeStep(notice));
    }
    const height = workHeight();
    if (height != null) lines.push(`building height ${group(height)}`);
    lines.push('The pool passes work and shares.');
    lines.push('Sentinels decide on blocks.');
    const share = [...state.events].reverse().find((event) => event.text === 'share accepted');
    if (share) lines.push(share.text);
    return lines.map((text) => ({
      text,
      spans: [{ t: text, role: 'plain' }],
      pin: text === 'test chain' || text.startsWith('BLOCK FOUND') || text.startsWith('building height') || text.startsWith('Sentinels decide'),
    }));
  }

  function colour(role, ratio) {
    const light = state.theme === 'light';
    if (role === 'gold') {
      if (light) return '\x1b[38;5;136m';
      return now().getUTCSeconds() % 2 === 0 ? '\x1b[1;93m' : '\x1b[93m';
    }
    if (role === 'bar') return ratio >= 0.75 ? '\x1b[32m' : '\x1b[33m';
    if (light) {
      if (role === 'now') return '\x1b[1;32m';
      if (role === 'ok' || role === 'good') return '\x1b[32m';
      if (role === 'warn') return '\x1b[33m';
      if (role === 'bad') return '\x1b[31m';
      if (role === 'title' || role === 'frame') return '\x1b[36m';
      return '\x1b[30m';
    }
    if (role === 'frame') return '\x1b[2;36m';
    if (role === 'title') return '\x1b[96m';
    if (role === 'label') return '\x1b[90m';
    if (role === 'now') return '\x1b[1;92m';
    if (role === 'ok') return '\x1b[32m';
    if (role === 'good') return '\x1b[92m';
    if (role === 'warn') return '\x1b[33m';
    if (role === 'bad') return '\x1b[31m';
    return '\x1b[97m';
  }

  function paint(lines) {
    const layout = layoutOf();
    if (layout === 'plain' || layout === 'small') return lines.map((line) => line.text);
    return lines.map((line) => line.spans.map((s) => (s.t ? `${colour(s.role, s.ratio)}${s.t}\x1b[0m` : '')).join(''));
  }

  function fit(items) {
    const layout = layoutOf();
    if (layout !== 'plain' && layout !== 'small') return items;
    let lines = items;
    if (layout === 'plain' || layout === 'small') {
      const wrapped = [];
      for (const line of lines) {
        for (const part of wrap(line.text, state.columns)) {
          wrapped.push({ text: part, spans: [{ t: part, role: 'plain' }], pin: line.pin === true });
        }
      }
      lines = wrapped.slice(0, 8);
    }
    if (lines.length <= state.rows) return lines;
    const kept = lines.filter((line) => !line.dropFirst);
    const use = kept.length && kept.length < lines.length ? kept : lines;
    if (use.length <= state.rows) return use;
    const pins = use.filter((line) => line.pin);
    if (pins.length >= state.rows) return pins.slice(0, state.rows);
    let room = state.rows - pins.length;
    const out = [];
    for (const line of use) {
      if (line.pin) out.push(line);
      else if (room > 0) {
        out.push(line);
        room -= 1;
      }
    }
    return out;
  }

  function bodyLines() {
    const r = rates();
    const layout = layoutOf();
    const lines = layout === 'plain' || layout === 'small' ? plainItems(r) : framedItems(r);
    return paint(fit(lines));
  }

  function markConfirmed(block) {
    if (block.phase === 'committed' || block.phase === 'lost' || block.phase === 'built-on') block.confirmedAt = now();
  }

  return {
    facts(partial) {
      assertPublic(partial);
      const merge = { ...partial };
      if (merge.pool && state.pool) state.pool = { ...state.pool, ...merge.pool };
      else if (merge.pool) state.pool = { ...merge.pool };
      delete merge.pool;
      if (merge.node && state.node) state.node = { ...state.node, ...merge.node };
      else if (merge.node) state.node = { ...merge.node };
      delete merge.node;
      Object.assign(state, merge);
    },
    sample(hashes) {
      const t = now().getTime();
      if (state.openedAt == null) state.openedAt = t;
      if (state.sinceSample == null) state.sinceSample = { t, hashes };
      state.samples.push({ t, hashes });
      closeFullMinutes();
      state.samples = state.samples.filter((s) => t - s.t <= 3_600_000);
    },
    event(entry) {
      const copy = { ...entry };
      if (typeof copy.reason === 'string') copy.reason = scrub(copy.reason);
      if (typeof copy.text === 'string') copy.text = scrub(copy.text);
      assertPublic(copy);
      if (copy.type === 'share') {
        state.accepted += 1;
        state.shareTimes.push(now().getTime());
        pushEvent('share accepted');
        return;
      }
      if (copy.type === 'stale') {
        state.stale += 1;
        pushEvent('share too late: the chain had moved on');
        return;
      }
      if (copy.type === 'refused') {
        state.refused += 1;
        pushEvent(`share refused: ${reasonText(copy.reason)}`);
        return;
      }
      if (copy.type === 'lost') {
        pushEvent('the link was lost');
        return;
      }
      if (copy.type === 'job') {
        const prev = idText(copy.prev);
        if (prev && copy.confirm !== false) {
          for (const block of state.blocks) {
            if (block.phase !== 'committing' || !block.id) continue;
            if (block.id === prev) block.phase = 'built-on';
            else block.phase = 'unconfirmed';
            markConfirmed(block);
          }
        }
        if (Number.isInteger(copy.bits)) state.bits = copy.bits;
        if (Number.isInteger(copy.height)) state.workHeight = copy.height;
        const jobMs = timeMsOf(copy.timeMs);
        if (jobMs != null) state.jobTimeMs = jobMs;
        if (Number.isFinite(Number(copy.answerMs))) {
          const answer = Number(copy.answerMs);
          if (state.pool) state.pool = { ...state.pool, answerMs: answer };
          else state.answerMs = answer;
        }
        return;
      }
      if (copy.type === 'block') {
        const block = {
          height: Number.isInteger(copy.height) ? copy.height : null,
          phase: copy.phase || 'committing',
          at: now(),
          id: idText(copy.id),
          shareCounts: copy.shareCounts,
          committedHeight: Number.isInteger(copy.committedHeight) ? copy.committedHeight : null,
          confirmedAt: null,
        };
        markConfirmed(block);
        state.blocks.push(block);
        state.bellSent = false;
        const height = Number.isInteger(block.height) ? `, height ${group(block.height)}` : '';
        pushEvent(`block found${height}`);
        return;
      }
      if (copy.type === 'block-step') {
        const id = idText(copy.id);
        const block = [...state.blocks].reverse().find((item) => (id && item.id === id) || item.height === copy.height);
        if (!block) return;
        if (copy.phase) block.phase = copy.phase;
        if (Number.isInteger(copy.committedHeight)) block.committedHeight = copy.committedHeight;
        if (copy.shareCounts !== undefined) block.shareCounts = copy.shareCounts;
        markConfirmed(block);
        return;
      }
      if (copy.type === 'note' && typeof copy.text === 'string') pushEvent(publicLine(copy.text));
    },
    seenHeight(height) {
      if (!Number.isInteger(height)) return;
      if (state.tipHeight === undefined) {
        state.tipHeight = height;
        state.newBlocks = 0;
        return;
      }
      if (height !== state.tipHeight) {
        state.tipHeight = height;
        state.newBlocks += 1;
      }
    },
    resize(columns, rows) {
      const nextRows = Number.isInteger(rows) ? rows : state.rows;
      if (columns !== state.columns || nextRows !== state.rows) state.needsClear = true;
      state.columns = columns;
      if (Number.isInteger(rows)) state.rows = rows;
    },
    text() {
      return bodyLines().join('\n');
    },
    place() {
      const text = bodyLines().join('\n');
      let clear = '';
      if (state.needsClear) {
        clear = '\x1b[2J';
        state.needsClear = false;
      }
      if (state.plain || state.noColor) return `${clear}${text}\n`;
      let bell = '';
      if (activeBlock() && !state.bellSent) {
        bell = '\x07';
        state.bellSent = true;
      }
      const parts = text.length ? text.split('\n') : [];
      while (parts.length < state.rows) parts.push('');
      const painted = parts.map((line) => `\x1b[K${line}`).join('\n');
      return `${bell}${clear}\x1b[?25l\x1b[H${painted}`;
    },
    summary() {
      return [
        'stopped',
        `ShearK-Miner ${state.version ?? ''} worker ${state.worker ?? ''}`.trim(),
        `accepted ${state.accepted}, stale ${state.stale}, refused ${state.refused}, found ${state.blocks.length}`,
      ].join('\n');
    },
    restore() {
      return '\x1b[0m\x1b[?25h';
    },
  };
}
