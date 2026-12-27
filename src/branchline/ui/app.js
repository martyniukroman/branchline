'use strict';
// Page side of the history window. Ruby pushes state through BL.receive; the page answers with call().
const BL = (() => {
  // Must match the release in branchline.rb. After an update SketchUp keeps running the old plugin code
  // until it is restarted, but opens this new page, and the two may not understand each other.
  const VERSION = '1.1.2';
  const $ = (id) => document.getElementById(id);
  const COLORS = ['blue', 'red', 'green', 'amber', 'violet', 'teal', 'pink', 'slate'];
  const ICONS = {
    draw: '<path d="M3 15l2-5 8-8 3 3-8 8z"/>',
    extrude: '<path d="M3 11l6-3 6 3-6 3zM9 8V2M6.500 4.500L9 2l2.500 2.500"/>',
    move: '<path d="M9 2v14M2 9h14M7 4l2-2 2 2M7 14l2 2 2-2M4 7L2 9l2 2M14 7l2 2-2 2"/>',
    erase: '<path d="M7 15l-4-4 8-8 5 5-7 7zM6 8l5 5M7 15h9"/>',
    paint: '<path d="M8 3l7 7-6 5-6-6zM8 3L6 1M15 12c1 1.500 1.500 2 1.500 3a1.500 1.500 0 01-3 0c0-1 .5-1.500 1.500-3z"/>',
    group: '<path d="M9 2l6 3.500v7L9 16l-6-3.500v-7zM3 5.500L9 9l6-3.500M9 9v7"/>',
    note: '<path d="M2 6h14v6H2zM5 6v3M8 6v2M11 6v3M14 6v2"/>',
    tag: '<path d="M2 3h7l7 7-6 6-8-7zM6 7h.01"/>',
    scene: '<path d="M2 5h14v10H2zM4 2h10M6 12l2.500-3 2 2L12 9l2 3"/>',
    style: '<path d="M9 2a7 7 0 100 14V2z"/><circle cx="9" cy="9" r="7"/>',
    hide: '<path d="M2 9s2.500-5 7-5 7 5 7 5-2.500 5-7 5-7-5-7-5zM3 16L15 2"/>',
    start: '<circle cx="9" cy="9" r="6"/><circle cx="9" cy="9" r="1.500"/>',
    external: '<path d="M10 3h5v5M15 3L8 10M13 11v4H3V5h4"/>',
    context: '<path d="M6 3H3v3M12 3h3v3M6 15H3v-3M12 15h3v-3"/>',
    other: '<circle cx="9" cy="9" r="2"/>',
    star: '<path d="M9 2l2.200 4.600 5 .7-3.600 3.500.9 5L9 13.400l-4.500 2.400.9-5L1.800 7.300l5-.7z"/>',
    gear: '<path d="M2 5h8M14 5h2M2 13h2M8 13h8"/><circle cx="12" cy="5" r="2"/><circle cx="6" cy="13" r="2"/>',
    back: '<path d="M11 3L5 9l6 6"/>', ahead: '<path d="M7 3l6 6-6 6"/>', undo: '<path d="M6 3L2.500 6.500 6 10M3 6.500h8a4 4 0 010 8H7"/>', dot: '<circle cx="9" cy="9" r="6.500"/><circle cx="9" cy="9" r="2.500" fill="currentColor"/>',
    gauge: '<path d="M3 14a7 7 0 1112 0M9 11l3-4"/>', disk: '<ellipse cx="9" cy="4.500" rx="6" ry="2.500"/><path d="M3 4.500v9c0 1.400 2.700 2.500 6 2.500s6-1.100 6-2.500v-9M3 9c0 1.400 2.700 2.500 6 2.500S15 10.400 15 9"/>', clock: '<circle cx="9" cy="9" r="7"/><path d="M9 5v4l3 2"/>', plus: '<path d="M9 4v10M4 9h10"/>', minus: '<path d="M4 9h10"/>', close: '<path d="M4 4l10 10M14 4L4 14"/>',
    folder: '<path d="M2 4h5l2 2h7v9H2z"/>',
    more: '<path d="M4 9h.01M9 9h.01M14 9h.01" stroke-width="2.500"/>'
  };
  const THINGS = { edges: '{n} edge|{n} edges', faces: '{n} face|{n} faces', groups: '{n} group|{n} groups', components: '{n} component|{n} components',
    other: '{n} other object|{n} other objects', scenes: '{n} scene|{n} scenes', tags: '{n} tag|{n} tags', materials: '{n} material|{n} materials' };
  const STEPS = '{n} step|{n} steps';

  let S = null;              // everything Ruby told us
  const nodes = new Map();
  const spot = new Map();    // step id -> { col, lane }
  let lanes = new Map();     // branch id -> { lane, from, to, first }
  let laneCount = 1, colCount = 1;
  let matches = null;        // ids found by search and filter, or null when nothing is filtered
  const view = { x: 0, y: 0, z: 1 };
  let selected = null;
  let library = null;
  const picked = new Set();  // ids of the projects ticked on the Projects page
  let order = 'size', unused = 90;
  let toastTimer;

  // --- helpers ---------------------------------------------------------------
  function call(action, data) {
    if (!['ready', 'library', 'note', 'settings', 'github'].includes(action)) $('busy').hidden = false;
    window.sketchup.call(action, JSON.stringify(data || {}));
  }
  // Builds elements from data; text always goes in as text, never as markup.
  function el(tag, props, ...kids) {
    const e = document.createElement(tag);
    for (const [k, v] of Object.entries(props || {})) {
      if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
      else if (k === 'class') e.className = v;
      else if (k === 'color') e.style.setProperty('--c', `var(--${COLORS.includes(v) ? v : 'slate'})`);
      else if (k in e && k !== 'list') e[k] = v;
      else e.setAttribute(k, v);
    }
    e.append(...kids.flat().filter((x) => x !== null && x !== undefined && x !== false));
    return e;
  }
  function icon(name) {
    const holder = document.createElement('template');
    holder.innerHTML = `<svg class="i" viewBox="0 0 18 18" aria-hidden="true">${ICONS[name] || ICONS.other}</svg>`;
    return holder.content.firstChild;
  }
  // English text is the key. '|' separates plural forms, '#' marks a word that needs its own translation.
  let lang = 'en', words = {}, rules = new Intl.PluralRules('en');
  const locale = () => (lang === 'uk' ? 'uk-UA' : undefined);
  const fill = (text, values) => text.replace(/\{(\w+)\}/g, (m, k) => (values && k in values ? values[k] : m));
  const t = (key, values) => fill(words[key] || key.split('#')[0].replace(/^step:/, ''), values);
  function tn(key, n, values) {
    const forms = (words[key] || key).split('|'), i = lang === 'uk' ? ['one', 'few', 'many'].indexOf(rules.select(Math.abs(n))) : Math.abs(n) === 1 ? 0 : 1;
    return fill(forms[i] || forms[forms.length - 1], { n: num(n), ...values });
  }
  const num = (n, digits) => Number(n || 0).toLocaleString(lang === 'uk' ? 'uk-UA' : 'en-US', { maximumFractionDigits: digits || 0 });
  const signed = (n) => (n > 0 ? '+' : '\u2212') + num(Math.abs(n));
  const size = (b) => (b >= 1e9 ? t('{n} GB', { n: num(b / 1073741824, 1) }) : b > 1e6 ? t('{n} MB', { n: num(b / 1048576) }) : t('{n} KB', { n: num(Math.max(1, (b || 0) / 1024)) }));
  // Steps and branches are stored in English; only names the user typed stay as they are.
  function labelOf(n) {
    if (n.named) return n.label;
    if (n.label.startsWith('Paint ')) return t('step:Paint {name}', { name: n.label.slice(6) });
    return t(`step:${n.label}`);
  }
  function branchName(b) {
    if (!b) return '';
    const auto = /^Branch (\d+)$/.exec(b.name);
    return auto ? t('Branch {id}', { id: auto[1] }) : b.name === 'Main' ? t('Main') : b.name;
  }
  const titleOf = (name) => (name === 'Unsaved model' ? t('Unsaved model') : name);
  const branch = (id) => S.branches.find((b) => b.id === id);
  const isHead = (id) => S.head.node === id;

  function when(sec, full) {
    const d = new Date(sec * 1000), now = new Date(), clock = d.toLocaleTimeString(locale(), { hour: '2-digit', minute: '2-digit' });
    const day = d.toDateString() === now.toDateString() ? '' : `${d.toLocaleDateString(locale(), { day: 'numeric', month: 'short', year: d.getFullYear() === now.getFullYear() ? undefined : 'numeric' })} `;
    if (full || S.settings.time_format === 'clock') return !day && full ? t('Today {time}', { time: clock }) : `${day}${clock}`;
    const ago = Math.max(0, (now - d) / 1000);
    if (ago < 60) return t('just now');
    if (ago < 3600) return t('{n} min ago', { n: Math.floor(ago / 60) });
    if (ago < 86400 && !day) return t('{n} h ago', { n: Math.floor(ago / 3600) });
    return `${day}${clock}`;
  }

  function changesText(n) {
    const d = n.d || {}, out = [];
    for (const k of Object.keys(THINGS)) if (d[k]) out.push(tn(THINGS[k], d[k], { n: signed(d[k]) }));
    if (d.paint) out.push(t('{n} painted {name}', { n: signed(d.paint[1]), name: d.paint[0].replace(/^\[(.*)\]$/, '$1') }));
    if (d.inside) out.push(t('{n} inside groups', { n: signed(d.inside) }));
    if (d.hidden) out.push(d.hidden > 0 ? t('{n} hidden', { n: num(d.hidden) }) : t('{n} shown', { n: num(-d.hidden) }));
    if (!out.length) {
      if (d.moved || d.box) out.push(t('position or size changed'));
      else if (d.retagged) out.push(t('moved to another tag'));
      else if (d.tags_edited) out.push(t('tag settings changed'));
      else if (d.materials_edited) out.push(t('material settings changed'));
      else if (d.scenes_edited) out.push(t('scene names changed'));
      else if (d.style) out.push(t('display settings changed'));
    }
    return out.join(', ');
  }

  // Can we get back to this step, and if not, why?
  function reach(n) {
    if (isHead(n.id) && !S.info.drifted) return { ok: false, why: '' };
    if (n.snap) return { ok: true };
    if (S.undoable.includes(n.id)) return { ok: true, why: t('No snapshot was taken here, so this step can only be reached while SketchUp still remembers it.') };
    return { ok: false, why: n.pruned ? t('The snapshot was deleted to save space.') : t('No snapshot was taken for this step.') };
  }

  // --- the map ---------------------------------------------------------------------
  // A step's column is its distance from the first step. A branch keeps one lane, the nearest
  // free one below the branch it grew from.
  const CARD = 132, COL = 176;
  const cardHeight = () => (S.settings.density === 'compact' ? 46 : 126);
  const laneHeight = () => cardHeight() + 40;
  const MIN_ZOOM = 0.1;
  const DOTS = 0.42; // below this zoom, cards are too small to read and become dots

  function layout() {
    spot.clear();
    lanes = new Map();
    const ids = [...nodes.keys()].sort((a, b) => a - b), col = new Map();
    colCount = 1;
    for (const id of ids) {
      const n = nodes.get(id), c = col.has(n.parent) ? col.get(n.parent) + 1 : 0;
      col.set(id, c);
      colCount = Math.max(colCount, c + 1);
      const l = lanes.get(n.branch);
      if (l) l.to = Math.max(l.to, c);
      else lanes.set(n.branch, { from: c, to: c, first: id, parent: nodes.get(n.parent)?.branch });
    }
    const taken = [];
    for (const l of lanes.values()) {
      let lane = lanes.has(l.parent) ? lanes.get(l.parent).lane + 1 : 0;
      while ((taken[lane] || []).some((o) => l.from - 1 <= o.to && l.to >= o.from - 1)) lane++;
      (taken[lane] = taken[lane] || []).push(l);
      l.lane = lane;
    }
    laneCount = Math.max(1, taken.length);
    for (const id of ids) spot.set(id, { col: col.get(id), lane: lanes.get(nodes.get(id).branch).lane });
  }

  function refilter() {
    const q = $('search').value.trim().toLowerCase(), f = $('filter').value;
    let line = null;
    if (f === 'branch') {
      line = new Set();
      for (let n = nodes.get(branch(S.head.branch)?.tip); n; n = nodes.get(n.parent)) line.add(n.id);
    }
    matches = !q && f === 'all' ? null : [...nodes.keys()].sort((a, b) => a - b).filter((id) => {
      const n = nodes.get(id);
      if (f === 'star' && !n.star) return false;
      if (line && !line.has(id)) return false;
      if (f === 'shape' && !['draw', 'extrude', 'move', 'erase', 'group', 'start', 'external'].includes(n.kind)) return false;
      return !q || `${labelOf(n)} ${n.note || ''} ${changesText(n)} ${branchName(branch(n.branch))}`.toLowerCase().includes(q);
    });
    $('found').hidden = !matches;
    $('found').textContent = matches ? (matches.length ? t('{n} found', { n: num(matches.length) }) : t('None found')) : '';
    $('found').disabled = !matches || !matches.length;
    if (matches) matches.set = new Set(matches);
    $('empty').hidden = nodes.size > 0;
  }
  const worldX = (id) => spot.get(id).col * COL;
  const worldY = (id) => spot.get(id).lane * laneHeight();

  function drawMap() {
    if (!S) return;
    const map = $('map'), w = map.clientWidth, h = map.clientHeight, z = view.z, ch = cardHeight(), dots = z < DOTS;
    const seen = (x, y, x2, y2) => x2 * z + view.x > -40 && x * z + view.x < w + 40 && y2 * z + view.y > -40 && y * z + view.y < h + 40;
    const lines = [], marks = [], cards = [];
    for (const [id, p] of spot) {
      const n = nodes.get(id), x = p.col * COL, y = p.lane * laneHeight(), mid = y + ch / 2, c = color(n.branch), off = matches && !matches.set.has(id);
      if (nodes.has(n.parent)) {
        const y0 = worldY(n.parent) + ch / 2, x0 = x - COL + CARD;
        if (seen(x0 - CARD, Math.min(y0, mid), x + CARD, Math.max(y0, mid))) {
          const from = dots ? x0 - CARD / 2 : x0, to = dots ? x + CARD / 2 : x, m = x - (COL - CARD) / 2, r = 14 * Math.sign(mid - y0);
          lines.push(`<path d="M${from} ${y0}${y0 === mid ? '' : `H${m - 14}Q${m} ${y0} ${m} ${y0 + r}V${mid - r}Q${m} ${mid} ${m + 14} ${mid}`}H${to}" stroke="${c}"/>`);
        }
      }
      if (!seen(x, y - 24, x + CARD, y + ch)) continue;
      if (dots) {
        const head = isHead(id), r = Math.min(head ? 9 : id === selected ? 8 : n.kind === 'context' ? 3 : 5, COL * z * (head ? 0.42 : 0.3)) / z;
        marks.push(`<circle data-id="${id}" cx="${x + CARD / 2}" cy="${mid}" r="${r}" fill="${head || n.snap ? c : 'var(--bg)'}" stroke="${head || id === selected ? 'var(--ink)' : c}" stroke-width="${2 / z}" opacity="${off ? 0.2 : 1}"><title></title></circle>`);
      } else cards.push(card(n, x, y, off));
    }
    for (const [id, l] of lanes) {
      const y = l.lane * laneHeight(), x = l.from * COL;
      if (!dots && seen(x, y - 24, x + CARD * 2, y)) {
        const name = el('div', { class: 'lane', color: branch(id)?.color, textContent: branchName(branch(id)) });
        name.style.transform = `translate(${x}px, ${y - 22}px)`;
        cards.push(name);
      }
    }
    const at = `translate(${view.x}px, ${view.y}px) scale(${z})`;
    $('lines').innerHTML = `<g transform="translate(${view.x} ${view.y}) scale(${z})" fill="none" stroke-width="${dots ? 2 / z : 2}">${lines.join('')}</g><g transform="translate(${view.x} ${view.y}) scale(${z})">${marks.join('')}</g>`;
    for (const tip of $('lines').querySelectorAll('title')) tip.textContent = labelOf(nodes.get(+tip.parentNode.dataset.id));
    $('cards').style.transform = at;
    $('cards').replaceChildren(...cards);
    map.style.backgroundPosition = `${view.x}px ${view.y}px`;
    if (selected && !dots) map.setAttribute('aria-activedescendant', `step-${selected}`); else map.removeAttribute('aria-activedescendant');
    drawOverview(w, h);
  }
  const color = (id) => `var(--${COLORS.includes(branch(id)?.color) ? branch(id).color : 'slate'})`;

  function card(n, x, y, off) {
    const tips = S.branches.filter((b) => b.tip === n.id && b.id !== n.branch);
    const facts = [changesText(n), when(n.time)].filter(Boolean).join(' · ');
    const cls = ['card', selected === n.id && 'sel', isHead(n.id) && 'head', off && 'off', !n.snap && !isHead(n.id) && 'nosnap'].filter(Boolean).join(' ');
    const e = el('div', { class: cls, role: 'button', id: `step-${n.id}`, color: branch(n.branch)?.color, title: `${labelOf(n)}\n${facts}${n.note ? `\n${n.note}` : ''}` },
      S.settings.density === 'compact' ? null : el('div', { class: 'pic' }, picture(n), isHead(n.id) && el('span', { class: 'now', textContent: S.info.drifted ? t('Near here') : t('You are here') })),
      el('b', { textContent: labelOf(n) }), el('small', { textContent: facts }),
      (n.star || n.note) && el('span', { class: 'flags' }, n.star && icon('star'), n.note && icon('note')),
      tips.length > 0 && el('div', { class: 'tips' }, tips.map((b) => el('span', { color: b.color, textContent: branchName(b) }))));
    e.dataset.id = n.id;
    e.style.transform = `translate(${x}px, ${y}px)`;
    return e;
  }

  // A miniature of the whole map with the visible part framed; drag it to travel.
  const mini = { k: 1, ky: 1 };
  function drawOverview(w, h) {
    const o = $('overview'), oh = 44, ch = cardHeight();
    const full = colCount * COL * view.z > w || laneCount * laneHeight() * view.z > h;
    const room = full && h > 330; // with the drawer open in a low window the steps matter more
    o.style.visibility = room ? '' : 'hidden';
    if (!room) return;
    mini.k = Math.min((w - 180) / (colCount * COL), 0.12);
    const ow = colCount * COL * mini.k + 16;
    o.style.width = `${ow}px`;
    mini.ky = Math.min((oh - 12) / (laneCount * laneHeight()), 0.06);
    const X = (c) => 8 + (c * COL + CARD / 2) * mini.k, Y = (l) => 6 + (l * laneHeight() + ch / 2) * mini.ky, parts = [];
    for (const [id, l] of lanes) {
      const y = Y(l.lane), p = nodes.get(nodes.get(l.first).parent), start = p ? `M${X(spot.get(p.id).col)} ${Y(spot.get(p.id).lane)}L${X(l.from)} ${y}` : `M${X(l.from)} ${y}`;
      parts.push(`<path d="${start}H${X(l.to) + 0.1}" fill="none" stroke="${color(id)}" stroke-width="2.500" stroke-linecap="round"/>`);
    }
    const s = spot.get(S.head.node);
    if (s) parts.push(`<circle cx="${X(s.col)}" cy="${Y(s.lane)}" r="4" fill="var(--ink)"/>`);
    for (const id of matches || []) parts.push(`<circle cx="${X(spot.get(id).col)}" cy="${Y(spot.get(id).lane)}" r="2" fill="var(--ink)"/>`);
    const x1 = Math.max(1, 8 - view.x / view.z * mini.k), x2 = Math.min(ow - 1, 8 + (w - view.x) / view.z * mini.k);
    const y1 = Math.max(1, 6 - view.y / view.z * mini.ky), y2 = Math.min(oh - 1, 6 + (h - view.y) / view.z * mini.ky);
    parts.push(`<rect x="${x1}" y="${y1}" width="${Math.max(6, x2 - x1)}" height="${Math.max(6, y2 - y1)}" rx="3" fill="var(--ink)" fill-opacity=".08" stroke="var(--soft)"/>`);
    o.innerHTML = parts.join('');
  }

  let frame;
  function redraw() { cancelAnimationFrame(frame); frame = requestAnimationFrame(drawMap); }
  // Keeps at least part of the history on screen, however far the user drags.
  function clamp() {
    const map = $('map'), w = map.clientWidth, h = map.clientHeight;
    const right = ((colCount - 1) * COL + CARD) * view.z, bottom = (laneCount * laneHeight() - 40) * view.z;
    view.x = Math.min(w - 80, Math.max(80 - right, view.x));
    view.y = Math.min(h - 80, Math.max(80 - bottom, view.y));
  }
  function zoomTo(z, cx, cy) {
    const map = $('map');
    cx = cx ?? map.clientWidth / 2;
    cy = cy ?? map.clientHeight / 2;
    z = Math.min(1.6, Math.max(MIN_ZOOM, z));
    view.x = cx - (cx - view.x) * z / view.z;
    view.y = cy - (cy - view.y) * z / view.z;
    view.z = z;
    clamp();
    redraw();
  }
  function fit() {
    const map = $('map'), w = map.clientWidth, h = map.clientHeight - 56, mw = (colCount - 1) * COL + CARD, mh = laneCount * laneHeight() - 40;
    view.z = Math.min(1, Math.max(MIN_ZOOM, Math.min((w - 48) / mw, (h - 64) / mh)));
    view.x = (w - mw * view.z) / 2;
    view.y = (h - mh * view.z) / 2 + 12;
    // Too long to fit and still be readable: show the part around the current step.
    if (mw * view.z > w || mh * view.z > h) show(S.head.node, true);
    redraw();
  }
  // Pans just enough to show a step; 'center' puts it in the middle.
  function show(id, center) {
    if (!spot.has(id)) return;
    const map = $('map'), w = map.clientWidth, h = map.clientHeight, z = view.z, x = worldX(id) * z, y = worldY(id) * z, cw = CARD * z, ch = cardHeight() * z;
    if (center) { view.x = w / 2 - x - cw / 2; view.y = (h - 40) / 2 - y - ch / 2; }
    else {
      view.x = Math.min(w - 40 - x - cw, Math.max(40 - x, view.x));
      view.y = Math.max(34 - y, Math.min(h - (h > 330 ? 72 : 16) - y - ch, view.y));
    }
    redraw();
  }
  function onScreen(id) {
    if (!spot.has(id)) return false;
    const x = worldX(id) * view.z + view.x, y = worldY(id) * view.z + view.y;
    return x > -CARD * view.z && x < $('map').clientWidth && y > -cardHeight() * view.z && y < $('map').clientHeight;
  }

  function picture(n) {
    if (!n.img) return el('span', { class: 'noimg' }, icon(n.kind));
    return el('img', { src: n.img, alt: '', draggable: false, onerror: (ev) => ev.target.replaceWith(el('span', { class: 'noimg' }, icon(n.kind))) });
  }

  function starButton(n) {
    return el('button', { class: `icon${n.star ? ' on' : ''}`, title: n.star ? t('Remove star') : t('Star this step'), 'aria-label': n.star ? t('Remove star') : t('Star this step'),
      onclick: (ev) => { ev.stopPropagation(); call('star', { id: n.id, on: !n.star }); }, ondblclick: (ev) => ev.stopPropagation() }, icon('star'));
  }

  // --- the parts around the map ------------------------------------------------
  function drawHeader() {
    $('title').textContent = titleOf(S.info.title);
    $('title').title = S.info.path || titleOf(S.info.title);
    $('summary').textContent = `${tn(STEPS, S.info.steps)}, ${size(S.info.bytes)}`;
    $('record').setAttribute('aria-pressed', String(S.recording));
    $('record').lastElementChild.textContent = S.recording ? t('Recording') : t('Paused');
    $('record').title = S.recording ? t('Pause recording') : t('Resume recording');
    const count = new Map();
    for (const n of nodes.values()) count.set(n.branch, (count.get(n.branch) || 0) + 1);
    $('branches').replaceChildren(...S.branches.map((b) => el('div', { class: `chip${b.id === S.head.branch ? ' on' : ''}`, color: b.color },
      el('button', { title: b.id === S.head.branch ? t('{name}: current branch', { name: branchName(b) }) : t('Switch to {name}', { name: branchName(b) }), onclick: () => (b.tip === S.head.node && b.id === S.head.branch ? reveal(b.tip) : confirmGo(b.tip, () => call('branch_switch', { id: b.id }), t('Switch to {name}?', { name: branchName(b) }))) },
        el('i'), el('span', { textContent: branchName(b) }), el('small', { textContent: num(count.get(b.id) || 0) })),
      el('button', { title: t('Edit {name}', { name: branchName(b) }), 'aria-label': t('Edit {name}', { name: branchName(b) }), onclick: () => editBranch(b) }, icon('more')))));
    const n = nodes.get(S.head.node), b = branch(S.head.branch);
    $('here').textContent = n ? t('Step {id} on {branch}: {name}', { id: n.id, branch: branchName(b), name: labelOf(n) }) : '';
    $('back').disabled = !n || !n.parent;
    $('ahead').disabled = !n || !b || b.tip === n.id;
  }

  let wipe = 50; // where the before/after divider stands, in percent
  function drawDetail() {
    const box = $('detail'), n = nodes.get(selected);
    closeMenu();
    box.hidden = !n;
    if (!n) return;
    // Never redraw under someone who is typing.
    if (['step-name', 'step-note'].includes(document.activeElement?.id) && box.dataset.id === String(n.id)) return;
    const scroll = box.dataset.id === String(n.id) ? box.scrollTop : 0, sliding = document.activeElement?.id === 'wipe';
    box.dataset.id = n.id;
    const b = branch(n.branch), head = nodes.get(S.head.node), compare = head && head.id !== n.id, r = reach(n);
    const save = (ev) => { const v = ev.target.value.trim(); if (v && v !== labelOf(n)) call('rename', { id: n.id, label: v }); else ev.target.value = labelOf(n); };
    const facts = compare ? differences(n, head) : [];
    box.replaceChildren(
      pictures(n, compare ? head : null),
      el('div', { class: 'about' },
        el('div', { class: 'name' }, el('input', { id: 'step-name', value: labelOf(n), maxLength: 80, 'aria-label': t('Step name'), onchange: save, onkeydown: (ev) => ev.key === 'Enter' && ev.target.blur() }),
          starButton(n), el('button', { class: 'icon', title: t('Close details'), 'aria-label': t('Close details'), onclick: () => select(null) }, icon('close'))),
        el('div', { class: 'meta' }, el('span', { textContent: t('Step {id}', { id: n.id }) }), el('span', { class: 'tag', color: b?.color }, el('i'), branchName(b)), el('span', { textContent: when(n.time, true) }), n.size ? el('span', { textContent: size(n.size) }) : null),
        changesText(n) && el('p', { class: 'changes', textContent: changesText(n) }),
        facts.length > 0 && el('ul', { class: 'facts', 'aria-label': t('Compared with the current model') }, facts.map(([text, same]) => el('li', { class: same ? 'same' : '', textContent: text }))),
        el('div', { class: 'acts' },
          el('button', { class: 'primary', disabled: !r.ok, onclick: () => go(n.id) }, isHead(n.id) && !S.info.drifted ? t('You are here') : t('Go to this step')),
          el('button', { disabled: !r.ok && !isHead(n.id), onclick: () => newBranch(n) }, t('New branch')),
          el('button', { id: 'more', 'aria-haspopup': 'menu', disabled: !n.snap, onclick: (ev) => openMenu(ev.currentTarget, [
            [t('Place in model'), t('Adds this version as a component'), () => call('place', { id: n.id })],
            [t('Save as file…'), t('Saves this version as its own SketchUp file'), () => call('export', { id: n.id })]]) }, t('More'))),
        r.why && el('p', { class: 'why', textContent: r.why }),
        el('textarea', { id: 'step-note', rows: 1, placeholder: t('Add a note'), value: n.note || '', maxLength: 2000, 'aria-label': t('Note'), onchange: (ev) => call('note', { id: n.id, text: ev.target.value }) })));
    box.scrollTop = scroll;
    if (sliding && $('wipe')) $('wipe').focus();
  }

  // One picture, or this step on the left and the current model on the right of a movable divider.
  function pictures(n, head) {
    const shot = (m, cls) => {
      const none = () => el('div', { class: `noimg ${cls}`, textContent: t('No picture') });
      return m.img ? el('img', { class: cls, src: m.img, alt: t('Model at step {id}', { id: m.id }), draggable: false, onerror: (ev) => ev.target.replaceWith(none()) }) : none();
    };
    if (!head) return el('div', { class: 'shots' }, shot(n, ''));
    const box = el('div', { class: 'shots two' }, shot(head, 'after'), shot(n, 'before'), el('i', { class: 'bar' }),
      el('span', { class: 'cap left', textContent: t('This step') }), el('span', { class: 'cap right', textContent: t('Current') }),
      n.view !== head.view && el('span', { class: 'cap angle', textContent: t('Different viewpoints') }),
      el('input', { type: 'range', id: 'wipe', min: 0, max: 100, value: wipe, title: t('Drag to compare'), 'aria-label': t('Compare this step with the current model'),
        oninput: (ev) => { wipe = +ev.target.value; box.style.setProperty('--at', `${wipe}%`); } }));
    box.style.setProperty('--at', `${wipe}%`);
    return box;
  }

  // [text, is the same]; what differs comes first.
  function differences(a, b) {
    const both = a.s.deep && b.s.deep, get = (n, k) => (['scenes', 'tags', 'materials'].includes(k) ? n.s[k] : (both ? n.s.c : n.s.root)[k]) || 0;
    return Object.keys(THINGS).filter((k) => get(a, k) || get(b, k)).map((k) => {
      const x = get(a, k), y = get(b, k);
      return [x === y ? t('{what}, same', { what: tn(THINGS[k], x) }) : t('{what}, now {n}', { what: tn(THINGS[k], x), n: num(y) }), x === y];
    }).sort((p, q) => p[1] - q[1]);
  }

  function openMenu(button, items) {
    if (closeMenu()) return;
    const menu = el('div', { id: 'menu', role: 'menu' }, items.map(([label, help, fn]) => el('button', { role: 'menuitem', onclick: () => { closeMenu(); fn(); } }, label, el('small', { textContent: help }))));
    document.body.append(menu);
    const r = button.getBoundingClientRect(), m = menu.getBoundingClientRect();
    menu.style.left = `${Math.max(8, Math.min(r.left, innerWidth - m.width - 8))}px`;
    menu.style.top = `${r.top - m.height - 6 > 8 ? r.top - m.height - 6 : r.bottom + 6}px`;
    menu.firstChild.focus();
  }
  function closeMenu() {
    const open = $('menu');
    if (open) open.remove();
    return !!open;
  }

  function select(id) {
    selected = id;
    drawDetail();
    if (id) show(id); // after the details opened, so the step isn't left behind them
    else redraw();
  }
  function reveal(id) {
    if (view.z < DOTS) view.z = 1;
    show(id, true);
    select(id);
  }
  let nextMatch = 0;
  function jumpToMatch() {
    if (!matches || !matches.length) return;
    const id = matches[nextMatch % matches.length];
    nextMatch++;
    show(id, true);
    select(id);
  }

  // --- actions ----------------------------------------------------------------------
  function go(id) {
    const r = reach(nodes.get(id));
    if (!r.ok) { if (r.why) toast(r.why); return; }
    confirmGo(id, () => call('restore', { id }), t('Go to this step?'));
  }
  function confirmGo(id, action, title) {
    if (!S.settings.confirm_restore) return action();
    ask(title, t('The model changes to “{name}”. Your current step stays in the history.', { name: labelOf(nodes.get(id)) }), [[t('Cancel')], [t('Go there'), action, 'primary']]);
  }
  function ask(title, text, buttons, body) {
    const d = $('dialog');
    d.replaceChildren(el('h2', { textContent: title }), text ? el('p', { textContent: text }) : '', body || '',
      el('div', { class: 'buttons' }, buttons.map(([label, fn, cls]) => el('button', { class: cls || '', textContent: label, onclick: () => { d.close(); if (fn) fn(); } }))));
    d.showModal();
    const input = d.querySelector('input');
    if (input) { input.select(); input.onkeydown = (ev) => { if (ev.key === 'Enter') { ev.preventDefault(); d.querySelector('.primary').click(); } }; }
  }
  function newBranch(n) {
    const input = el('input', { id: 'branch-name', placeholder: t('Branch name'), maxLength: 60, 'aria-label': t('Branch name') });
    ask(t('New branch'), t('Starts at “{name}”. What you do next is recorded on this branch.', { name: labelOf(n) }), [[t('Cancel')], [t('Create branch'), () => call('branch_new', { id: n.id, name: input.value }), 'primary']], input);
  }
  function editBranch(b) {
    const input = el('input', { id: 'branch-name', value: branchName(b), maxLength: 60, 'aria-label': t('Branch name') });
    let color = b.color;
    const swatches = el('div', { class: 'swatches' }, COLORS.map((c) => el('button', { color: c, title: t(c), 'aria-label': t('Colour: {name}', { name: t(c) }), 'aria-pressed': String(c === color),
      onclick: (ev) => { color = c; for (const s of swatches.children) s.setAttribute('aria-pressed', String(s === ev.currentTarget)); } })));
    const own = [...nodes.values()].filter((n) => n.branch === b.id).length;
    const remove = () => ask(t('Delete {name}?', { name: branchName(b) }), t('Steps only on this branch: {n}. They are deleted with their snapshots, except those another branch grew from. This can’t be undone.', { n: num(own) }),
      [[t('Cancel')], [t('Delete branch'), () => call('branch_delete', { id: b.id }), 'danger']]);
    ask(t('Edit branch'), '', [...(b.id === S.head.branch ? [] : [[t('Delete…'), remove, 'danger']]), [t('Cancel')], [t('Save'), () => call('branch_edit', { id: b.id, name: input.value === branchName(b) ? null : input.value, color }), 'primary']], el('div', {}, input, swatches));
  }
  function toast(text, tone) {
    const box = $('toast');
    box.textContent = text;
    box.className = tone === 'error' ? 'error' : '';
    box.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { box.hidden = true; }, tone === 'error' ? 9000 : 4500);
  }

  // --- settings -----------------------------------------------------------------------
  // Lightest to heaviest. 'Detailed' is what a new installation starts with.
  const PRESETS = [
    ['Lightest#preset', 'For very big models or slow computers.', { snapshot_every: 10, snapshot_delay: 2, deep_scan_limit: 5000, thumbnails: false, thumbnail_width: 320, record_context: false, record_invisible: false, max_mb: 500, max_nodes: 500 }],
    ['Light#preset', 'For big models.', { snapshot_every: 5, snapshot_delay: 1, deep_scan_limit: 20000, thumbnails: true, thumbnail_width: 320, record_context: false, record_invisible: false, max_mb: 1024, max_nodes: 1000 }],
    ['Balanced#preset', 'Every action, with a snapshot of every second one.', { snapshot_every: 2, snapshot_delay: 0.5, deep_scan_limit: 50000, thumbnails: true, thumbnail_width: 320, record_context: true, record_invisible: true, max_mb: 2048, max_nodes: 2000 }],
    ['Detailed#preset', 'A snapshot of every action. Good for most models.', { snapshot_every: 1, snapshot_delay: 0, deep_scan_limit: 50000, thumbnails: true, thumbnail_width: 480, record_context: true, record_invisible: true, max_mb: 2048, max_nodes: 3000 }],
    ['Heaviest#preset', 'Large pictures, precise names and a very long history.', { snapshot_every: 1, snapshot_delay: 0, deep_scan_limit: 500000, thumbnails: true, thumbnail_width: 720, record_context: true, record_invisible: true, max_mb: 10240, max_nodes: 20000 }]
  ];
  const currentPreset = () => PRESETS.findIndex(([, , p]) => Object.keys(p).every((k) => S.settings[k] === p[k]));
  const PAGES = [
    ['Recording', [
      ['recording', 'Record actions', 'Every undoable action becomes a step.'],
      ['record_context', 'Opening and closing groups', 'Record entering and leaving groups and components.'],
      ['record_invisible', 'Actions with no measurable change', 'For example, when an extension stores data in the model.'],
      ['on_diverge', 'When you go back and do something new', 'Branching keeps the steps you went back from.', [['branch', 'Start a new branch'], ['discard', 'Delete the later steps']]]]],
    ['Snapshots', [
      ['snapshot_every', 'Save a snapshot every', '1 saves every step, 5 saves every fifth. Higher numbers use less disk space and time, but you can go back to the steps in between only while SketchUp’s Undo still remembers them.', [1, 25, 1, 'steps']],
      ['snapshot_delay', 'Snapshot delay', '0 saves right after each action. If SketchUp freezes briefly every time, try 1 or 2 seconds, so it saves when you pause. Steps you continue from sooner get no snapshot or picture.', [0, 10, 0.5, 'sec']],
      ['deep_scan_limit', 'Exact step names up to', 'To name a step, Branchline checks every edge and face for changes. In models bigger than this it compares only totals, which is faster but makes names less exact.', [0, 1000000, 10000, 'entities']],
      ['thumbnails', 'Save a picture of each step', 'Shown on the map and in the step details. Pictures take little space compared with snapshots.'],
      ['thumbnail_width', 'Picture size', 'Larger pictures are sharper when you compare steps. Only new steps are affected.', [[320, 'Small'], [480, 'Medium'], [720, 'Large']]]]],
    ['Going back', [
      ['prefer_undo', 'Use SketchUp’s undo when possible', 'Also brings back scenes and styles. Snapshots only bring back geometry, materials and tags.'],
      ['restore_camera', 'Restore the camera too', ''],
      ['confirm_restore', 'Ask before changing the model', '']]],
    ['Appearance', [
      ['language', 'Language', 'SketchUp’s own menu follows after a restart.', [['auto', 'Match system'], ['en', 'English'], ['uk', 'Українська']]],
      ['theme', 'Theme', '', [['auto', 'Match system'], ['light', 'Light'], ['dark', 'Dark']]],
      ['density', 'Step cards', '', [['comfortable', 'With pictures'], ['compact', 'Compact']]],
      ['click_action', 'Clicking a step', 'Double-clicking always goes there.', [['details', 'Shows its details'], ['go', 'Goes there right away']]],
      ['time_format', 'Times', '', [['relative', '5 min ago'], ['clock', '14:32']]],
      ['open_on_start', 'Open this window with SketchUp', '']]],
    ['Storage', [
      ['max_mb', 'Limit per model', 'Oldest snapshots go first. Starred steps, forks and branch ends are kept.', [100, 200000, 100, 'MB']],
      ['max_nodes', 'Steps per model', 'Oldest steps are removed first.', [50, 50000, 50, 'steps']],
      ['keep_unsaved_days', 'Keep histories of unsaved models', 'Until you save a model, its history waits in a temporary folder. This way you can recover work after a crash.', [1, 365, 1, 'days']]]]
  ];

  // Every setting that differs from a new installation: [key, label, spec], in the order of the pages.
  function changedSettings() {
    return PAGES.flatMap((p) => p[1]).filter(([key]) => S.settings[key] !== S.defaults[key]).map(([key, label, , spec]) => [key, label, spec]);
  }
  // A preset on its own is not a custom profile; anything changed besides it is.
  function customProfile() {
    const changes = changedSettings(), base = currentPreset();
    return changes.some(([key]) => base < 0 || !(key in PRESETS[base][2])) ? { changes, base } : null;
  }
  function valueText(v, spec) {
    if (!spec) return v ? t('On') : t('Off');
    if (Array.isArray(spec[0])) return t(spec.find((o) => o[0] === v)[1]);
    return { steps: () => tn(STEPS, v), days: () => tn('{n} day|{n} days', v), entities: () => tn('{n} entity|{n} entities', v),
      sec: () => t('{n} sec', { n: num(v, 2) }), MB: () => t('{n} MB', { n: num(v) }) }[spec[3]]();
  }

  function control(key, spec) {
    const v = S.settings[key], send = (x) => call('settings', { [key]: x }), id = `set-${key}`;
    if (!spec) return el('input', { type: 'checkbox', class: 'switch', id, checked: v, onchange: (ev) => send(ev.target.checked) });
    if (Array.isArray(spec[0])) return el('select', { id, onchange: (ev) => send(spec[ev.target.selectedIndex][0]) }, spec.map(([val, label]) => el('option', { textContent: t(label), selected: val === v })));
    const [min, max, step] = spec, unit = valueText(v, spec).replace(/^[\d\s.,]+/, '');
    return el('span', {}, el('input', { type: 'number', id, min, max, step, value: v, onchange: (ev) => (ev.target.value === '' || Number.isNaN(+ev.target.value) ? drawSettings() : send(+ev.target.value)) }), el('span', { class: 'unit', textContent: unit }));
  }

  let tab = 'Presets';
  function drawSettings() {
    const box = $('settings'), focus = document.activeElement && document.activeElement.id, old = box.querySelector('.page');
    const scroll = old && old.dataset.tab === tab ? old.scrollTop : 0;
    const tabs = ['Presets', ...PAGES.map((p) => p[0]), 'Projects'];
    const marks = { Presets: 'gauge', Recording: 'dot', Snapshots: 'scene', 'Going back': 'undo', Appearance: 'style', Storage: 'disk', Projects: 'folder' };
    const custom = customProfile();
    const pages = { Presets: presetPage, Projects: projectPage };
    box.replaceChildren(
      el('div', { class: 'top' }, el('button', { class: 'icon', title: t('Back to history'), 'aria-label': t('Back to history'), onclick: closeSettings }, icon('back')), el('h2', { textContent: t('Settings') }),
        el('button', { id: 'reset', textContent: t('Reset'), onclick: () => ask(t('Reset all settings?'), t('Your histories are not affected.'), [[t('Cancel')], [t('Reset settings'), () => call('settings_reset'), 'primary']]) })),
      el('div', { class: 'cols' },
        el('div', { class: 'tabs', role: 'tablist', 'aria-label': t('Settings') }, tabs.map((name, i) => el('button', { id: `tab-${i}`, role: 'tab', 'aria-selected': String(name === tab), onclick: () => { tab = name; drawSettings(); } }, icon(marks[name]), el('span', {}, t(name), name === 'Presets' && custom && el('small', { textContent: `${t('Custom profile')}: ${num(custom.changes.length)}` }))))),
        el('div', { class: 'page', role: 'tabpanel', 'aria-label': t(tab), 'data-tab': tab }, el('h3', { textContent: t(tab) }), (pages[tab] || settingPage)())));
    box.querySelector('.page').scrollTop = scroll;
    if (focus && $(focus)) $(focus).focus();
  }
  const outdated = () => S.version !== VERSION;
  function askRestart() {
    ask(t('Restart SketchUp'), t('Branchline was updated to version {version}. Save your model and restart SketchUp to finish the update. Until then, Settings can’t be opened.', { version: VERSION }), [[t('OK'), null, 'primary']]);
  }
  function openSettings() {
    if (!S) return;
    if (outdated()) { askRestart(); return; }
    $('settings').hidden = false;
    // Never leave an empty page behind.
    try { drawSettings(); } catch (e) { closeSettings(); toast(t('Something went wrong: {reason}', { reason: e.message }), 'error'); return; }
    call('library');
  }
  function closeSettings() {
    $('settings').hidden = true;
    drawAll();
    $('open-settings').focus();
  }
  const setting = (label, help, ctl, id) => el('div', { class: 'set' }, el('label', { class: 't', htmlFor: id || '' }, label, help ? el('small', { textContent: help }) : ''), ctl);

  function customCard({ changes, base }) {
    const about = tn('{n} change from the default preset, {name}|{n} changes from the default preset, {name}', changes.length, { name: t('Detailed#preset') });
    return el('section', { class: 'custom', id: 'custom', 'aria-label': t('Custom profile') },
      el('div', { class: 'head' }, icon('gear'), el('div', { class: 't' }, el('b', { textContent: t('Custom profile') }), el('span', { textContent: about })), el('span', { class: 'using', textContent: t('In use') })),
      el('ul', {}, changes.map(([key, label, spec]) => el('li', { 'data-key': key }, el('span', { class: 't', textContent: t(label) }),
        el('span', { class: 'v' }, el('b', { textContent: valueText(S.settings[key], spec) }), el('small', { textContent: t('Default: {value}', { value: valueText(S.defaults[key], spec) }) }))))),
      base < 0 && el('p', { textContent: t('Choosing a preset below replaces your recording and snapshot settings and storage limits.') }));
  }
  function presetPage() {
    const now = currentPreset(), custom = customProfile();
    const facts = (p) => [p.snapshot_every === 1 ? t('Snapshot of every step') : tn('Snapshot every {n} step|Snapshot every {n} steps', p.snapshot_every), p.thumbnails ? { 320: t('small pictures'), 480: t('medium pictures'), 720: t('large pictures') }[p.thumbnail_width] : t('no pictures'), t('up to {size} per model', { size: size(p.max_mb * 1048576) })].join(', ');
    return [el('p', { class: 'lead', textContent: t('Choose how much to keep, or fine-tune it on the other pages.') }), custom ? customCard(custom) : '',
      el('div', { class: 'presets', role: 'radiogroup', 'aria-label': t('Presets') }, PRESETS.map(([name, about, p], i) => el('button', { id: `preset-${i}`, role: 'radio', 'aria-checked': String(i === now), onclick: () => call('settings', p) },
        el('span', { class: 'weight', 'aria-hidden': 'true' }, PRESETS.map((_, k) => el('i', { class: k <= i ? 'full' : '' }))),
        el('span', { class: 't' }, el('b', { textContent: t(name) }), el('span', { textContent: t(about) }), el('small', { textContent: facts(p) })),
        i === now && el('span', { class: 'using', textContent: custom ? t('Base') : t('In use') })))),
      now >= 0 && now < 2 ? el('p', { class: 'why', textContent: t('With this preset, opening groups and actions with no measurable change are not recorded.') }) : ''];
  }
  function settingPage() {
    const rows = PAGES.find((p) => p[0] === tab)[1].map(([key, label, help, spec]) => setting(t(label), help && t(help), control(key, spec), `set-${key}`));
    if (tab === 'Snapshots') rows.unshift(el('p', { class: 'lead', textContent: t('A snapshot is a full copy of your model, saved so you can return to that step later. On the zoomed-out map, filled circles have a snapshot and empty ones don’t. When a model reaches its limit in Storage, its oldest snapshots are deleted.') }));
    if (tab === 'Storage') rows.unshift(el('p', { class: 'lead', textContent: t('Histories are kept next to the model: house.skp gets a folder named house.branchline with its first change. Keep the two together when you move or copy a model. In cloud folders such as OneDrive, the history is synced too.') }));
    if (tab === 'Appearance') rows.push(el('p', { class: 'why', textContent: t('Branchline {version}. To set shortcuts, open SketchUp’s Preferences, choose Shortcuts and search for Branchline.', { version: S.version }) }));
    return rows;
  }
  const PROJECTS = '{n} project|{n} projects';
  const ORDERS = { size: [(a, b) => b.bytes - a.bytes, 'Largest first'], old: [(a, b) => a.updated - b.updated, 'Longest unused first'], new: [(a, b) => b.updated - a.updated, 'Last used first'], name: [(a, b) => a.title.localeCompare(b.title), 'By name'] };
  const PERIODS = [[30, '1 month'], [90, '3 months'], [180, '6 months'], [365, '1 year']];
  const total = (items) => items.reduce((sum, h) => sum + h.bytes, 0);

  function projectPage() {
    if (!library) return el('p', { textContent: t('Loading…') });
    const all = library.items, bySize = [...all].sort(ORDERS.size[0]), sum = total(all);
    const color = new Map(bySize.map((h, i) => [h.id, i < COLORS.length - 1 ? COLORS[i] : 'slate']));
    const pick = (items) => { for (const h of items) picked.add(h.id); drawSettings(); };
    const idle = all.filter((h) => h.id !== library.current && !h.open && Date.now() / 1000 - h.updated > unused * 86400);
    const lost = all.filter((h) => h.state === 'missing' && !h.open);
    const suggest = (id, label, items) => el('div', { class: 'set' }, el('div', { class: 't' }, label), el('span', { class: 'unit', textContent: items.length ? `${tn(PROJECTS, items.length)}, ${size(total(items))}` : t('None') }), el('button', { id, disabled: !items.length, textContent: t('Select'), onclick: () => pick(items) }));
    const choice = (id, label, options, value, fn) => el('select', { id, 'aria-label': label, onchange: (ev) => { fn(options[ev.target.selectedIndex][0]); drawSettings(); } }, options.map(([v, text]) => el('option', { textContent: t(text), selected: v === value })));
    const facts = [tn(PROJECTS, all.length), library.free ? t('{size} free on {drive}', { size: size(library.free), drive: library.drive }) : null].filter(Boolean).join(' · ');
    return [
      el('div', { class: 'usage' }, el('b', { textContent: size(sum) }), el('span', { textContent: facts })),
      el('div', { class: 'bar', 'aria-hidden': 'true' }, bySize.map((h) => el('i', { style: `flex-grow: ${h.bytes}`, color: color.get(h.id), title: `${titleOf(h.title) || t('Untitled')}: ${size(h.bytes)}` }))),
      suggest('pick-idle', [t('Not used for'), ' ', choice('unused', t('Not used for'), PERIODS, unused, (v) => { unused = v; })], idle),
      lost.length ? suggest('pick-lost', t('Model file not found'), lost) : '',
      el('div', { class: 'sort' }, choice('order', t('Sort'), Object.entries(ORDERS).map(([k, v]) => [k, v[1]]), order, (v) => { order = v; })),
      el('div', { class: 'projects' }, [...all].sort(ORDERS[order][0]).map((h) => projectCard(h, color.get(h.id)))),
      picked.size ? pickedBar(all.filter((h) => picked.has(h.id))) : ''];
  }
  function projectCard(h, color) {
    const title = titleOf(h.title) || t('Untitled'), mine = h.id === library.current;
    const badge = mine || h.open ? t('Open now') : { missing: t('Model file not found'), unsaved: t('Never saved') }[h.state];
    const none = () => el('div', { class: 'noimg', textContent: t('No picture') });
    return el('div', { class: `project${picked.has(h.id) ? ' on' : ''}`, color, title: h.path || h.dir || '' },
      el('label', {}, el('input', { type: 'checkbox', id: `pick-${h.id}`, checked: picked.has(h.id), 'aria-label': title, onchange: (ev) => { if (ev.target.checked) picked.add(h.id); else picked.delete(h.id); drawSettings(); } }),
        el('div', { class: 'pic' }, h.img ? el('img', { src: h.img, alt: '', draggable: false, onerror: (ev) => ev.target.replaceWith(none()) }) : none(), badge && el('span', { class: `now${h.state === 'missing' ? ' lost' : ''}`, textContent: badge })),
        el('b', {}, el('i'), title), el('small', { textContent: `${size(h.bytes)} · ${tn(STEPS, h.steps)}` }), el('small', { textContent: when(h.updated, true) })),
      el('button', { class: 'icon', id: `more-${h.id}`, 'aria-haspopup': 'menu', 'aria-label': t('More for {name}', { name: title }), onclick: (ev) => openMenu(ev.currentTarget, [
        [t('Open folder'), h.path || t('Shows the history files'), () => call('open_folder', { id: h.id })],
        [t('Save latest…'), t('Save the latest version as a SketchUp file'), () => call('library_export', { id: h.id })],
        [t('Slim down…'), t('Delete old snapshots, keep the map'), () => slimDown([h])],
        ...(mine || h.open ? [] : [[t('Delete…'), t('Delete this history'), () => deleteHistories([h])]])]) }, icon('more')));
  }
  function pickedBar(items) {
    const closed = items.filter((h) => h.id !== library.current && !h.open);
    return el('div', { class: 'picked' }, el('b', { textContent: t('Selected: {n}, {size}', { n: num(items.length), size: size(total(items)) }) }),
      el('button', { id: 'pick-none', textContent: t('Clear'), onclick: () => { picked.clear(); drawSettings(); } }),
      el('button', { id: 'pick-slim', textContent: t('Slim down…'), onclick: () => slimDown(items) }),
      el('button', { id: 'pick-delete', class: 'danger', disabled: !closed.length, title: closed.length ? '' : t('An open project can’t be deleted.'), textContent: t('Delete…'), onclick: () => deleteHistories(closed, items.length - closed.length) }));
  }
  const named = (items, one, many) => (items.length === 1 ? t(one, { name: titleOf(items[0].title) || t('Untitled') }) : tn(many, items.length));
  function deleteHistories(items, skipped) {
    ask(named(items, 'Delete the history of {name}?', 'Delete {n} history?|Delete {n} histories?'),
      `${t('All steps and snapshots are deleted, which frees {size}. Model files are not touched. This can’t be undone.', { size: size(total(items)) })}${skipped ? ` ${t('The open project is skipped.')}` : ''}`,
      [[t('Cancel')], [t('Delete'), () => call('library_delete', { ids: items.map((h) => h.id) }), 'danger']]);
  }
  function slimDown(items) {
    ask(named(items, 'Slim down the history of {name}?', 'Slim down {n} history?|Slim down {n} histories?'),
      t('The map, names, notes and pictures stay. Snapshots are deleted, except for the latest step, starred steps, branch ends and points where branches split. You can’t return to the other steps. This can’t be undone.'),
      [[t('Cancel')], [t('Slim down'), () => call('library_slim', { ids: items.map((h) => h.id) }), 'danger']]);
  }

  // --- wiring ------------------------------------------------------------------------------
  const night = window.matchMedia('(prefers-color-scheme: dark)');
  function applyLook() {
    if (!S) return;
    const theme = S.settings.theme;
    document.documentElement.dataset.theme = theme === 'auto' ? (night.matches ? 'dark' : 'light') : theme;
    document.documentElement.dataset.density = S.settings.density;
  }
  const fixed = []; // text written in index.html
  function readFixed() {
    for (const e of document.querySelectorAll('header *, main *, main, footer *, nav, #detail')) {
      for (const a of ['title', 'aria-label', 'placeholder']) if (e.getAttribute(a)) fixed.push([e, a, e.getAttribute(a)]);
      if (!e.children.length && e.textContent.trim()) fixed.push([e, null, e.textContent.trim()]);
    }
  }
  function applyLanguage(m) {
    if (!m.language) return;
    lang = m.language;
    words = m.strings || {};
    rules = new Intl.PluralRules(lang);
    document.documentElement.lang = lang;
    for (const [e, a, text] of fixed) { if (a) e.setAttribute(a, t(text)); else e.textContent = t(text); }
  }
  function drawAll() {
    layout();
    refilter();
    drawHeader();
    drawDetail();
    redraw();
  }

  function receive(m) {
    if (m.type === 'idle') { $('busy').hidden = true; return; }
    if (m.type === 'toast') { toast(m.text, m.tone); return; }
    if (m.type === 'library') { library = m; for (const id of picked) if (!m.items.some((h) => h.id === id)) picked.delete(id); if (S && !$('settings').hidden) drawSettings(); return; }
    if (m.type === 'settings') { S.settings = m.settings; applyLanguage(m); applyLook(); if (!$('settings').hidden) drawSettings(); drawAll(); return; }
    if (m.type !== 'init' && m.type !== 'patch') return;
    const before = S && S.head.node, follow = m.type === 'init' || onScreen(before);
    if (m.type === 'init') { nodes.clear(); selected = null; S = m; applyLanguage(m); applyLook(); }
    else Object.assign(S, { branches: m.branches, head: m.head, info: m.info, undoable: m.undoable, recording: m.recording });
    for (const n of m.nodes) nodes.set(n.id, n);
    for (const id of m.removed || []) nodes.delete(id);
    if (selected && !nodes.has(selected)) selected = null;
    // Follow along while the user works, but leave them alone when they are looking at older steps.
    if (selected && selected === before && before !== S.head.node) selected = S.head.node;
    drawAll();
    if (m.type === 'init') {
      view.z = 1;
      view.x = 40;
      view.y = 40;
      show(S.head.node);
      if (outdated() && !$('dialog').open) askRestart();
    } else if (before !== S.head.node && follow) show(S.head.node);
  }

  function keys(ev) {
    if (ev.key === 'Escape' && closeMenu()) return;
    if (ev.key === 'Escape' && !$('settings').hidden && !$('dialog').open) { closeSettings(); return; }
    if ($('dialog').open || !$('settings').hidden || !S) return;
    if (/INPUT|TEXTAREA|SELECT/.test(ev.target.tagName)) { if (ev.key === 'Escape') { ev.target.blur(); $('map').focus(); } else if (ev.key === 'Enter' && ev.target.id === 'search') { jumpToMatch(); } return; }
    if (ev.ctrlKey || ev.metaKey || ev.altKey) return;
    const id = selected ?? S.head.node, n = nodes.get(selected), p = spot.get(id);
    const beside = (dir) => [...spot].filter(([, q]) => (q.lane - p.lane) * dir > 0)
      .sort((a, b) => Math.abs(a[1].lane - p.lane) - Math.abs(b[1].lane - p.lane) || Math.abs(a[1].col - p.col) - Math.abs(b[1].col - p.col))[0]?.[0];
    const later = () => { const kids = [...nodes.values()].filter((k) => k.parent === id); return (kids.find((k) => k.branch === nodes.get(id).branch) || kids[0])?.id; };
    const arrows = { ArrowLeft: () => nodes.get(id).parent, ArrowRight: later, ArrowUp: () => beside(-1), ArrowDown: () => beside(1) };
    if (!p) return;
    if (arrows[ev.key]) select((selected && arrows[ev.key]()) || id);
    else if (ev.key === '+' || ev.key === '=') zoomTo(view.z * 1.25);
    else if (ev.key === '-') zoomTo(view.z / 1.25);
    else if (ev.key === '0') fit();
    else if (ev.key === 'Enter' && n && ev.target.tagName !== 'BUTTON') go(n.id);
    else if (ev.key === 'b' && n && (reach(n).ok || isHead(n.id))) newBranch(n);
    else if (ev.key === 's' && n) call('star', { id: n.id, on: !n.star });
    else if (ev.key === '/') $('search').focus();
    else if (ev.key === 'Escape') select(null);
    else return;
    ev.preventDefault();
  }

  readFixed();
  $('open-settings').append(icon('gear'));
  $('github').onclick = () => call('github');
  $('back').append(icon('back'));
  $('ahead').append(icon('ahead'));
  $('open-settings').onclick = openSettings;
  $('record').onclick = () => S && call('record', { on: !S.recording });
  $('back').onclick = () => call('step', { by: -1 });
  $('ahead').onclick = () => call('step', { by: 1 });
  $('here').onclick = () => S && reveal(S.head.node);
  $('search').oninput = $('filter').onchange = () => { if (S) { nextMatch = 0; refilter(); redraw(); } };
  $('found').onclick = jumpToMatch;
  $('zoom-in').append(icon('plus'));
  $('zoom-out').append(icon('minus'));
  $('zoom-in').onclick = () => zoomTo(view.z * 1.3);
  $('zoom-out').onclick = () => zoomTo(view.z / 1.3);
  $('fit').onclick = () => S && fit();

  // Same hands as in SketchUp: the wheel zooms at the pointer, dragging pans.
  const map = $('map');
  map.addEventListener('wheel', (ev) => {
    if (!S) return;
    ev.preventDefault();
    if (ev.shiftKey || (ev.deltaX && !ev.ctrlKey)) {
      view.x -= ev.deltaX || ev.deltaY;
      if (ev.deltaX) view.y -= ev.deltaY;
      clamp();
      redraw();
      return;
    }
    const r = map.getBoundingClientRect();
    zoomTo(view.z * Math.exp(-Math.max(-150, Math.min(150, ev.deltaY)) * 0.0015), ev.clientX - r.left, ev.clientY - r.top);
  }, { passive: false });
  let drag = null;
  const hit = (ev) => { const top = document.elementFromPoint(ev.clientX, ev.clientY); const e = top && top.closest('#map [data-id]'); return e ? +e.dataset.id : null; };
  map.addEventListener('pointerdown', (ev) => {
    if (!S || ev.button > 1 || ev.target.closest('.zoom, #overview')) return;
    if (ev.button === 1) ev.preventDefault();
    drag = { x: ev.clientX, y: ev.clientY, vx: view.x, vy: view.y, id: ev.button === 0 ? hit(ev) : null, moved: false };
    map.setPointerCapture(ev.pointerId);
  });
  map.addEventListener('pointermove', (ev) => {
    if (!drag) return;
    const dx = ev.clientX - drag.x, dy = ev.clientY - drag.y;
    if (!drag.moved && Math.hypot(dx, dy) < 5) return;
    drag.moved = true;
    map.classList.add('grab');
    view.x = drag.vx + dx;
    view.y = drag.vy + dy;
    clamp();
    redraw();
  });
  let lastTap = { id: null, t: 0 };
  function endDrag(ev) {
    if (!drag) return;
    const { id, moved } = drag;
    drag = null;
    map.classList.remove('grab');
    if (moved || ev.type === 'pointercancel') return;
    if (id === null) { if (ev.button === 0) select(null); return; }
    // Cards are redrawn after the first click, so a double-click is recognised by step, not element.
    const twice = lastTap.id === id && ev.timeStamp - lastTap.t < 450;
    lastTap = { id: twice ? null : id, t: ev.timeStamp };
    if (S.settings.click_action === 'go' && !twice) { selected = id; drawDetail(); redraw(); if (!isHead(id)) go(id); }
    else if (twice) { if (!isHead(id)) go(id); } else select(id);
  }
  map.addEventListener('pointerup', endDrag);
  map.addEventListener('pointercancel', endDrag);
  const over = $('overview');
  const travel = (ev) => {
    const r = over.getBoundingClientRect();
    view.x = map.clientWidth / 2 - (ev.clientX - r.left - 8) / mini.k * view.z;
    view.y = map.clientHeight / 2 - (ev.clientY - r.top - 6) / mini.ky * view.z;
    clamp();
    redraw();
  };
  over.addEventListener('pointerdown', (ev) => { over.setPointerCapture(ev.pointerId); travel(ev); });
  over.addEventListener('pointermove', (ev) => { if (ev.buttons & 1) travel(ev); });
  new ResizeObserver(() => S && redraw()).observe(map);
  night.addEventListener('change', () => { applyLook(); });
  setInterval(() => { if (S && !document.hidden && $('settings').hidden) redraw(); }, 60000);
  document.addEventListener('keydown', keys);
  document.addEventListener('pointerdown', (ev) => { if (!ev.target.closest('#menu, #more')) closeMenu(); }, true);
  window.addEventListener('DOMContentLoaded', () => call('ready'));
  return { receive };
})();
