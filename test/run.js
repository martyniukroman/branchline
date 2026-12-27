// Runs the Ruby tests with a Ruby compiled to WebAssembly:  node test/run.js <folder holding node_modules/@ruby>
const fs = require('fs'), path = require('path'), os = require('os');
const { WASI } = require('wasi');
const base = path.join(path.resolve(process.argv[2]), 'node_modules/@ruby');
const { RubyVM } = require(path.join(base, 'wasm-wasi/dist/cjs/index.js'));
(async () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'branchline-test-'));
  const wasi = new WASI({ version: 'preview1', args: ['ruby'], env: { LOCALAPPDATA: '/work', HOME: '/work', TMPDIR: '/work' }, preopens: { '/app': path.resolve(__dirname, '..'), '/work': work }, returnOnExit: true });
  const module = await WebAssembly.compile(fs.readFileSync(path.join(base, '3.2-wasm-wasi/dist/ruby+stdlib.wasm')));
  // This Ruby build can't list folders; Node does it for the tests.
  const real = (p) => path.join(work, p.replace(/^\/work\/?/, ''));
  globalThis.fsList = (p) => fs.readdirSync(real(p)).join('\n');
  globalThis.fsTree = (p) => fs.readdirSync(real(p), { recursive: true }).map((f) => f.replace(/\\/g, '/')).join('\n');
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
    require '/app/test/${process.argv[3] || 'engine_test.rb'}'; $stdout.flush`); if (vm.eval('$failed.to_i').toString() !== '0') process.exitCode = 1; }
  catch (e) { console.error(String(e.message || e).slice(0, 3000)); process.exitCode = 1; }
  finally { fs.rmSync(work, { recursive: true, force: true }); }
})();
