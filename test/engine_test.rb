require '/app/test/fake_sketchup'
$failed = 0
require 'js'
require 'fileutils'
class Dir
  class << self
    alias plain_glob glob
    def children(p); JS.global.fsList(p).to_s.split("\n"); end
    def glob(pattern, *rest, base: nil, **more)
      dir = base || pattern.to_s.sub('/**/*', '')
      return plain_glob(pattern, *rest, base: base, **more) unless dir.start_with?('/work/Branchline')
      JS.global.fsTree(dir).to_s.split("\n").map { |f| base ? f : "#{dir}/#{f}" }
    end
  end
end
module FileUtils
  def self.rm_rf(p, **); JS.global.fsRemove(p); end
end
# This Ruby build has no file locks; keep them per "SketchUp window" instead.
$locks = {}
class File
  def flock(_mode); return false if $locks[path] && !$locks[path].closed?; $locks[path] = self; 0; end
end
Sketchup.active_model = Sketchup::Model.new
require '/app/src/branchline'
require '/app/src/branchline/main'
B = Branchline
UI.tick
$noise = []
module Branchline
  def self.log(p, w = nil); $noise << "#{w} #{p.is_a?(Exception) ? "#{p.message} #{p.backtrace.first(3)}" : p}"; nil; end
end

def test(name)
  $noise.clear
  yield
  puts "ok    #{name}"
rescue Exception => e
  $failed += 1
  puts "FAIL  #{name}\n      #{e.class}: #{e.message}\n      #{e.backtrace.grep(/app/).first(6).join("\n      ")}\n      #{$noise.first(3).join("\n      ")}"
end
def eq(want, got, what = ''); raise "#{what} expected #{want.inspect}, got #{got.inspect}" unless want == got; end
def yes(v, what = 'condition'); raise "not true: #{what}" unless v; end
def model; Sketchup.active_model; end
def s; B.app.session; end
def head; s.store.head_node; end
def label; head['label']; end
def act(name = 'x', tool = nil); model.tools.pick(tool) if tool; model.op(name) { yield model }; UI.tick; head; end
def undo; model.undo; UI.tick; end
def redo_; model.redo_; UI.tick; end
def draw(x); act('draw', 'RectangleTool') { |m| m.entities.face(x) }; end
def go(id, b = nil); r = s.restore(id, b); UI.tick; r; end
def fresh(path = nil, settings = {})
  B::Settings.reset
  B::Settings.update(settings)
  m = Sketchup::Model.new
  m.path = path if path
  yield m if block_given?
  Sketchup.active_model = m
  B.app.attach_soon(m)
  UI.tick
  m
end
# What the user can see in the model, independent of the plugin's own measuring.
def picture(ents = model.entities)
  ents.map do |e|
    [e.class.name, e.layer.name, e.material && [e.material.name, e.material.color.to_a], e.hidden?,
     e.respond_to?(:definition) ? [e.definition.name, e.transformation.to_a, e.locked?, picture(e.definition.entities)] : e.points.map { |p| p.to_a.map { |v| v.round(3) } }]
  end.sort_by(&:inspect)
end

test('a new model starts with a snapshotted first step') do
  fresh
  eq 1, s.store.nodes.length
  eq 'New model', label
  yes File.exist?(s.store.snapshot_path(head)), 'snapshot'
  yes head['thumb']
end

test('every toolbar icon exists') do
  %w[panel back ahead star record].each { |n| %w[svg png].each { |x| yes File.exist?("/app/src/branchline/icons/#{n}.#{x}"), n } }
end

test('actions get readable names') do
  fresh
  draw(0); eq 'Rectangle', label; eq({ 'edges' => 4, 'faces' => 1, 'box' => true, 'moved' => true }, head['d'])
  act('p', 'PushPullTool') { |m| m.entities.line([0, 0, 0], [0, 0, 5]) }; eq 'Push/Pull', label
  act('m', 'PaintTool') { |m| m.entities.grep(Sketchup::Face).first.material = m.materials.push(Sketchup::Material.new('[Brick]', [9, 0, 0])) }; eq 'Paint Brick', label
  act('d', 'SelectionTool') { |m| m.entities.erase(m.entities.grep(Sketchup::Edge).last) }; eq 'Delete', label
  act('e', 'EraseTool') { |m| m.entities.erase(m.entities.grep(Sketchup::Edge).last) }; eq 'Erase', label
  act('g', 'SelectionTool') { |m| d = m.definitions.add('G'); m.entities.to_a.each { |e| d.entities.push(e.dup) }; m.entities.clear!; m.entities.add_instance(d, Geom::Transformation.new, Sketchup::Group) }
  eq 'Make group', label
  act('h') { |m| m.entities.first.hidden = true }; eq 'Hide', label
  act('s') { |m| m.pages.push(Sketchup::Page.new('One')) }; eq 'Add scene', label
  act('t') { |m| m.layers.push(Sketchup::Layer.new('Walls')) }; eq 'Add tag', label
  act('t') { |m| m.entities.first.layer = m.layers['Walls'] }; eq 'Change tag', label
  model.open_path([1]); UI.tick; eq 'Open group', label; eq s.store.node(head['parent'])['snap'], head['snap']
  model.close_active; UI.tick; eq 'Close group', label
  model.tools.pick('SketchTool'); model.op { |m| m.entities.line([1, 1, 1], [2, 2, 2]) }; model.tools.pick('SelectionTool'); UI.tick
  eq 'Line', label, 'tool left right after the action'
end

test('undo moves back, a new action then branches, and the old branch can be restored') do
  fresh
  a = draw(0)['id']; b = draw(20)['id']; c = draw(40)['id']
  old = picture
  undo; eq b, head['id']; undo; eq a, head['id']
  redo_; eq b, head['id']; undo
  eq 1, s.store.branches.length
  d = draw(100)
  eq a, d['parent']; eq 2, s.store.branches.length; eq 'Branch 1', s.store.branches[d['branch']]['name']
  new = picture
  r = go(c); yes r[:ok], r[:message]
  eq old, picture; eq c, head['id']; eq 'Main', s.store.branches[s.store.head['branch']]['name']
  undo; eq d['id'], head['id']; eq new, picture
  redo_; eq c, head['id']; eq old, picture
  e = draw(60); eq c, e['parent']; eq d['branch'] == e['branch'], false; eq 2, s.store.branches.length
  eq({ 'edges' => 4, 'faces' => 1, 'box' => true, 'moved' => true }, e['d'], 'change after a restore')
end

test('recent steps are reached with SketchUp undo, not a snapshot') do
  fresh
  a = draw(0)['id']; draw(20); draw(40)
  n = model.undos.length
  yes go(a)[:ok]; eq n - 2, model.undos.length; eq a, head['id']
  yes go(4)[:ok]; eq n, model.undos.length
  B::Settings.update('prefer_undo' => false)
  yes go(a)[:ok]; eq n + 1, model.undos.length
end

test('components, materials, tags and locks survive a restore without duplicates') do
  fresh
  act do |m|
    red = m.materials.push(Sketchup::Material.new('Red', [255, 0, 0]))
    leg = m.definitions.add('Leg'); leg.entities.line([0, 0, 0], [0, 0, 9]); leg.entities.first.material = red
    chair = m.definitions.add('Chair'); 4.times { |i| chair.entities.add_instance(leg, Geom::Transformation.move(i, 0, 0)) }
    m.entities.add_instance(chair, Geom::Transformation.move(50, 0, 0)).locked = true
    m.entities.first.layer = m.layers.push(Sketchup::Layer.new('Furniture'))
    m.definitions.add('Spare').entities.line([0, 0, 0], [1, 0, 0])
    m.materials.push(Sketchup::Material.new('Palette', [1, 2, 3]))
  end
  want = picture; id = head['id']
  act { |m| m.definitions['Leg'].entities.line([0, 0, 0], [5, 0, 0]); m.materials['Red'].color = Sketchup::Material::Color.new(0, 0, 9) }
  undo; draw(200)
  other = s.store.nodes.values.find { |n| n['parent'] == id && n['id'] != head['id'] }['id']
  yes go(other)[:ok], 'other'
  eq %w[Chair Leg Spare], model.definitions.map(&:name).sort
  eq [0, 0, 9], model.materials['Red'].color.to_a
  B::Settings.update('prefer_undo' => false)
  yes go(id)[:ok]; eq want, picture
  eq %w[Palette Red], model.materials.map(&:name).sort
end

test('a model with moved axes comes back in place') do
  fresh
  act { |m| m.axes = Geom::Transformation.move(7, 8, 9); m.entities.face(30) }
  want = picture; id = head['id']
  undo; draw(1)
  yes go(id)[:ok], 'restore'; eq want, picture
end

test('a damaged snapshot leaves the model untouched') do
  fresh
  draw(0); bad = draw(20)['id']; undo; keep = draw(90)['id']
  before = picture; undos = model.undos.length
  File.binwrite(s.store.snapshot_path(s.store.node(bad)), File.binread(s.store.snapshot_path(s.store.node(1))))
  r = go(bad); eq false, r[:ok]; yes r[:message] =~ /left as it was/, r[:message]
  eq before, picture; eq keep, head['id']; eq undos, model.undos.length
  File.delete(s.store.snapshot_path(s.store.node(bad)))
  eq false, go(bad)[:ok]; eq before, picture
  draw(95); eq keep, head['parent']
end

test('an empty step restores to an empty model') do
  fresh
  draw(0); undo; draw(5); B::Settings.update('prefer_undo' => false)
  yes go(1)[:ok]; eq [], picture
end

test('several operations at once: halfway undo is noticed and kept') do
  fresh
  a = draw(0)['id']
  3.times { |i| model.op { |m| m.entities.face(100 + i * 20) } }; UI.tick
  b = head['id']; eq a, head['parent']; full = picture
  undo; yes s.drifted, 'drifted'; eq b, head['id']; half = picture
  r = go(b); yes r[:ok], r[:message]; eq full, picture; eq false, s.drifted
  kept = s.store.nodes.values.find { |n| n['label'] == 'Partly undone' }
  yes go(kept['id'])[:ok]; eq half, picture
  fresh; a = draw(0)['id']; 3.times { |i| model.op { |m| m.entities.face(100 + i * 20) } }; UI.tick
  3.times { undo }; eq a, head['id']; eq false, s.drifted
  3.times { redo_ }; eq false, s.drifted; eq a + 1, head['id']
end

test('transparent operations merged by SketchUp do not confuse undo') do
  fresh
  a = draw(0)['id']; model.op { |m| m.entities.face(50) }; model.op('t', true) { |m| m.entities.first.hidden = true }; UI.tick
  b = head['id']; eq a, s.store.node(b)['parent']; c = draw(80)['id']
  undo; eq b, head['id']; undo; eq a, head['id']; eq false, s.drifted; redo_; redo_; eq c, head['id']
end

test('history is found again when the file is reopened') do
  fresh; draw(0); draw(20); model.save('/work/house.skp'); UI.tick
  saved = head['id']; id = s.id; kept = Marshal.dump(picture); ents = model.freeze_state; lost = draw(40)['id']; want = picture
  fresh('/work/house.skp') { |m| m.thaw(ents) }
  eq id, s.id; eq saved, head['id']; eq 4, s.store.nodes.length
  yes go(lost)[:ok]; eq want, picture, 'work closed without saving'
  fresh('/work/house.skp') { |m| m.thaw(ents); m.entities.face(500) }
  eq 'Edited outside this history', label; eq saved, head['parent']
end

test('a moved file keeps its history') do
  fresh; draw(0); model.save('/work/old name.skp'); UI.tick; id = s.id; g = model.guid; ents = model.freeze_state
  File.rename('/work/old name.skp', '/work/new name.skp')
  fresh('/work/new name.skp') { |m| m.thaw(ents); m.guid = g }
  eq id, s.id
end

test('save as gives the copy its own history') do
  fresh; draw(0); model.save('/work/a.skp'); UI.tick; first = s.id; ents = model.freeze_state
  model.save('/work/b.skp'); UI.tick; yes first != s.id, 'forked'; n = s.store.nodes.length
  draw(50); yes File.exist?(s.store.snapshot_path(s.store.node(1)))
  fresh('/work/a.skp') { |m| m.thaw(ents) }; eq first, s.id; eq n, s.store.nodes.length
end

test('a history open in another window is copied, not shared') do
  fresh; draw(0); model.save('/work/two.skp'); UI.tick; id = s.id; ents = model.freeze_state
  B.app.detach(model); other = File.open("#{B.app.library.dir(id)}/lock", 'a'); other.flock(6)
  fresh('/work/two.skp') { |m| m.thaw(ents) }; yes s.id != id; eq 2, s.store.nodes.length; other.close
end

test('pausing, deleting later steps and spaced snapshots follow the settings') do
  fresh; draw(0); B.app.toggle_recording; model.op { |m| m.entities.face(9) }; UI.tick; eq 2, s.store.nodes.length
  B.app.toggle_recording; UI.tick; eq 'Changes while paused', label
  fresh(nil, 'on_diverge' => 'discard'); a = draw(0)['id']; draw(20); draw(40); undo; undo; draw(60)
  eq 3, s.store.nodes.length; eq a, head['parent']; eq 1, s.store.branches.length
  fresh(nil, 'snapshot_every' => 3); 6.times { |i| draw(i * 20) }
  eq [1, 4, 7], s.store.nodes.values.select { |n| n['snap'] }.map { |n| n['id'] }
  yes go(3)[:ok]; draw(300); r = go(6); eq false, r[:ok]; yes r[:message] =~ /no snapshot/, r[:message]; yes go(7)[:ok]
  fresh(nil, 'record_context' => false); draw(0); model.open_path([1]); UI.tick; eq 2, s.store.nodes.length; undo; undo; eq 1, head['id']
end

test('limits free space but protect what matters') do
  fresh; 12.times { |i| draw(i * 20) }
  s.store.update_node(3, 'star' => true)
  s.store.prune(0, 3000)
  eq [3, 13], s.store.nodes.values.select { |n| n['snap'] }.map { |n| n['id'] }
  yes !File.exist?("#{s.store.dir}/snapshots/5.skp"); s.store.prune(1 << 40, 4)
  eq 3, s.store.nodes.keys.min, 'a starred step stops trimming'; eq nil, s.store.node(3)['parent']
end

test('branches can be renamed and deleted safely') do
  fresh; a = draw(0)['id']; b = draw(20)['id']; undo; c = draw(40)['id']; undo; go(b); d = nil
  st = s.store; x = st.branches.values.find { |q| q['name'] == 'Branch 1' }['id']; main = st.head['branch']
  yes st.delete_branch(main) =~ /Switch/; go(c)
  st.update_branch(x, 'name' => 'Main', 'color' => 'nope'); eq 'Main (2)', st.branches[x]['name']
  eq nil, st.delete_branch(main); eq false, st.nodes.key?(b); eq x, st.node(a)['branch']; eq x, st.node(1)['branch']
  r = B::Store.new(st.dir); eq st.nodes.keys.sort, r.nodes.keys.sort; eq st.head, r.head; eq st.branches.keys, r.branches.keys
end

test('a journal cut short by a crash still loads') do
  fresh; draw(0); draw(20); st = s.store
  File.open("#{st.dir}/journal.jsonl", 'a') { |f| f.write('{"n":{"id":9,"par') }
  eq 3, B::Store.new(st.dir).nodes.length
end

test('the panel handles every action') do
  fresh; draw(0); draw(20); B.app.panel.show; d = UI::HtmlDialog.last; d.call('ready')
  init = d.sent.find { |m| m['type'] == 'init' }; eq 3, init['nodes'].length; yes init['nodes'][0]['img'].start_with?('file:///work/'), init['nodes'][0]['img']
  d.sent.clear; draw(40); eq [4], d.sent.select { |m| m['type'] == 'patch' }.flat_map { |m| m['nodes'].map { |n| n['id'] } }.uniq
  UI.save_to = '/work/out'
  { 'restore' => { id: 2 }, 'step' => { by: 1 }, 'star' => { id: 2, on: true }, 'note' => { id: 2, text: "</script>\u2028hé" }, 'rename' => { id: 2, label: 'Base' },
    'branch_new' => { id: 2, name: 'Try' }, 'branch_edit' => { id: 2, name: 'Tried', color: 'teal' }, 'branch_switch' => { id: 1 }, 'branch_delete' => { id: 2 },
    'place' => { id: 2 }, 'export' => { id: 2 }, 'settings' => { theme: 'dark', max_mb: -5, nope: 1 }, 'settings_reset' => {}, 'record' => { on: true },
    'library' => {}, 'library_delete' => { id: '../x' }, 'library_export' => { id: s.id }, 'open_folder' => {} }.each do |a, x|
    d.sent.clear; d.call(a, x)
    bad = d.sent.select { |m| m['tone'] == 'error' && a != 'library_delete' }
    yes bad.empty?, "#{a}: #{bad} #{$noise.last}"
    eq 'idle', d.sent.last['type'], a
    eq 'Tried', s.store.branches[2]['name'] if a == 'branch_edit'
    eq 100, B::Settings['max_mb'] if a == 'settings'
  end
  eq 'Base', s.store.node(2)['label']; yes File.exist?('/work/out.skp'); yes model.placed; eq 1, s.store.branches.length
  eq 'Library not touched', File.directory?(s.store.dir) ? 'Library not touched' : ''; B.app.panel.close
end

test('Ukrainian and English: messages, step names, GitHub button') do
  fresh(nil, 'language' => 'uk'); draw(0)
  eq 'Rectangle', label, 'stored in English'; eq 'Прямокутник', B::I18n.step(head)
  eq 'Фарбування: Brick', B::I18n.step('label' => 'Paint Brick'); eq 'Move', B::I18n.step('label' => 'Move', 'named' => true)
  B.app.step(1); eq 'Це останній крок у цій гілці.', Sketchup.status_text
  eq 'Історія Branchline', B.command('Branchline History', 'panel', 'Show the visual history of this model') {}.tooltip
  B.app.panel.show; d = UI::HtmlDialog.last; d.call('ready'); init = d.sent.find { |m| m['type'] == 'init' }
  eq 'uk', init['language']; eq 'Налаштування', init['strings']['Settings']
  d.sent.clear; d.call('step', by: 1); eq 'Це останній крок у цій гілці.', d.sent.find { |m| m['type'] == 'toast' }['text']
  d.call('place', id: 2); eq 'Прямокутник (крок 2)', model.placed.name
  d.call('rename', id: 2, label: 'Line'); eq 'Line', B::I18n.step(s.store.node(2))
  File.binwrite(s.store.snapshot_path(s.store.node(1)), 'x' * 5); draw(9); B::Settings.update('prefer_undo' => false)
  File.binwrite(s.store.snapshot_path(s.store.node(2)), 'x' * 5); d.sent.clear; d.call('restore', id: 2)
  eq 'Не вдалося відновити: SketchUp не вдалося завантажити знімок. Модель залишилася без змін.', d.sent.find { |m| m['type'] == 'toast' }['text']
  d.sent.clear; d.call('settings', language: 'en'); m = d.sent.find { |x| x['type'] == 'settings' }; eq 'en', m['language']; eq({}, m['strings'])
  B.app.step(1); eq 'This is the latest step on this branch.', d.sent.empty? ? '' : Sketchup.status_text
  d.call('github'); eq 'https://github.com/martyniukroman', UI.opened; B.app.panel.close
  B::Settings.update('language' => 'auto'); eq 'en', B::I18n.language
end

test('settings survive a restart') do
  B::Settings.update('storage_dir' => "C:/a \"b\"/\\é"); B::Settings.instance_variable_set(:@all, nil); eq "C:/a \"b\"/\\é", B::Settings['storage_dir']
end

test('random use: the model always matches the step it says it is at') do
  8.times do |seed|
    rng = Random.new(seed)
    fresh(nil, 'prefer_undo' => seed.even?)
    seen = { head['id'] => picture }
    45.times do |i|
      case rng.rand(10)
      when 0..3 then draw(rng.rand(1000)); seen[head['id']] = picture
      when 4 then act('g') { |m| d = m.definitions.add("D#{i}"); d.entities.face(1); m.entities.add_instance(d, Geom::Transformation.move(i * 7, 1, 2)) }; seen[head['id']] = picture
      when 5, 6 then undo
      when 7 then redo_
      when 8 then id = seen.keys.sample(random: rng); r = go(id); yes r[:ok], "seed #{seed} step #{i}: #{r[:message]} #{$noise.last}"; eq id, head['id']
      when 9 then s.step(rng.rand(2) * 2 - 1); UI.tick
      end
      eq seen[head['id']], picture, "seed #{seed} step #{i} at #{head['id']}"
      eq false, s.drifted, "seed #{seed} step #{i} drift"
    end
    eq s.store.nodes.keys.sort, B::Store.new(s.store.dir).nodes.keys.sort
  end
end
puts $failed.zero? ? 'ALL PASSED' : "#{$failed} FAILED"
