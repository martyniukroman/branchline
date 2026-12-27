// Fake Ruby side, so the panel can be opened in a normal browser. Not part of the plugin.
(() => {
  const defaults = { recording: true, record_context: true, record_invisible: true, on_diverge: 'branch', snapshot_every: 1, snapshot_delay: 0, deep_scan_limit: 50000, thumbnails: true, thumbnail_width: 480, prefer_undo: true, restore_camera: false, confirm_restore: false, max_mb: 2048, max_nodes: 3000, keep_unsaved_days: 14, language: 'auto', theme: 'auto', density: 'comfortable', click_action: 'details', time_format: 'relative', open_on_start: false };
  const art = {
    floor: '<path d="M90 150l70-30 70 30-70 30z" fill="#fff" stroke="#333"/>',
    box: '<path d="M90 105l70 30v45l-70-30z" fill="#ddd" stroke="#333"/><path d="M230 105l-70 30v45l70-30z" fill="#f6f6f6" stroke="#333"/><path d="M90 105l70-30 70 30-70 30z" fill="#fff" stroke="#333"/>',
    roof: '<path d="M90 112l70 30v38l-70-30z" fill="#ddd" stroke="#333"/><path d="M230 112l-70 30v38l70-30z" fill="#f6f6f6" stroke="#333"/><path d="M90 112l35-55 70 30-35 55z" fill="R" stroke="#333"/><path d="M195 87l35 25-70 30z" fill="#f6f6f6" stroke="#333"/>',
    tall: '<path d="M90 70l70 30v80l-70-30z" fill="#ddd" stroke="#333"/><path d="M230 70l-70 30v80l70-30z" fill="#f6f6f6" stroke="#333"/><path d="M90 70l70-30 70 30-70 30z" fill="R" stroke="#333"/><path d="M175 115l40-17v22l-40 17z" fill="G" stroke="#333"/>'
  };
  const img = (k, r = '#fff', g = '#fff') => 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 320 200"><path fill="#cfe0ec" d="M0 0h320v110H0z"/><path fill="#b9c4a8" d="M0 110h320v90H0z"/>${(art[k] || '').replace('"R"', `"${r}"`).replace('"G"', `"${g}"`)}</svg>`);
  const now = Math.floor(Date.now() / 1000);
  let id = 0; const nodes = [];
  const add = (parent, branch, label, kind, d, pic, c, more) => { id++; nodes.push(Object.assign({ id, parent, branch, label, kind, d, img: pic, snap: `${id}.skp`, size: 210000 + id * 9000, time: now - (40 - id) * 170, s: { deep: true, c, root: c, scenes: 1, tags: 2, materials: 1 } }, more)); return id; };
  const C = (edges, faces, groups = 0, components = 0) => ({ edges, faces, groups, components, other: 0 });
  let a = add(null, 1, 'New model', 'start', null, img(''), C(0, 0));
  a = add(a, 1, 'Rectangle', 'draw', { edges: 4, faces: 1 }, img('floor'), C(4, 1));
  const f = a = add(a, 1, 'Push/Pull', 'extrude', { edges: 8, faces: 5 }, img('box'), C(12, 6), { star: true });
  a = add(a, 1, 'Line', 'draw', { edges: 1, faces: 1 }, img('box'), C(13, 7));
  const m = a = add(a, 1, 'Move', 'move', { moved: true }, img('roof'), C(13, 7), { note: 'Client likes this pitch' });
  a = add(a, 1, 'Paint Terracotta', 'paint', { paint: ['Terracotta', 2] }, img('roof', '#d1603d'), C(13, 7));
  let b = add(f, 2, 'Push/Pull', 'extrude', { box: true }, img('tall'), C(12, 6));
  b = add(b, 2, 'Rectangle', 'draw', { edges: 4, faces: 1 }, img('tall'), C(16, 7));
  a = add(a, 1, 'Make group', 'group', { edges: -13, faces: -7, groups: 1 }, img('roof', '#d1603d'), C(0, 0, 1));
  b = add(b, 2, 'Paint Glass blue', 'paint', { paint: ['Glass blue', 1] }, img('tall', '#fff', '#5b9bd5'), C(16, 7));
  let c = add(m, 3, 'Paint Slate <b>tile</b>', 'paint', { paint: ['Slate', 2] }, img('roof', '#5d6a78'), C(13, 7), { snap: null, pruned: true });
  c = add(c, 3, 'Open group', 'context', null, img('roof', '#5d6a78'), C(13, 7));
  b = add(b, 2, 'Paint Zinc', 'paint', { paint: ['Zinc', 1] }, img('tall', '#9aa7b4', '#5b9bd5'), C(16, 7));
  const old = new URLSearchParams(location.search).get('old'); // ?old=1.0.0 acts like SketchUp after an update without a restart
  const long = Number(new URLSearchParams(location.search).get('steps') || 0);
  for (let i = 0; i < long; i++) { const which = i % 3; const p = [a, b, c][which]; const n = add(p, which + 1, 'Line', 'draw', { edges: 1 }, img('box'), C(20 + i, 9)); if (!which) a = n; else if (which === 1) b = n; else c = n; }
  const branches = [{ id: 1, name: 'Main', color: 'blue', tip: a }, { id: 2, name: 'Flat roof', color: 'red', tip: b }, { id: 3, name: 'Slate', color: 'green', tip: c }, { id: 4, name: 'For client', color: 'amber', tip: f }];
  let head = { node: b, branch: 2 }, settings = { ...defaults, language: new URLSearchParams(location.search).get('lang') || 'auto' }, histories = [
    ['x', 'Garden house', 'C:/models/garden house.skp', nodes.length, 4.2e6, 0, 'ok', img('tall', '#9aa7b4', '#5b9bd5'), true], ['k', 'Kitchen v2', 'C:/Users/you/Desktop/Kitchen v2.skp', 240, 1.93e9, 136, 'ok', img('roof', '#5d6a78')],
    ['w', 'Wardrobe', 'D:/old/Wardrobe.skp', 64, 6.7e8, 240, 'missing', img('box')], ['o', 'Office with a rather long project name', 'C:/models/office.skp', 105, 2.147e9, 12, 'ok', img('tall', '#d1603d', '#5b9bd5')],
    ['y', 'Unsaved model', null, 41, 1.9e7, 1, 'unsaved', null], ['p', 'Pergola', 'C:/models/pergola.skp', 31, 2.4e8, 410, 'ok', img('roof', '#d1603d')]
  ].map(([id, title, path, steps, bytes, days, state, pic, open]) => ({ id, title, path, steps, bytes, updated: now - days * 86400, state, img: pic, open: !!open }));
  const state = () => ({ branches, head, undoable: [f], recording: settings.recording, info: { title: 'Garden house', path: 'C:/models/garden house.skp', steps: nodes.length, bytes: 4.2e6, drifted: false } });
  const send = (type, x) => BL.receive(JSON.parse(JSON.stringify({ type, ...x })));
  let uk = {};
  const words = () => { const l = settings.language === 'auto' ? (navigator.language.startsWith('uk') ? 'uk' : 'en') : settings.language; return { language: l, strings: l === 'uk' ? uk : {} }; };
  const patch = (ns = [], removed = []) => send('patch', { ...state(), nodes: ns, removed });
  const at = (i) => nodes.find((n) => n.id === i);
  const calls = window.demoCalls = [];
  const go = (n, br) => { head = { node: n, branch: br || at(n).branch }; patch(); };
  const does = {
    ready: async () => { uk = await (await fetch('uk.json')).json(); send('init', { ...state(), nodes, settings, ...(old ? {} : { defaults }), ...words(), version: old || '1.1.2' }); },
    restore: (x) => go(x.id), step: (x) => { const n = at(head.node); const t = x.by < 0 ? n.parent : nodes.find((k) => k.parent === n.id && k.branch === head.branch)?.id; if (t) go(t); },
    star: (x) => { at(x.id).star = x.on; patch([at(x.id)]); }, note: (x) => { at(x.id).note = x.text; patch([at(x.id)]); }, rename: (x) => { Object.assign(at(x.id), { label: x.label, named: true }); patch([at(x.id)]); },
    branch_new: (x) => { const i = Math.max(...branches.map((q) => q.id)) + 1; branches.push({ id: i, name: x.name || `Branch ${i - 1}`, color: 'violet', tip: x.id }); go(x.id, i); },
    branch_edit: (x) => { Object.assign(branches.find((q) => q.id === x.id), { ...(x.name && { name: x.name }), color: x.color }); patch(); },
    branch_switch: (x) => go(branches.find((q) => q.id === x.id).tip, x.id),
    branch_delete: (x) => { branches.splice(branches.findIndex((q) => q.id === x.id), 1); const gone = nodes.filter((n) => n.branch === x.id).map((n) => n.id); for (const g of gone) nodes.splice(nodes.indexOf(at(g)), 1); patch([], gone); },
    settings: (x) => { Object.assign(settings, x); send('settings', { settings, ...words() }); }, settings_reset: () => { settings = { ...defaults }; send('settings', { settings, ...words() }); },
    record: (x) => { settings.recording = x.on; send('settings', { settings, ...words() }); patch(); },
    library: () => send('library', { items: histories, current: 'x', drive: 'C:', free: 7.83e11 }), library_delete: (x) => { histories = histories.filter((h) => !x.ids.includes(h.id)); does.library(); },
    library_slim: (x) => { for (const h of histories) if (x.ids.includes(h.id)) h.bytes *= 0.1; does.library(); },
    github: () => window.open('https://github.com/martyniukroman'),
    place: () => send('toast', { text: 'Click in the model to place it.' })
  };
  window.demoDraw = () => { const br = branches.find((q) => q.id === head.branch); let bid = br.id; if (br.tip !== head.node) { bid = Math.max(...branches.map((q) => q.id)) + 1; branches.push({ id: bid, name: `Branch ${bid - 1}`, color: 'teal' }); } const n = add(head.node, bid, 'Line', 'draw', { edges: 1 }, img('box'), C(14, 7)); branches.find((q) => q.id === bid).tip = n; head = { node: n, branch: bid }; patch([at(n)]); };
  window.sketchup = { call: (action, json) => { calls.push([action, json]); setTimeout(() => { (does[action] || (() => {}))(JSON.parse(json || '{}')); send('idle'); }, 20); } };
})();
