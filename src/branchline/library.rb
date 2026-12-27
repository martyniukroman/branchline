require 'json'
require 'fileutils'
require 'securerandom'

module Branchline
  # Knows every history on this computer and which model it belongs to.
  #
  # A history is one folder next to its model: "house.skp" and "house.branchline". Only while there
  # is no saved model to put it next to does it wait in <home>/unsaved/<id>. The home folder also
  # has projects.json, the list of all histories. Each history describes itself in info.json too, so
  # one that is copied or moved together with its model is recognised again, also on another
  # computer. The .skp is never modified for bookkeeping.
  class Library
    EXTENSION = '.branchline'.freeze
    ID = /\A[\w-]+\z/.freeze

    def self.default_home
      base = ENV['LOCALAPPDATA'] || (RUBY_PLATFORM =~ /darwin/ ? File.expand_path('~/Library/Application Support') : Dir.home)
      File.join(base.encode('UTF-8').tr('\\', '/'), 'Branchline')
    end

    def initialize(home)
      @home = home.dup.force_encoding('UTF-8')
      FileUtils.mkdir_p(File.join(@home, 'unsaved'))
      @locks = {}
      @dirs = {}
    end

    def dir(id)
      @dirs[id] || (projects[id] || {})['dir'] || waiting(id)
    end

    def beside(path)
      "#{path.tr('\\', '/').sub(/\.skp\z/i, '')}#{EXTENSION}"
    end

    def create
      id = new_id
      @dirs[id] = waiting(id)
      FileUtils.mkdir_p(@dirs[id])
      lock(id)
      id
    end

    # Returns [history id, saved step] for a model file, or nil.
    def find(path, guid)
      return if path.to_s.empty?
      all = projects
      id = all.keys.find { |k| same?(all[k]['path'], path) && kept?(all[k]['dir']) } || adopt(path)
      unless id
        # Moved or renamed: same GUID, and the original is no longer there.
        id = all.keys.find { |k| guid && all[k]['guid'] == guid && all[k]['path'] && !File.exist?(all[k]['path']) && kept?(all[k]['dir']) }
        return unless id
        follow(id, path)
        change { |list| list[id]['path'] = clean(path) }
      end
      [id, projects[id]['head']]
    end

    # Links a history to a model file. 'head' is the step the file on disk is at.
    def bind(path, guid, id, head)
      link = { 'path' => clean(path), 'guid' => guid, 'head' => head }
      change do |list|
        list.each { |k, p| p['path'] = nil if k != id && same?(p['path'], path) }
        list[id] = (list[id] || {}).merge(link).merge('dir' => dir(id))
      end
      write_info(id, link)
    end

    # Whether a history has its final place next to a model.
    def placed?(id)
      beside?(dir(id))
    end

    def write_info(id, info)
      file = File.join(dir(id), 'info.json')
      write_json(file, read_json(file).merge(info).merge('id' => id))
    end

    # Puts a history next to its model. Returns false, and leaves it where it is, when that is
    # not possible: no permission, or something else already has that name.
    def move_beside(id, path)
      relocate(id, beside(path), true)
    end

    # Keeps a history next to its model after the model was moved or renamed.
    def follow(id, path)
      relocate(id, beside(path), false) if beside?(dir(id))
    end

    # Copies a history, next to a model file when a path is given. Snapshots are hard-linked where
    # the disk allows, so this is nearly free. On another disk only the snapshots in 'keep' (or the
    # latest one) are copied, because a large history would block SketchUp for minutes.
    def fork(id, path = nil, keep = nil)
      from = dir(id)
      copy = new_id
      @dirs[copy] = (path && free?(beside(path)) && make(beside(path))) || make(waiting(copy))
      to = @dirs[copy]
      %w[snapshots thumbs].each { |sub| FileUtils.mkdir_p(File.join(to, sub)) }
      snapshots = files_in(from, 'snapshots')
      keep ||= [snapshots.max_by(&:to_i)]
      snapshots.each do |f|
        src = File.join(from, 'snapshots', f)
        dst = File.join(to, 'snapshots', f)
        FileUtils.cp(src, dst) if !link(src, dst) && keep.include?(f)
      end
      files_in(from, 'thumbs').each do |f|
        src = File.join(from, 'thumbs', f)
        dst = File.join(to, 'thumbs', f)
        link(src, dst) || FileUtils.cp(src, dst)
      end
      FileUtils.cp(File.join(from, 'journal.jsonl'), File.join(to, 'journal.jsonl'))
      lock(copy)
      copy
    end

    # False when another SketchUp window has this history open.
    def lock(id)
      return true if @locks[id]
      file = File.open(File.join(dir(id), 'lock'), 'a')
      if file.flock(File::LOCK_EX | File::LOCK_NB)
        @locks[id] = file
        true
      else
        file.close
        false
      end
    end

    def unlock(id)
      file = @locks.delete(id)
      file.close if file
    end

    def list
      all = projects
      found = {}
      Dir.children(File.join(@home, 'unsaved')).each { |id| found[id] = waiting(id) if id =~ ID && File.directory?(waiting(id)) }
      all.each { |id, p| found[id] = p['dir'] if kept?(p['dir']) }
      found.map { |id, at| describe(id, at, (all[id] || {})['path']) }.sort_by { |h| -h['updated'] }
    end

    # Deletes a history that is not open anywhere. The model file is never touched.
    def delete(id)
      return false if @locks.key?(id) || !(id =~ ID)
      at = dir(id)
      return false unless File.directory?(at) && (history?(at) || at == waiting(id)) && lock(id)
      unlock(id)
      wipe(at)
      change { |all| all.delete(id) }
      @dirs.delete(id)
      true
    end

    # Deletes the snapshots of a history that is not open, except of its starred steps, branch ends
    # and forks. The map, names, notes and pictures stay. Returns the bytes freed, or nil.
    def slim(id)
      return if @locks.key?(id) || !(id =~ ID) || !history?(dir(id)) || !lock(id)
      begin
        used = describe(id, dir(id), nil)['updated']
        store = Store.new(dir(id))
        before = store.bytes
        store.prune(0, store.nodes.length)
        store.compact
        write_info(id, 'used' => used)
        before - store.bytes
      ensure
        unlock(id)
      end
    end

    # Histories of models that were never saved are kept for a while in case of a crash.
    def sweep(days)
      cutoff = Time.now.to_i - days * 86_400
      all = projects
      list.each { |h| delete(h['id']) if !all.key?(h['id']) && !h['open'] && h['updated'] < cutoff }
    end

    private

    def waiting(id)
      File.join(@home, 'unsaved', id)
    end

    def new_id
      "#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{SecureRandom.hex(3)}"
    end

    def beside?(at)
      at.to_s.end_with?(EXTENSION)
    end

    def history?(at)
      !at.to_s.empty? && File.file?(File.join(at, 'journal.jsonl'))
    end

    def kept?(at)
      beside?(at) && history?(at)
    end

    def free?(at)
      !File.exist?(at) || (File.directory?(at) && Dir.children(at).empty?)
    end

    def make(at)
      FileUtils.mkdir_p(at)
      at
    rescue SystemCallError => e
      Branchline.log(e, 'history folder')
      nil
    end

    # A history found next to a model that this computer has no record of.
    def adopt(path)
      at = beside(path)
      return unless history?(at)
      info = read_json(File.join(at, 'info.json'))
      id = info['id'].to_s
      known = projects[id]
      # The model was copied together with its history, so the copy needs an identity of its own.
      id = new_id if id !~ ID || (known && !same?(known['dir'], at) && history?(known['dir']))
      @dirs[id] = at
      bind(path, info['guid'], id, info['head'])
      id
    end

    def relocate(id, to, copy)
      from = dir(id)
      return false if same?(from, to) || !free?(to)
      locked = @locks.key?(id)
      unlock(id)
      begin
        Dir.rmdir(to) if File.exist?(to)
        File.rename(from, to)
      rescue SystemCallError
        return false unless copy && copy_across(from, to)
      end
      @dirs[id] = to
      change { |all| all[id]['dir'] = to if all[id] }
      true
    rescue SystemCallError => e
      Branchline.log(e, 'history folder')
      false
    ensure
      lock(id) if locked
    end

    # Folders can't be renamed to another disk, so copy, check, and only then remove the original.
    def copy_across(from, to)
      FileUtils.mkdir_p(to)
      %w[snapshots thumbs].each do |sub|
        FileUtils.mkdir_p(File.join(to, sub))
        files_in(from, sub).each { |f| copy_checked(File.join(from, sub, f), File.join(to, sub, f)) }
      end
      %w[info.json journal.jsonl].each { |f| copy_checked(File.join(from, f), File.join(to, f)) if File.exist?(File.join(from, f)) }
      remove_original(from)
      true
    rescue SystemCallError => e
      Branchline.log(e, 'history folder')
      wipe(to) if File.directory?(to)
      false
    end

    # The copy is complete by now, so a file that can't be deleted here only wastes space.
    def remove_original(from)
      wipe(from)
    rescue SystemCallError => e
      Branchline.log(e, 'history folder')
    end

    def copy_checked(src, dst)
      FileUtils.cp(src, dst)
      raise Errno::EIO, dst unless File.size(src) == File.size(dst)
    end

    # Removes only files this plugin writes. Anything else the user keeps in there stays, and so
    # does the folder then. The journal goes last, so a half-deleted history is still listed.
    def wipe(at)
      { 'snapshots' => /\A\d+\.sk[pb]\z/, 'thumbs' => /\A\d+\.jpg\z/ }.each do |sub, ours|
        folder = File.join(at, sub)
        next unless File.directory?(folder)
        Dir.children(folder).each { |f| File.delete(File.join(folder, f)) if f =~ ours }
        Dir.rmdir(folder) if Dir.children(folder).empty?
      end
      %w[lock info.json info.json.tmp journal.jsonl.tmp journal.jsonl].each do |f|
        File.delete(File.join(at, f)) if File.exist?(File.join(at, f))
      end
      Dir.rmdir(at) if Dir.children(at).empty?
    end

    def describe(id, at, path)
      info = read_json(File.join(at, 'info.json'))
      thumbs = files_in(at, 'thumbs')
      files = files_in(at, 'snapshots').map { |f| File.join(at, 'snapshots', f) } + thumbs.map { |f| File.join(at, 'thumbs', f) }
      files += %w[journal.jsonl info.json].map { |f| File.join(at, f) }.select { |f| File.exist?(f) }
      { 'id' => id, 'title' => info['title'].to_s, 'path' => path, 'dir' => at, 'steps' => info['steps'].to_i,
        'bytes' => files.sum { |f| File.size?(f) || 0 }, 'updated' => info['used'] || files.map { |f| File.mtime(f).to_i }.max || 0,
        'thumb' => (File.join(at, 'thumbs', thumbs.max_by(&:to_i)) unless thumbs.empty?), 'open' => @locks.key?(id),
        # Never saved, or its model file is gone.
        'state' => path ? (File.exist?(path) ? 'ok' : 'missing') : (beside?(at) ? 'missing' : 'unsaved') }
    end

    def files_in(at, sub)
      folder = File.join(at, sub)
      File.directory?(folder) ? Dir.children(folder).select { |f| f =~ /\A\d+\.\w+\z/ } : []
    end

    def link(src, dst)
      File.link(src, dst)
      true
    rescue SystemCallError, NotImplementedError
      false
    end

    def clean(path)
      File.expand_path(path.tr('\\', '/'))
    end

    def same?(a, b)
      return false if a.to_s.empty? || b.to_s.empty?
      RUBY_PLATFORM =~ /mswin|mingw/ ? clean(a).casecmp?(clean(b)) : clean(a) == clean(b)
    end

    # --- the project list --------------------------------------------------

    def projects
      read_json(File.join(@home, 'projects.json'))
    end

    # Several SketchUp windows share the list, so read, change and write it as one step.
    def change
      File.open(File.join(@home, 'projects.lock'), 'a') do |f|
        f.flock(File::LOCK_EX)
        all = projects
        yield all
        write_json(File.join(@home, 'projects.json'), all)
      end
    end

    def read_json(path)
      File.exist?(path) ? JSON.parse(File.read(path, encoding: 'UTF-8')) : {}
    rescue JSON::ParserError, SystemCallError
      {}
    end

    def write_json(path, data)
      tmp = "#{path}.tmp"
      File.write(tmp, JSON.generate(data), encoding: 'UTF-8')
      File.rename(tmp, path)
    end
  end
end
