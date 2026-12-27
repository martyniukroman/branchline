require 'fileutils'
require 'tmpdir'

module Branchline
  # Follows one open model: turns SketchUp's undo events into history steps, and moves the model
  # between steps.
  #
  # Rules this class lives by:
  # * Observer callbacks only queue events. SketchUp can crash if a model is touched inside them,
  #   so all work happens in a timer right afterwards.
  # * @stack mirrors SketchUp's undo stack as a list of step ids. Every undo or redo is checked
  #   against the real model, so the mirror corrects itself if the two ever drift.
  class Session
    STACK_LIMIT = 100

    attr_reader :model, :store, :id, :drifted

    def initialize(model, library, &on_change)
      @model = model
      @library = library
      @on_change = on_change
      @events = []
      @busy = 0
      @drifted = false
      @closed = false
      @earlier = {} # step id => how it measured before a snapshot restore replaced it
      @tool = model.tools.active_tool_name.to_s
      open_store
      settle_start
    end

    def close
      return if @closed
      @closed = true
      settle_home(true)
      write_info
      @store.compact unless @store.empty?
      @library.unlock(@id)
      @library.delete(@id) if untouched?
    end

    # --- called by observers ----------------------------------------------

    def notify(event)
      return if @closed || @busy > 0 || !Settings['recording']
      @events << event
      # The user may pick another tool before the timer runs, so note the one that did this.
      @acting_tool = @tool if event == :commit
      return if @timer
      @timer = true
      UI.start_timer(0, false) { @timer = false; guard('Could not record the last step: {reason}') { flush } }
    end

    def busy?
      @busy > 0
    end

    def tool_changed(name)
      @tool = name.to_s
    end

    def path_changed
      @path_event = true
    end

    def saved(path)
      return if @closed || @busy > 0
      flush
      return if @store.empty? || path.to_s.empty?
      if @path && !same_file?(@path, path) && @settled
        File.exist?(@path) ? fork_history(path) : @library.follow(@id, path)
        relocated
      end
      @path = path
      @guid = @model.guid
      @on_disk = @store.head['node']
      settle_home(true)
      @library.bind(@path, @guid, @id, @on_disk) if @settled
      write_info
    end

    # --- recording ---------------------------------------------------------

    def flush
      events, @events = @events, []
      return if events.empty? || @closed
      commits = 0
      from = @pos
      events.each do |e|
        case e
        when :commit then commits += 1
        when :undo then commits > 0 ? commits -= 1 : @pos -= 1
        when :redo then @pos += 1
        end
      end
      opened, @path_event = @path_event, false
      now = measure
      settle_navigation(from, now) if @pos != from
      record(now, opened) if commits > 0
      @current = now
      settle_home if commits > 0
      changed
    end

    def resume
      now = measure
      if Summary.same?(@store.head_node && @store.head_node['s'], now) == false
        add_step(now, 'Changes while paused', 'external')
      end
      restart_stack(@store.head['node'])
      @current = now
      @drifted = false
      changed
    end

    # --- moving between steps ----------------------------------------------

    # Returns { ok:, message: }.
    def restore(node_id, branch_id = nil)
      flush
      target = @store.node(node_id)
      return failure('That step no longer exists.') unless target
      if node_id == @store.head['node'] && !@drifted
        @store.move_head(node_id, branch_id)
        changed
        return success
      end
      keep_unrecorded
      note = scene_note(target)
      via = nil
      hold do
        via = :undo if Settings['prefer_undo'] && step_through_undo(target)
        via = :snapshot if via.nil? && target['snap'] && load_snapshot(target)
      end
      unless via
        settle_navigation(@pos, measure)
        changed
        return failure(@error || 'This step has no snapshot, and SketchUp can no longer undo to it.')
      end
      @drifted = false
      @store.move_head(node_id, branch_id)
      restore_camera(target) if Settings['restore_camera']
      changed
      success(via == :snapshot ? note : nil)
    ensure
      @error = nil
    end

    def step(direction)
      flush
      head = @store.head_node
      return failure('Nothing recorded yet.') unless head
      if direction < 0
        return failure('This is the first step.') unless head['parent']
        restore(head['parent'], @store.head['branch'])
      else
        path = @store.ancestors(@store.branches[@store.head['branch']]['tip'])
        at = path.index(head['id'])
        return failure('This is the latest step on this branch.') if at.nil? || at.zero?
        restore(path[at - 1], @store.head['branch'])
      end
    end

    def place(node_id)
      node = @store.node(node_id)
      path = @store.snapshot_path(node)
      return failure('This step has no snapshot to place.') unless path && File.exist?(path)
      return failure('This step is an empty model.') if Summary.nothing?(node['s'])
      with_copy(path) do |copy|
        definition = @model.definitions.load(copy)
        return failure('SketchUp could not load this snapshot.') unless definition
        definition.name = Branchline.t('{name} (step {id})', name: I18n.step(node), id: node_id)
        @model.place_component(definition)
      end
      success('Click in the model to place it.')
    end

    # Takes the snapshot and picture that are due for the current step.
    def capture(node_id, force = false)
      node = @store.node(node_id)
      return if @closed || node.nil? || node_id != @store.head['node'] || @drifted || !@events.empty?
      hold do
        take_thumbnail(node) if Settings['thumbnails'] && !node['thumb']
        due = @store.distance_to_snapshot(node_id)
        take_snapshot(node) if !node['snap'] && (force || due.nil? || due >= Settings['snapshot_every'])
      end
      @store.prune(Settings['max_mb'] * 1_048_576, Settings['max_nodes'])
      changed
    end

    def info
      { 'title' => title, 'path' => @path.to_s, 'steps' => @store.nodes.length, 'bytes' => @store.bytes,
        'drifted' => @drifted }
    end

    def reachable_by_undo
      @stack.compact.uniq
    end

    private

    # --- opening -----------------------------------------------------------

    def open_store
      @path = @model.path.to_s.empty? ? nil : @model.path
      @guid = @model.guid
      found, @saved_head = @library.find(@path, @guid)
      if found
        @id = @library.lock(found) ? found : @library.fork(found)
      else
        @id = @library.create
      end
      @settled = @library.placed?(@id)
      @store = Store.new(@library.dir(@id))
    end

    def settle_start
      now = measure
      if @store.empty?
        add_step(now, @path ? 'Opened model' : 'New model', 'start')
      else
        # Closing without saving leaves later steps in the history: start from the step on disk.
        saved = [@store.node(@saved_head), @store.head_node].compact
        match = saved.find { |n| Summary.same?(n['s'], now) } ||
                @store.nodes.values.reverse.find { |n| Summary.same?(n['s'], now) }
        base = match || saved.first
        @store.move_head(base['id'])
        add_step(now, 'Edited outside this history', 'external') unless match
      end
      restart_stack(@store.head['node'])
      @on_disk = @store.head['node']
      @current = now
      write_info
    end

    # A new history waits in the plugin's own folder and moves next to the model with the first
    # change. So models that are only looked at don't get a folder. When it can't be placed there,
    # it stays temporary; every save tries again.
    def settle_home(again = false)
      return if @settled || @path.nil? || untouched? || (@refused && !again)
      if @library.move_beside(@id, @path)
        @settled = true
        relocated
        @library.bind(@path, @guid, @id, @on_disk)
      else
        Branchline.toast(Branchline.t('Could not use the folder {folder} next to the model. This history is temporary and won’t be there when you open the model again.', folder: File.basename(@library.beside(@path))), 'error') unless @refused
        @refused = true
      end
    end

    def relocated
      @store.moved_to(@library.dir(@id))
      @on_change.call(self, true) if @on_change && !@closed
    end

    # Nothing was done in this model, so its history has nothing to offer.
    def untouched?
      node = @store.head_node
      !@settled && @store.nodes.length == 1 && node && !node['star'] && node['note'].to_s.empty?
    end

    # --- steps -------------------------------------------------------------

    def record(now, opened)
      head = @store.head_node
      delta = Summary.diff(@current, now)
      if delta.empty?
        if opened
          return push(head['id']) unless Settings['record_context']
          deep = (@model.active_path || []).length
          label = deep >= (@depth || 0) && deep > 0 ? 'Open group' : 'Close group'
          @depth = deep
          # Nothing changed, so this step shares its parent's files.
          node = add_step(now, label, 'context', head)
          return push(node['id'])
        end
        return push(head['id']) unless Settings['record_invisible']
      end
      if Settings['on_diverge'] == 'discard' && !@store.children(head['id']).empty?
        @store.discard_after(head['id'])
      end
      label, kind = Summary.describe(@acting_tool, delta)
      push(add_step(now, label, kind, nil, delta)['id'])
      @drifted = false
    end

    def add_step(now, label, kind, same_as = nil, delta = nil)
      attrs = { 'label' => label, 'kind' => kind, 'time' => Time.now.to_i, 's' => now, 'camera' => camera }
      attrs['d'] = delta if delta && !delta.empty?
      attrs.merge!('snap' => same_as['snap'], 'thumb' => same_as['thumb']) if same_as
      node = @store.commit(attrs)
      schedule_capture(node['id'])
      node
    end

    def schedule_capture(node_id)
      UI.start_timer(Settings['snapshot_delay'], false) { guard('Could not take a snapshot of the last step: {reason}') { capture(node_id) } }
    end

    def push(node_id)
      @stack = @stack[0..@pos] << node_id
      @stack.shift while @stack.length > STACK_LIMIT
      @pos = @stack.length - 1
    end

    # After the user pressed undo or redo: find which recorded step the model is really at.
    def settle_navigation(from, now)
      wanted = @pos.between?(0, @stack.length - 1) ? @pos : nil
      found = wanted if wanted && at_step?(@stack[wanted], now) != false
      found ||= (0...@stack.length).sort_by { |i| (i - (wanted || from)).abs }.find { |i| at_step?(@stack[i], now) }
      if found.nil? && (known = @store.ancestors(@store.head['node']).first(STACK_LIMIT).find { |n| at_step?(n, now) })
        restart_stack(known)
        found = 0
      end
      if found
        @pos = found
        @drifted = false
        @store.move_head(@stack[found])
      else
        # One recorded step can hold several undo entries; we are in between two of them.
        @pos = from
        @drifted = true
      end
    end

    # true, false, or nil when the measurements can't be compared.
    def at_step?(id, now)
      node = @store.node(id)
      return false unless node
      results = [node['s'], *@earlier[id]].map { |s| Summary.same?(s, now) }
      results.include?(true) ? true : results.first
    end

    def restart_stack(id)
      @stack = [id]
      @pos = 0
    end

    def measure
      Summary.scan(@model, Settings['deep_scan_limit'])
    end

    # Never leave a state behind that can't be returned to.
    def keep_unrecorded
      if @drifted
        @current = measure
        restart_stack(add_step(@current, 'Partly undone', 'other')['id'])
        @drifted = false
      end
      head = @store.head['node']
      capture(head, true) unless @store.head_node['snap']
    end

    def step_through_undo(target)
      at = @stack.each_index.select { |i| @stack[i] == target['id'] }.min_by { |i| (i - @pos).abs }
      return false unless at
      moves = at - @pos
      moves.abs.times { moves < 0 ? Sketchup.undo : Sketchup.redo }
      now = measure
      if at_step?(target['id'], now) != false
        @pos = at
        @current = now
        return true
      end
      moves.abs.times { moves < 0 ? Sketchup.redo : Sketchup.undo }
      false
    end

    # Swaps the model's contents for a snapshot as one undoable operation. The result is measured
    # before committing; if it isn't the recorded state, everything is rolled back.
    def load_snapshot(target)
      path = @store.snapshot_path(target)
      return complain('The snapshot file is missing.') unless File.exist?(path)
      closes = close_groups
      @model.start_operation("Branchline: #{I18n.step(target)}", true)
      begin
        clear_model
        insert(path, target) unless Summary.nothing?(target['s'])
        got = { 'root' => Summary.tally(@model.entities), 'box' => Summary.box(@model.bounds) }
        raise 'the loaded model does not match the recorded step' unless Summary.restored?(target['s'], got)
        @model.commit_operation
      rescue StandardError => e
        @model.abort_operation
        Branchline.log(e)
        closes.times { push(@store.head['node']) }
        return complain(Branchline.t('Could not restore: {reason}. Your model was left as it was.', reason: Branchline.t(e.message)))
      end
      closes.times { push(@store.head['node']) }
      push(target['id'])
      # Tags, scenes and spare components are not swapped, so the model can measure differently now.
      @current = measure
      (@earlier[target['id']] ||= []) << target['s']
      @store.update_node(target['id'], 's' => @current)
      true
    end

    def close_groups
      n = 0
      while @model.active_path && n < 100
        @model.close_active
        n += 1
      end
      @depth = 0
      n
    end

    # Removes what the model is built from, but keeps components and materials the user has loaded
    # and not used yet: those are not part of any step.
    def clear_model
      used, used_mats = dependencies(@model.entities)
      spare = @model.definitions.reject { |d| used.include?(d) }
      kept, kept_mats = [], []
      spare.each do |d|
        inner, mats = dependencies(d.entities)
        kept |= inner
        kept_mats |= mats
      end
      @model.entities.to_a.each do |e|
        e.locked = false if e.valid? && e.respond_to?(:locked?) && e.locked?
      end
      @model.entities.clear!
      (used - kept).each { |d| @model.definitions.remove(d) if d.valid? }
      (used_mats - kept_mats).each { |m| @model.materials.remove(m) if m.valid? }
    end

    def dependencies(entities)
      defs = {}
      mats = {}
      queue = [entities]
      until queue.empty?
        queue.shift.each do |e|
          mats[e.material] = true if e.respond_to?(:material) && e.material
          mats[e.back_material] = true if e.is_a?(Sketchup::Face) && e.back_material
          next unless e.respond_to?(:definition)
          d = e.definition
          next if defs[d]
          defs[d] = true
          queue << d.entities
        end
      end
      [defs.keys, mats.keys]
    end

    def insert(path, target)
      with_copy(path) do |copy|
        definition = @model.definitions.load(copy)
        raise 'SketchUp could not load the snapshot' unless definition
        instance = @model.entities.add_instance(definition, placement(definition, target))
        raise 'the snapshot could not be unpacked' unless instance.explode
        @model.definitions.remove(definition) if definition.valid?
      end
    end

    # SketchUp may load a file relative to its drawing axes. Compare with the recorded position to
    # find out whether the axes need to be applied again.
    def placement(definition, target)
      identity = Geom::Transformation.new
      return identity if Summary.near?(Summary.box(definition.bounds), target['s']['box'])
      axes = target['camera'] && target['camera']['axes']
      axes ? Geom::Transformation.new(axes) : identity
    end

    # A fresh file name each time: older versions return a cached component for a known path.
    def with_copy(path)
      dir = Dir.mktmpdir('branchline')
      copy = File.join(dir, "step-#{rand(1 << 32).to_s(16)}.skp")
      FileUtils.cp(path, copy)
      yield copy
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    # --- files -------------------------------------------------------------

    def take_snapshot(node)
      name = "#{node['id']}.skp"
      path = File.join(@store.dir, 'snapshots', name)
      started = Time.now
      ok = @model.save_copy(path) && File.size?(path)
      return Branchline.log("Snapshot of step #{node['id']} failed") unless ok
      @store.attach(node['id'], 'snap', name)
      @snapshot_ms = ((Time.now - started) * 1000).round
    end

    def take_thumbnail(node)
      name = "#{node['id']}.jpg"
      width = Settings['thumbnail_width']
      path = File.join(@store.dir, 'thumbs', name)
      ok = @model.active_view.write_image(filename: path, width: width, height: width * 5 / 8,
                                          antialias: true, compression: 0.85)
      @store.attach(node['id'], 'thumb', name) if ok && File.size?(path)
    end

    def camera
      c = @model.active_view.camera
      { 'eye' => c.eye.to_a.map(&:to_f), 'target' => c.target.to_a.map(&:to_f), 'up' => c.up.to_a.map(&:to_f),
        'perspective' => c.perspective?, 'size' => (c.perspective? ? c.fov : c.height).to_f,
        'axes' => @model.axes.transformation.to_a.map(&:to_f) }
    end

    def restore_camera(node)
      c = node['camera'] || return
      cam = Sketchup::Camera.new(c['eye'], c['target'], c['up'])
      cam.perspective = c['perspective']
      c['perspective'] ? cam.fov = c['size'] : cam.height = c['size']
      @model.active_view.camera = cam
    end

    def scene_note(target)
      now = @model.pages.map(&:name)
      return if Summary.sig(now) == target['s']['scene_sig']
      'Geometry restored. Scenes were different at this step and were left as they are.'
    end

    # 'Save as': the new file gets its own copy and the original keeps its history.
    def fork_history(path)
      @store.compact
      copy = @library.fork(@id, path, @store.protected_snapshots)
      @library.unlock(@id)
      @settled = @library.placed?(copy)
      @refused = false
      @id = copy
      @store = Store.new(@library.dir(copy))
    end

    def same_file?(a, b)
      a, b = [a, b].map { |p| File.expand_path(p.tr('\\', '/')) }
      RUBY_PLATFORM =~ /mswin|mingw/ ? a.casecmp?(b) : a == b
    end

    def title
      @path ? File.basename(@path, '.*') : 'Unsaved model'
    end

    def write_info
      @library.write_info(@id, 'title' => title, 'steps' => @store.nodes.length, 'used' => Time.now.to_i)
    end

    # --- plumbing ----------------------------------------------------------

    # Our own changes must not be recorded. SketchUp may deliver their events a moment later, so
    # the hold is released from a timer.
    def hold
      @busy += 1
      yield
    ensure
      UI.start_timer(0, false) { @busy -= 1 }
    end

    def guard(problem)
      yield
    rescue StandardError => e
      Branchline.log(e, 'session')
      Branchline.toast(Branchline.t(problem, reason: e.message), 'error')
    end

    def changed
      @on_change.call(self) if @on_change && !@closed
    end

    def complain(message)
      @error = message
      false
    end

    def success(message = nil)
      { ok: true, message: message }
    end

    def failure(message)
      { ok: false, message: message }
    end
  end
end
