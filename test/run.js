// Runs the Ruby tests with a Ruby compiled to WebAssembly:  node test/run.js <folder holding node_modules/@ruby>
// The tests are split over a few processes, each with a temporary folder of its own.
const fs = require('fs'), path = require('path'), os = require('os');
const { WASI } = require('wasi');
const base = path.join(path.resolve(process.argv[2]), 'node_modules/@ruby');
const { RubyVM } = require(path.join(base, 'wasm-wasi/dist/cjs/index.js'));
const PARTS = 4, part = process.env.BRANCHLINE_PART;
if (part === undefined) {
  const { spawn } = require("child_process");
  let left = PARTS, failed = false, ran = 0;
  for (let i = 0; i < PARTS; i++) {
    let out = "";
    const child = spawn(process.execPath, process.argv.slice(1), { env: { ...process.env, BRANCHLINE_PART: String(i) } });
    child.stdout.on("data", (d) => { out += d; });
    child.stderr.on("data", (d) => { out += d; });
    child.on("close", (code) => {
      const tests = (out.match(/^(ok|FAIL) /gm) || []).length;
      ran += tests;
      if (code !== 0 || !tests || !out.includes("PART DONE")) failed = true;
      process.stdout.write(out.replace(/^PART DONE\n/m, ""));
      if (--left) return;
      console.log(failed ? "FAILED" : `ALL PASSED (${ran} tests)`);
      process.exitCode = failed ? 1 : 0;
    });
  }
} else (async () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'branchline-test-'));
  const wasi = new WASI({ version: 'preview1', args: ['ruby'], env: { LOCALAPPDATA: '/work', HOME: '/work', TMPDIR: '/work' }, preopens: { '/app': path.resolve(__dirname, '..'), '/work': work }, returnOnExit: true });
  const module = await WebAssembly.compile(fs.readFileSync(path.join(base, '3.2-wasm-wasi/dist/ruby+stdlib.wasm')));
  // This Ruby build can't list folders; Node does it for the tests.
  const real = (p) => path.join(work, p.replace(/^\/work\/?/, ''));
  globalThis.fsList = (p) => fs.readdirSync(real(p)).join('\n');
  globalThis.fsTree = (p) => fs.readdirSync(real(p), { recursive: true }).map((f) => f.replace(/\\/g, '/')).join('\n');
  globalThis.fsCopy = (a, b) => fs.cpSync(real(a), real(b), { recursive: true });
  globalThis.fsRemove = (p) => fs.rmSync(real(p), { recursive: true, force: true });
  const { vm } = await RubyVM.instantiateModule({ module, wasip1: wasi });
  try { vm.eval(`module Kernel
      alias_method :plain_require, :require
      # This Ruby can read mounted files but not load them, so plugin files are evaluated by hand.
      def require(name)
        path = name.start_with?('/app') ? name.sub(/(\\.rb)?\\z/, '.rb') : nil
        return true if %w[sketchup.rb extensions.rb].include?(name) # provided by SketchUp itself
        return plain_require(name) unless path
        return false if ($by_hand ||= {})[path]
        $by_hand[path] = true
        eval(File.read(path, encoding: 'UTF-8'), TOPLEVEL_BINDING, path)
        true
      end
    end
    PARTS = ${PARTS}; PART = ${Number(part)}
    require '/app/test/${process.argv[3] || 'engine_test.rb'}'; $stdout.flush`); if (vm.eval('$failed.to_i').toString() !== '0') process.exitCode = 1; }
  catch (e) { console.error(String(e.message || e).slice(0, 3000)); process.exitCode = 1; }
  finally { fs.rmSync(work, { recursive: true, force: true }); }
})();
