require 'zlib'

module Branchline
  # Measures a model, compares two measurements, and turns the difference into a readable action
  # name. SketchUp does not tell extensions what an action was called, so the name comes from the
  # active tool plus what actually changed.
  module Summary
    COUNTS = %w[edges faces groups components other].freeze
    SINGULAR = { 'edges' => 'edge', 'faces' => 'face', 'groups' => 'group', 'components' => 'component',
                 'other' => 'other object', 'scenes' => 'scene', 'tags' => 'tag', 'materials' => 'material' }.freeze
    TOOLS = {
      'SketchTool' => 'Line', 'LineTool' => 'Line', 'FreehandTool' => 'Freehand', 'RectangleTool' => 'Rectangle',
      'Rectangle3PointTool' => 'Rotated rectangle', 'CircleTool' => 'Circle', 'PolyTool' => 'Polygon',
      'PolygonTool' => 'Polygon', 'ArcTool' => 'Arc', 'Arc3PointTool' => 'Arc', 'ArcPieTool' => 'Pie',
      'Arc3PointPieTool' => 'Pie', 'PushPullTool' => 'Push/Pull', 'MoveTool' => 'Move', 'RotateTool' => 'Rotate',
      'ScaleTool' => 'Scale', 'ExtrudeTool' => 'Follow Me', 'FollowMeTool' => 'Follow Me', 'OffsetTool' => 'Offset',
      'EraseTool' => 'Erase', 'PaintTool' => 'Paint', 'MeasureTool' => 'Tape measure', 'ProtractorTool' => 'Protractor',
      'TextTool' => 'Text', 'DimensionTool' => 'Dimension', 'SectionPlaneTool' => 'Section plane',
      'ComponentTool' => 'Place component', 'ComponentCSTool' => 'Axes', 'AxisTool' => 'Axes'
    }.freeze
    # Names SketchUp shortens on some Mac versions.
    MAC_NAMES = { 'eTool' => 'ScaleTool', 'ool' => 'MoveTool', 'onentCSTool' => 'ComponentCSTool',
                  'PullTool' => 'PushPullTool' }.freeze
    PASSIVE = /\A(Selection|Lasso|Camera|Orbit|Pan|Dolly|Zoom|Walk|LookAround|PositionCamera|Eyedropper|Ruby)Tool\z|\ACamera|\A\z/.freeze

    module_function

    # 'deep' reads every edge and face. Above the limit only totals and bounds are read, which stays
    # fast on heavy models but cannot see changes that keep every count the same.
    def scan(model, limit)
      root = model.entities
      lists = [root]
      model.definitions.each { |d| lists << d.entities if !d.image? && d.count_instances > 0 }
      total = lists.sum(&:length)
      s = { 'deep' => total <= limit, 'total' => total, 'defs' => lists.length - 1 }
      s['root'] = tally(root)
      s['box'] = box(model.bounds)
      s['deep'] ? deep(lists, s) : (s['c'] = s['root'])
      s['materials'] = model.materials.length
      s['tags'] = model.layers.length
      s['scenes'] = model.pages.count
      s['mat_sig'] = sig(model.materials.map { |m| [m.name, m.color.to_a, m.alpha, m.texture && m.texture.filename] })
      s['tag_sig'] = sig(model.layers.map { |l| [l.name, l.visible?, l.color.to_a] })
      s['scene_sig'] = sig(model.pages.map(&:name))
      s['style_sig'] = sig([options(model.rendering_options), options(model.shadow_info)])
      s
    end

    def tally(entities)
      e = entities.grep(Sketchup::Edge).length
      f = entities.grep(Sketchup::Face).length
      g = entities.grep(Sketchup::Group).length
      c = entities.grep(Sketchup::ComponentInstance).length
      { 'edges' => e, 'faces' => f, 'groups' => g, 'components' => c, 'other' => entities.length - e - f - g - c }
    end

    def deep(lists, s)
      counts = Hash.new(0)
      length = area = place = 0.0
      paint = Hash.new(0)
      hidden = 0
      layers = Hash.new(0)
      lists.each do |ents|
        tally(ents).each { |k, v| counts[k] += v }
        ents.each do |e|
          hidden += 1 if e.hidden?
          layers[e.layer.name] += 1
          case e
          when Sketchup::Edge
            length += e.length
            p = e.start.position
            place += p.x + p.y * 2 + p.z * 3
          when Sketchup::Face
            area += e.area
            [e.material, e.back_material].compact.each { |m| paint[m.name] += 1 }
          when Sketchup::Group, Sketchup::ComponentInstance
            e.transformation.to_a.each_with_index { |v, i| place += v * (i + 1) }
            paint[e.material.name] += 1 if e.material
          end
        end
      end
      s['c'] = COUNTS.map { |k| [k, counts[k]] }.to_h
      s['length'] = length.to_f
      s['area'] = area.to_f
      s['place'] = place.to_f
      s['hidden'] = hidden
      s['paint'] = paint.sort_by { |k, v| [-v, k] }.first(40).to_h
      s['on_tags'] = sig(layers.sort)
    end

    def box(bounds)
      return if bounds.nil? || bounds.empty?
      [bounds.min, bounds.max].flat_map { |p| p.to_a.map(&:to_f) }
    end

    def options(opts)
      opts.keys.sort.reject { |k| k =~ /time/i && k !~ /ShadowTime\z/ }.map { |k| [k, opts[k].to_s] }
    end

    def sig(value)
      Zlib.crc32(value.inspect)
    end

    def near?(a, b)
      return a == b if a.nil? || b.nil?
      return a.length == b.length && a.zip(b).all? { |x, y| near?(x, y) } if a.is_a?(Array)
      (a - b).abs <= 1e-3 + 1e-8 * [a.abs, b.abs].max
    end

    # Is this the same model state? nil means the two were measured differently and can't be compared.
    def same?(a, b)
      return if a.nil? || b.nil?
      return false unless %w[root defs total materials tags scenes mat_sig tag_sig scene_sig].all? { |k| a[k] == b[k] } && near?(a['box'], b['box'])
      return if a['deep'] != b['deep']
      return true unless a['deep']
      %w[c paint hidden on_tags].all? { |k| a[k] == b[k] } && %w[length area place].all? { |k| near?(a[k], b[k]) }
    end

    # What must match after a restore: top-level contents and overall size.
    def restored?(wanted, got)
      wanted['root'] == got['root'] && near?(wanted['box'], got['box'])
    end

    def nothing?(s)
      s['root'].values.all?(&:zero?)
    end

    def diff(a, b)
      return {} unless a
      d = {}
      src = a['deep'] && b['deep'] ? 'c' : 'root'
      COUNTS.each { |k| add(d, k, (b[src][k] || 0) - (a[src][k] || 0)) }
      %w[scenes tags materials].each { |k| add(d, k, b[k] - a[k]) }
      d['box'] = true unless near?(a['box'], b['box'])
      if src == 'c'
        d['moved'] = true unless near?(a['place'], b['place']) && near?(a['length'], b['length'])
        add(d, 'hidden', b['hidden'] - a['hidden'])
        painted = (a['paint'].keys | b['paint'].keys).map { |k| [k, (b['paint'][k] || 0) - (a['paint'][k] || 0)] }
        painted = painted.reject { |_, v| v.zero? }
        d['paint'] = painted.max_by { |_, v| v } unless painted.empty?
        d['retagged'] = true if a['on_tags'] != b['on_tags'] && a['c'] == b['c']
      elsif a['total'] != b['total']
        d['inside'] = b['total'] - a['total']
      end
      d['tags_edited'] = true if a['tag_sig'] != b['tag_sig'] && !d['tags']
      d['scenes_edited'] = true if a['scene_sig'] != b['scene_sig'] && !d['scenes']
      d['materials_edited'] = true if a['mat_sig'] != b['mat_sig'] && !d['materials']
      d['style'] = true if a['style_sig'] != b['style_sig']
      d
    end

    def add(d, key, value)
      d[key] = value unless value.zero?
    end

    # Returns [label, kind]; kind picks the icon in the panel.
    def describe(tool, d)
      tool = MAC_NAMES.fetch(tool.to_s, tool.to_s)
      shape = COUNTS.map { |k| d[k] || 0 }
      changed_shape = shape.any? { |v| v != 0 } || d['inside'] || d['moved'] || d['box']
      made = %w[groups components].find { |k| (d[k] || 0) > 0 }
      lost = %w[groups components].find { |k| (d[k] || 0) < 0 }
      removed = shape.any?(&:negative?) && shape.none?(&:positive?)

      return ['Erase', 'erase'] if removed && tool == 'EraseTool'
      return ['Delete', 'erase'] if removed && tool !~ /PushPull|Move|Scale|Offset|Extrude|Follow/
      unless changed_shape
        return [d['scenes'] > 0 ? 'Add scene' : 'Delete scene', 'scene'] if d['scenes']
        return ['Edit scenes', 'scene'] if d['scenes_edited']
        if d['paint']
          name, n = d['paint']
          return [n > 0 ? "Paint #{name.sub(/\A\[(.*)\]\z/, '\1')}" : 'Remove material', 'paint']
        end
        return [d['tags'] > 0 ? 'Add tag' : 'Delete tag', 'tag'] if d['tags']
        return ['Change tag', 'tag'] if d['retagged']
        return ['Edit tags', 'tag'] if d['tags_edited']
        return [d['materials'] > 0 ? 'Add material' : 'Delete material', 'paint'] if d['materials']
        return ['Edit material', 'paint'] if d['materials_edited']
        return [d['hidden'] > 0 ? 'Hide' : 'Unhide', 'hide'] if d['hidden']
        return ['Change style', 'style'] if d['style']
      end
      return [TOOLS[tool], kind_of(tool)] if TOOLS.key?(tool)
      return ['Explode', 'group'] if lost && !made && shape.any?(&:positive?)
      if made
        return ["Make #{SINGULAR[made]}", 'group'] if (d['edges'] || 0) <= 0
        return ["Add #{SINGULAR[made]}", 'group']
      end
      return ['Add geometry', 'draw'] if shape.any?(&:positive?)
      return ['Transform', 'move'] if d['moved'] || d['box']
      return [tool.sub(/Tool\z/, '').gsub(/([a-z])([A-Z])/, '\1 \2'), 'other'] unless tool =~ PASSIVE
      ['Model change', 'other']
    end

    def kind_of(tool)
      case tool
      when /PushPull|Extrude|FollowMe|Offset/ then 'extrude'
      when /Move|Rotate|Scale/ then 'move'
      when /Erase/ then 'erase'
      when /Paint/ then 'paint'
      when /Measure|Protractor|Text|Dimension|Section|CS|Axis/ then 'note'
      when /Component/ then 'group'
      else 'draw'
      end
    end
  end
end
