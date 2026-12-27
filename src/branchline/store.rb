require 'json'
require 'fileutils'

module Branchline
  # The history tree of one model, persisted as an append-only journal so recording an action
  # costs one short write no matter how long the history is. Pure Ruby: no SketchUp API here.
  class Store
    COLORS = %w[blue red green amber violet teal pink slate].freeze
    attr_reader :dir, :nodes, :branches, :head

    def initialize(dir)
      @dir = dir
      @nodes = {}
      @branches = {}
      @head = { 'node' => nil, 'branch' => nil }
      @children = Hash.new { |h, k| h[k] = [] }
      @sizes = {}
      @next_node = 1
      @next_branch = 1
      @lines = 0
      clear_changes
      FileUtils.mkdir_p(File.join(dir, 'snapshots'))
      FileUtils.mkdir_p(File.join(dir, 'thumbs'))
      load_journal
    end

    # The folder was moved; nothing in it changed.
    def moved_to(dir)
      @dir = dir
    end

    def empty?
      @nodes.empty?
    end

    def node(id)
      @nodes[id]
    end

    def head_node
      @nodes[@head['node']]
    end

    def children(id)
      @children[id]
    end

    # --- writing -----------------------------------------------------------

    # Adds an action after the head. Continuing from anywhere but a branch tip forks a new branch.
    def commit(attrs)
      parent = @head['node']
      branch = @branches[@head['branch']]
      if branch.nil?
        branch = add_branch('Main', parent)
      elsif branch['tip'] != parent
        branch = add_branch(nil, parent)
      end
      id = @next_node
      @next_node += 1
      node = attrs.merge('id' => id, 'parent' => parent, 'branch' => branch['id'])
      @nodes[id] = node
      @children[parent] << id
      branch['tip'] = id
      write_node(node)
      write_branch(branch)
      move_head(id, branch['id'])
      node
    end

    def update_node(id, changes)
      node = @nodes[id]
      return unless node
      node.merge!(changes)
      write_node(node)
      node
    end

    def add_branch(name, at)
      id = @next_branch
      @next_branch += 1
      name = unique_name(clean_name(name) || "Branch #{id - 1}")
      used = @branches.values.map { |b| b['color'] }
      color = (COLORS - used).first || COLORS[(id - 1) % COLORS.length]
      branch = { 'id' => id, 'name' => name, 'color' => color, 'base' => at, 'tip' => at }
      @branches[id] = branch
      write_branch(branch)
      branch
    end

    def update_branch(id, changes)
      branch = @branches[id]
      return unless branch
      name = clean_name(changes['name'])
      branch['name'] = unique_name(name, id) if name
      branch['color'] = changes['color'] if COLORS.include?(changes['color'])
      write_branch(branch)
      branch
    end

    # Without a branch, stay on the current one when it ends here, else follow the node's own.
    def move_head(node_id, branch_id = nil)
      current = @branches[@head['branch']]
      branch_id ||= current && current['tip'] == node_id ? current['id'] : @nodes[node_id]['branch']
      @head = { 'node' => node_id, 'branch' => branch_id }
      append('h' => @head)
    end

    # Deletes a branch and the steps only it uses. Steps another branch grew from are handed to it.
    # Returns an error string, or nil on success.
    def delete_branch(id)
      branch = @branches[id]
      return 'That branch no longer exists.' unless branch
      return 'You are on this branch. Switch to another one first.' if @head['branch'] == id
      own = @nodes.values.select { |n| n['branch'] == id }.map { |n| n['id'] }
      heir = nil
      kept = []
      @branches.each_value do |other|
        next if other['id'] == id
        shared = ancestors(other['tip']) & own
        heir, kept = other, shared if shared.length > kept.length
      end
      doomed = own - kept
      return 'The model is currently at a step on this branch. Go to another step first.' if doomed.include?(@head['node'])
      kept.each { |n| update_node(n, 'branch' => heir['id']) }
      if heir
        heir['base'] = branch['base']
        write_branch(heir)
      end
      remove_nodes(doomed)
      @branches.delete(id)
      append('db' => id)
      nil
    end

    # Drops everything after a step (used when the user prefers linear history).
    def discard_after(id)
      doomed = []
      queue = @children[id].dup
      until queue.empty?
        n = queue.shift
        doomed << n
        queue.concat(@children[n])
      end
      return if doomed.empty?
      @branches.values.each do |b|
        if doomed.include?(b['tip']) && b['id'] != @nodes[id]['branch']
          @branches.delete(b['id'])
          append('db' => b['id'])
        elsif doomed.include?(b['tip'])
          b['tip'] = id
          write_branch(b)
        end
      end
      remove_nodes(doomed)
      move_head(id) if @head['node'] == id
    end

    # --- queries -----------------------------------------------------------

    def ancestors(id)
      list = []
      while id && @nodes[id]
        list << id
        id = @nodes[id]['parent']
      end
      list
    end

    # Steps back to the nearest one that has a snapshot (0 = this one has it), nil when none does.
    def distance_to_snapshot(id)
      ancestors(id).index { |n| @nodes[n]['snap'] }
    end

    def snapshot_path(node)
      node && node['snap'] ? File.join(@dir, 'snapshots', node['snap']) : nil
    end

    def thumb_path(node)
      node && node['thumb'] ? File.join(@dir, 'thumbs', node['thumb']) : nil
    end

    def attach(id, kind, filename)
      path = File.join(@dir, kind == 'snap' ? 'snapshots' : 'thumbs', filename)
      @sizes["#{kind}/#{filename}"] = File.size?(path) || 0
      update_node(id, kind => filename)
    end

    def protected_snapshots
      protected_ids.map { |id| @nodes[id] && @nodes[id]['snap'] }.compact
    end

    def bytes
      @sizes.values.sum
    end

    # --- retention ---------------------------------------------------------

    # Frees space oldest-first. The current step, starred steps, branch tips and fork points keep
    # their snapshots, so a limit can be exceeded when only protected steps are left.
    def prune(max_bytes, max_nodes)
      if bytes > max_bytes
        keep = protected_ids
        @nodes.keys.sort.each do |id|
          break if bytes <= max_bytes
          node = @nodes[id]
          next if keep.include?(id) || node['snap'].nil?
          file = node['snap']
          update_node(id, 'snap' => nil, 'pruned' => true)
          release('snap', file)
        end
      end
      while @nodes.length > max_nodes
        root = @nodes[@nodes.keys.min]
        kids = @children[root['id']]
        break if kids.length != 1 || root['star'] || root['id'] == @head['node'] ||
                 @branches.values.any? { |b| b['tip'] == root['id'] }
        update_node(kids.first, 'parent' => nil)
        @children[nil] << kids.first
        @children[root['id']] = []
        @branches.each_value { |b| (b['base'] = kids.first; write_branch(b)) if b['base'] == root['id'] }
        remove_nodes([root['id']])
      end
    end

    # --- change feed for the panel ----------------------------------------

    def take_changes
      changes = { 'nodes' => @dirty.keys.map { |id| @nodes[id] }.compact, 'removed' => @gone }
      clear_changes
      changes
    end

    # Rewrites the journal to its shortest form. Written aside and renamed, so a crash loses nothing.
    def compact
      tmp = "#{journal}.tmp"
      File.open(tmp, 'w:UTF-8') do |f|
        f.puts JSON.generate('c' => [@next_node, @next_branch])
        @branches.each_value { |b| f.puts JSON.generate('b' => b) }
        @nodes.each_value { |n| f.puts JSON.generate('n' => n) }
        f.puts JSON.generate('h' => @head)
      end
      File.rename(tmp, journal)
      @lines = @nodes.length + @branches.length + 2
    end

    private

    def journal
      File.join(@dir, 'journal.jsonl')
    end

    def clear_changes
      @dirty = {}
      @gone = []
    end

    def write_node(node)
      @dirty[node['id']] = true
      append('n' => node)
    end

    def write_branch(branch)
      append('b' => branch)
    end

    def append(record)
      File.open(journal, 'a:UTF-8') { |f| f.puts JSON.generate(record) }
      @lines += 1
      compact if @lines > 500 && @lines > (@nodes.length + @branches.length) * 6
    end

    def load_journal
      return unless File.exist?(journal)
      File.foreach(journal, encoding: 'UTF-8') do |line|
        @lines += 1
        rec = begin
          JSON.parse(line)
        rescue JSON::ParserError
          next # a crash can cut the last line short
        end
        if (n = rec['n']) then @nodes[n['id']] = n
        elsif (b = rec['b']) then @branches[b['id']] = b
        elsif rec['h'] then @head = rec['h']
        elsif rec['dn'] then rec['dn'].each { |id| @nodes.delete(id) }
        elsif rec['db'] then @branches.delete(rec['db'])
        elsif rec['c'] then @next_node, @next_branch = rec['c']
        end
      end
      @next_node = [@next_node, (@nodes.keys.max || 0) + 1].max
      @next_branch = [@next_branch, (@branches.keys.max || 0) + 1].max
      @nodes.keys.sort.each do |id|
        node = @nodes[id]
        node['parent'] = nil unless @nodes.key?(node['parent'])
        @children[node['parent']] << id
        %w[snap thumb].each do |kind|
          next unless node[kind]
          size = File.size?(File.join(@dir, kind == 'snap' ? 'snapshots' : 'thumbs', node[kind]))
          size ? @sizes["#{kind}/#{node[kind]}"] = size : node[kind] = nil
        end
      end
      @branches.delete_if { |_, b| !@nodes.key?(b['tip']) }
      repair_head
      compact unless @nodes.empty?
    end

    def repair_head
      return if @nodes.empty? || (@nodes.key?(@head['node']) && @branches.key?(@head['branch']))
      last = @nodes[@nodes.keys.max]
      unless @branches.key?(last['branch'])
        @branches[last['branch']] = { 'id' => last['branch'], 'name' => 'Recovered', 'color' => 'slate',
                                      'base' => last['parent'], 'tip' => last['id'] }
      end
      @head = { 'node' => last['id'], 'branch' => last['branch'] }
    end

    def remove_nodes(ids)
      return if ids.empty?
      files = ids.flat_map { |id| [['snap', @nodes[id]['snap']], ['thumb', @nodes[id]['thumb']]] }
      ids.each do |id|
        parent = @nodes[id]['parent']
        @children[parent].delete(id)
        @children.delete(id)
        @nodes.delete(id)
        @dirty.delete(id)
      end
      @gone.concat(ids)
      append('dn' => ids)
      files.each { |kind, file| release(kind, file) if file }
    end

    # Steps can share a file (opening a group changes nothing), so delete only the last reference.
    def release(kind, file)
      return if @nodes.each_value.any? { |n| n[kind] == file }
      @sizes.delete("#{kind}/#{file}")
      File.delete(File.join(@dir, kind == 'snap' ? 'snapshots' : 'thumbs', file))
    rescue SystemCallError
      nil # already gone or locked by another program
    end

    def protected_ids
      ids = @branches.values.map { |b| b['tip'] } << @head['node']
      @nodes.each_value { |n| ids << n['id'] if n['star'] || @children[n['id']].length > 1 }
      ids.uniq
    end

    def clean_name(name)
      name = name.to_s.strip[0, 60]
      name.empty? ? nil : name
    end

    def unique_name(name, except = nil)
      taken = @branches.values.reject { |b| b['id'] == except }.map { |b| b['name'] }
      return name unless taken.include?(name)
      n = 2
      n += 1 while taken.include?("#{name} (#{n})")
      "#{name} (#{n})"
    end
  end
end
