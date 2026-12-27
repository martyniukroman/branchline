// Checks that every visible text has a Ukrainian translation and that nothing in the file is stale:  node test/i18n_test.js
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, '../src/branchline'), read = (f) => fs.readFileSync(path.join(dir, f), 'utf8');
const uk = JSON.parse(read('i18n/uk.json')), used = new Set(), problems = [];
const all = (text, re) => { for (const m of text.matchAll(re)) used.add(m[1]); };
const js = read('ui/app.js'), html = read('ui/index.html');
all(js, /\btn?\('((?:[^'\\]|\\.)+)'/g);
const table = (name, end) => { const i = js.indexOf(`const ${name} = `), j = js.indexOf(end, i); return Function(`return ${js.slice(js.indexOf('=', i) + 1, j + end.length).replace(/;\s*$/, '')}`)(); };
for (const x of Object.values(table('THINGS', '};'))) used.add(x);
used.add('{n} step|{n} steps');
for (const [name, about] of table('PRESETS', '\n  ];')) used.add(name).add(about);
for (const [title, rows] of table('PAGES', '\n  ];')) {
  used.add(title);
  for (const [, label, help, spec] of rows) {
    [label, help].filter(Boolean).forEach((x) => used.add(x));
    if (spec) (Array.isArray(spec[0]) ? spec.map((o) => o[1]) : []).filter((x) => /[a-z]/i.test(x) && x !== 'English' && x !== 'Українська').forEach((x) => used.add(x));
  }
}
used.add('Presets').add('Projects');
used.add('{n} project|{n} projects');
for (const m of js.slice(js.indexOf('const ORDERS'), js.indexOf('const total')).matchAll(/, '([^']+)'\]/g)) used.add(m[1]);
for (const m of js.matchAll(/named\(items, '([^']+)', '([^']+)'/g)) used.add(m[1]).add(m[2]);
table('COLORS', '];').forEach((c) => used.add(c));
all(html.replace(/<svg[\s\S]*?<\/svg>/g, ''), /(?:title|aria-label|placeholder)="([^"]+)"/g);
all(html.replace(/<title>.*<\/title>/, ''), />([^<>\n]*[A-Za-z][^<>\n]*)<\//g);
const rb = ['session', 'panel', 'main'].map((f) => read(`${f}.rb`)).join('\n');
all(rb, /(?:\bt\(|failure\(|complain\(|\berror\(|success\(|raise |guard\(|\|\| |'text' => )'([^'\n]{8,})'/g);
all(rb, /command\('([^']+)'/g);
all(rb, /command\('[^']+', '[^']+', '([^']+)'/g);
all(rb, /^\s+'(Geometry restored[^']+)'/gm);
all(read('store.rb'), /return '([^']+)'/g);
const steps = new Set(), sum = read('summary.rb'), add = (re, text) => { for (const m of text.matchAll(re)) steps.add(m[1]); };
add(/=> '([^']+)'/g, sum.slice(sum.indexOf('TOOLS = {'), sum.indexOf('}.freeze', sum.indexOf('TOOLS = {'))));
add(/'((?:[A-Z][\w/]*)(?: [\w/]+)*)'/g, sum.slice(sum.indexOf('def describe'), sum.indexOf('def kind_of')).replace(/'\w+Tool'/g, ''));
['Paint {name}', 'Make group', 'Make component', 'Add group', 'Add component'].forEach((x) => steps.add(x));
add(/add_step\([^\n]*?'([A-Z][^']+)'/g, rb); add(/'(Opened model|New model|Open group|Close group)'/g, rb);
steps.forEach((x) => used.add(`step:${x}`));
const holes = (x) => [...new Set(x.match(/\{\w+\}/g) || [])].sort().join();
for (const k of used) if (!uk[k]) problems.push(`missing: ${k}`);
for (const [k, v] of Object.entries(uk)) {
  if (!used.has(k)) problems.push(`not used: ${k}`);
  if (holes(k) !== holes(v)) problems.push(`placeholders differ: ${k}`);
  if (k.includes('|') && v.split('|').length !== 3) problems.push(`needs 3 plural forms: ${k}`);
}
const version = (text) => (/(?:VERSION|release) = '([\d.]+)'/.exec(text) || [])[1];
if (!version(js) || version(js) !== version(fs.readFileSync(path.join(dir, '../branchline.rb'), 'utf8'))) problems.push('VERSION differs between app.js and branchline.rb');
console.log(problems.length ? problems.join('\n') : `ALL PASSED (${used.size} texts)`);
process.exitCode = problems.length ? 1 : 0;
