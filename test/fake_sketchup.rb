# A small stand-in for the SketchUp API: a model with real undo/redo, files, observers and timers.
# It follows the documented behaviour (events only on commit, undo history cut by new actions).
require 'fileutils'
require 'json'

Point = Struct.new(:x, :y, :z) do
  def to_a; [x, y, z]; end
end
class Bounds
  attr_reader :min, :max
  def initialize(points)
    return if points.empty?
    a = points.map(&:to_a).transpose
    @min = Point.new(*a.map(&:min)); @max = Point.new(*a.map(&:max))
  end
  def empty?; @min.nil?; end
end
module Geom
  class Transformation
    def initialize(m = nil); @m = m || [1.0,0,0,0, 0,1.0,0,0, 0,0,1.0,0, 0,0,0,1.0]; end
    def to_a; @m; end
    def self.move(x, y, z); new([1.0,0,0,0, 0,1.0,0,0, 0,0,1.0,0, x.to_f,y.to_f,z.to_f,1.0]); end
    def apply(p); Point.new(p.x + @m[12], p.y + @m[13], p.z + @m[14]); end
    def *(o); a = @m; b = o.to_a; self.class.move(a[12]+b[12], a[13]+b[13], a[14]+b[14]); end
  end
end

module Sketchup
  class ModelObserver; end
  class ToolsObserver; end
  class AppObserver; end

  class Entity
    attr_accessor :owner, :layer, :material, :hidden
    def hidden?; !!@hidden; end
    def valid?; !@dead; end
    def kill; @dead = true; end
  end
  class Edge < Entity
    attr_accessor :a, :b
    V = Struct.new(:position)
    def start; V.new(@a); end
    def length; Math.sqrt(@a.to_a.zip(@b.to_a).sum { |p, q| (p - q)**2 }); end
    def points; [@a, @b]; end
    def moved(t); @a = t.apply(@a); @b = t.apply(@b); self; end
  end
  class Face < Entity
    attr_accessor :pts, :back_material
    def area; 100.0; end
    def points; @pts; end
    def moved(t); @pts = @pts.map { |p| t.apply(p) }; self; end
  end
  class ComponentInstance < Entity
    attr_accessor :definition, :transformation, :locked
    def locked?; !!@locked; end
    def points; @definition.entities.points.map { |p| @transformation.apply(p) }; end
    def moved(t); @transformation = t * @transformation; self; end
    def explode
      list = @owner
      list.erase(self)
      copies = @definition.entities.to_a.map { |e| c = e.dup; c.moved(@transformation); c }
      copies.each { |c| list.push(c) }
    end
  end
  class Group < ComponentInstance; end

  class Entities
    include Enumerable
    def initialize(model); @list = []; @model = model; end
    def each(&b); @list.dup.each(&b); end
    def length; @list.length; end
    def grep(k); @list.select { |e| e.instance_of?(k) }; end
    def push(e); e.owner = self; e.layer ||= @model.layers.first; @list << e; e; end
    def erase(e); raise 'locked' if e.respond_to?(:locked?) && e.locked?; @list.delete(e); e.kill; end
    def clear!; @list.dup.each { |e| e.kill unless e.respond_to?(:locked?) && e.locked? }; @list.select!(&:valid?); true; end
    def points; @list.flat_map(&:points); end
    def line(a, b); e = Edge.new; e.a = Point.new(*a.map(&:to_f)); e.b = Point.new(*b.map(&:to_f)); push(e); end
    def face(x, s = 10); f = Face.new; f.pts = [[x,0,0],[x+s,0,0],[x+s,s,0],[x,s,0]].map { |p| Point.new(*p.map(&:to_f)) }; push(f)
      f.pts.each_with_index { |p, i| line(p.to_a, f.pts[(i + 1) % 4].to_a) }; f; end
    def add_instance(d, t, k = ComponentInstance); i = k.new; i.definition = d; i.transformation = t; push(i); end
  end

  class Definition
    attr_accessor :name, :entities
    def initialize(model, name); @model = model; @name = name; @entities = Entities.new(model); end
    def image?; false; end
    def valid?; !@dead; end
    def kill; @dead = true; end
    def bounds; Bounds.new(@entities.points); end
    def count_instances; @model.every_list.sum { |l| l.count { |e| e.respond_to?(:definition) && e.definition.equal?(self) } }; end
  end
  class Material
    Color = Struct.new(:r, :g, :b)
    attr_accessor :name, :color
    def initialize(n, c); @name = n; @color = Color.new(*c); end
    def alpha; 1.0; end
    def texture; nil; end
    def valid?; !@dead; end
    def kill; @dead = true; end
  end
  class Layer
    attr_accessor :name, :visible
    def initialize(n); @name = n; @visible = true; end
    def visible?; @visible; end
    def color; Material::Color.new(1, 2, 3); end
  end
  Page = Struct.new(:name)

  class List
    include Enumerable
    def initialize(model); @model = model; @list = []; end
    def each(&b); @list.dup.each(&b); end
    def length; @list.length; end
    def push(x); @list << x; x; end
    def [](n); @list.find { |x| x.name == n }; end
    def remove(x); @list.delete(x); x.kill; true; end
  end
  class DefinitionList < List
    def add(n); push(Definition.new(@model, n)); end
    def remove(d); @model.every_list.each { |l| l.each { |e| l.erase(e) if e.respond_to?(:definition) && e.definition.equal?(d) } }; super; end
    # Like SketchUp: brings nested components and used materials; a clash of names makes "Name#1".
    def load(path)
      raise IOError, 'missing' unless File.exist?(path)
      return nil if File.size(path) < 20
      src = Marshal.load(File.binread(path))
      root = Definition.new(@model, File.basename(path, '.skp'))
      seen = {}
      copy = lambda do |from, to|
        from.each do |e|
          c = e.dup
          c.material = material(e.material) if e.material
          c.back_material = material(e.back_material) if e.is_a?(Face) && e.back_material
          c.layer = @model.layers[e.layer.name] || @model.layers.push(Layer.new(e.layer.name))
          if e.respond_to?(:definition)
            c.definition = seen[e.definition.object_id] ||= begin
              d = Definition.new(@model, self[e.definition.name] ? "#{e.definition.name}#1" : e.definition.name)
              push(d); copy.call(e.definition.entities, d.entities); d
            end
          end
          to.push(c)
        end
      end
      copy.call(src[:entities], root.entities)
      # Files with moved axes load relative to those axes.
      off = src[:axes].to_a
      root.entities.each { |e| e.moved(Geom::Transformation.move(-off[12], -off[13], -off[14])) } if off[12..14].any? { |v| v != 0 }
      push(root)
    end
    def material(m); @model.materials.find { |x| x.name == m.name && x.color == m.color } || @model.materials.push(Material.new(@model.materials[m.name] ? "#{m.name}1" : m.name, m.color.to_a)); end
  end

  class Tools
    attr_reader :model
    attr_accessor :active_tool_name
    def initialize(m); @model = m; @active_tool_name = 'SelectionTool'; @obs = []; end
    def add_observer(o); @obs << o; end
    def remove_observer(o); @obs.delete(o); end
    def pick(n); @active_tool_name = n; @obs.each { |o| o.onActiveToolChanged(self, n, 1) }; end
  end
  class Camera
    attr_accessor :eye, :target, :up, :fov, :height
    def initialize(e = [1, 1, 1], t = [0, 0, 0], u = [0, 0, 1]); @eye, @target, @up = e, t, u; @p = true; @fov = 35.0; end
    def perspective?; @p; end
    def perspective=(v); @p = v; end
  end
  class View
    attr_accessor :camera
    def initialize; @camera = Camera.new; end
    def write_image(o); File.binwrite(o[:filename], 'jpg'); true; end
  end
  Axes = Struct.new(:transformation)

  class Model
    STATE = %i[@entities @definitions @materials @layers @pages @axes @active_path @rendering_options @shadow_info].freeze
    attr_accessor :path, :guid, :placed, :fail_save, :corrupt_load
    attr_reader(*STATE.map { |s| s.to_s.delete('@').to_sym })
    attr_reader :tools, :active_view, :undos
    def initialize
      @obs = []; @tools = Tools.new(self); @active_view = View.new; @guid = "new#{($guids = $guids.to_i + 1)}"; @path = ''
      @layers = List.new(self); @layers.push(Layer.new('Layer0'))
      @entities = Entities.new(self); @definitions = DefinitionList.new(self); @materials = List.new(self)
      @pages = List.new(self); @axes = Axes.new(Geom::Transformation.new); @rendering_options = { 'Edge' => 1 }; @shadow_info = {}
      @undos = []; @redos = []
    end
    def marshal_dump; nil; end
    def marshal_load(_); end
    def every_list; [@entities] + @definitions.map(&:entities); end
    def bounds; Bounds.new(@entities.points); end
    def axes=(t); @axes = Axes.new(t); end
    # Graph copy that keeps this model and its live objects separate.
    def freeze_state; Marshal.dump(STATE.map { |s| instance_variable_get(s) }); end
    def thaw(data)
      vals = Marshal.load(data)
      STATE.zip(vals) { |s, v| instance_variable_set(s, v) }
      ObjectWalk.adopt(vals, self)
    end
    def start_operation(_n, _ui = false, _nt = false, transparent = false); commit_operation if @op; @op = freeze_state; @transparent = transparent; true; end
    def commit_operation
      before, @op = @op, nil
      return fire(:onTransactionEmpty) if before == freeze_state
      @undos << before unless @transparent
      @redos.clear
      fire(:onTransactionCommit)
      true
    end
    def abort_operation; thaw(@op); @op = nil; fire(:onTransactionAbort); end
    def op(name = 'x', transparent = false); start_operation(name, true, false, transparent); yield self; commit_operation; end
    def undo; return if @undos.empty?; @redos << freeze_state; thaw(@undos.pop); fire(:onTransactionUndo); end
    def redo_; return if @redos.empty?; @undos << freeze_state; thaw(@redos.pop); fire(:onTransactionRedo); end
    def fire(e); @obs.dup.each { |o| o.send(e, self) if o.respond_to?(e) }; true; end
    def add_observer(o); @obs << o; end
    def remove_observer(o); @obs.delete(o); end
    def save_copy(path)
      return false if @fail_save
      File.binwrite(path, Marshal.dump({ entities: @entities, axes: @axes.transformation }))
      fire(:onPostSaveModel)
      true
    end
    def save(path); @path = path; @guid = "g#{rand(1 << 40)}"; File.binwrite(path, 'model'); fire(:onPostSaveModel); end
    def open_path(ids); op { @active_path = ids }; fire(:onActivePathChanged); end
    def close_active; op { @active_path = nil }; fire(:onActivePathChanged); end
    def place_component(d); @placed = d; end
  end
  module ObjectWalk
    def self.adopt(x, model, seen = {}.compare_by_identity)
      return if seen[x] || x.is_a?(Model)
      seen[x] = true
      case x
      when Array then x.each { |y| adopt(y, model, seen) }
      when Struct then x.to_a.each { |y| adopt(y, model, seen) }
      when Entity, Entities, Definition, List
        x.instance_variable_set(:@model, model) if x.instance_variable_defined?(:@model)
        x.instance_variables.each { |v| adopt(x.instance_variable_get(v), model, seen) unless v == :@model }
      end
    end
  end

  class << self
    attr_accessor :active_model, :status_text
    attr_reader :prefs
    def version; '26.0.0'; end
    def platform; :platform_win; end
    def get_locale; 'en-US'; end
    def add_observer(o); (@obs ||= []) << o; end
    def observers; @obs; end
    def undo; active_model.undo; end
    def redo; active_model.redo_; end
    def read_default(_s, k, d = nil); (@prefs ||= {}).fetch(k, d); end
    def write_default(_s, k, v); (@prefs ||= {})[k] = v; true; end
    def register_extension(ext, _load); (@extensions ||= []) << ext; true; end
    def extensions; @extensions; end
  end
end

class SketchupExtension
  attr_accessor :name, :version, :creator, :copyright, :description
  def initialize(name, _p); @name = name; end
end

module UI
  @timers = []
  class << self
    attr_reader :menus
    def start_timer(sec, _repeat = false, &b); @timers << [sec, @timers.length, b]; end
    # Runs everything that is due, including timers started by timers.
    def tick; n = 0; until @timers.empty?; raise 'timer loop' if (n += 1) > 500; t = @timers.min_by { |s, i, _| [s, i] }; @timers.delete(t); t[2].call; end; end
    def menu(_); Menu.new; end
    def messagebox(t); raise t; end
    def savepanel(*); @save_to; end
    attr_writer :save_to
    def openURL(u); @opened = u; end
    attr_reader :opened
  end
  class Menu; def add_submenu(_); Menu.new; end; def add_item(_); end; def add_separator; end; end
  class Command
    attr_accessor :small_icon, :large_icon, :tooltip, :status_bar_text
    def initialize(_t, &b); @b = b; end
    def set_validation_proc(&_b); end
  end
  class Toolbar; def initialize(_); end; def add_item(_); end; def restore; end; end
  class HtmlDialog
    STYLE_DIALOG = 0
    class << self; attr_accessor :last; end
    attr_reader :sent
    def initialize(**); @sent = []; self.class.last = self; end
    def set_file(f); raise f unless File.exist?(f); end
    def add_action_callback(_n, &b); @cb = b; end
    def set_on_closed; end
    def show; @on = true; end
    def visible?; @on; end
    def bring_to_front; end
    def close; @on = false; end
    def execute_script(s); @sent << JSON.parse(s[/\ABL\.receive\((.*)\)\z/m, 1]); end
    def call(action, data = {}); @cb.call(nil, action, JSON.generate(data)); UI.tick; end
  end
end
MF_CHECKED = 1
MF_UNCHECKED = 0
def file_loaded?(f); ($loaded ||= {})[f]; end
def file_loaded(f); ($loaded ||= {})[f] = true; end
