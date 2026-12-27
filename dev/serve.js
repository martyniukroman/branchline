// Serves the panel with the fake Ruby side: node dev/serve.js, then open http://localhost:4173
const http = require('http'), fs = require('fs'), path = require('path');
const ui = path.join(__dirname, '../src/branchline/ui'), types = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.json': 'application/json' };
http.createServer((q, r) => {
  const name = path.basename(new URL(q.url, 'http://x').pathname) || 'index.html';
  const file = name === 'demo.js' ? path.join(__dirname, name) : name === 'uk.json' ? path.join(ui, '../i18n', name) : path.join(ui, name);
  if (!fs.existsSync(file)) { r.writeHead(404); return r.end(); }
  let body = fs.readFileSync(file);
  if (name === 'index.html') body = String(body).replace('<script src="app.js">', '<script src="demo.js"></script><script src="app.js">');
  r.writeHead(200, { 'content-type': types[path.extname(file)], 'cache-control': 'no-store' });
  r.end(body);
}).listen(4173, '127.0.0.1');
