require 'json'
require 'fileutils'
require 'securerandom'

module Branchline
  # Finds the history folder belonging to a model file. The link lives outside the .skp
  # (file path, then the model's GUID for moved files), so models are never modified for bookkeeping.
  class Library
    attr_reader :root

    def self.default_root
      base = ENV['LOCALAPPDATA'] || (RUBY_PLATFORM =~ /darwin/ ? File.expand_path('~/Library/Application Support') : Dir.home)
      File.join(base.encode('UTF-8').tr('\\', '/'), 'Branchline')
    end

    def initialize(root)
      @root = root.dup.force_encoding('UTF-8')
      FileUtils.mkdir_p(File.join(@root, 'histories'))
      @locks = {}
    end

    def dir(id)
      File.join(@root, 'histories', id)
    end

    def create
      id = "#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{SecureRandom.hex(3)}"
      FileUtils.mkdir_p(dir(id))
      lock(id)
      id
    end

    # Returns [history id, saved step] for a model file, or nil.
    def find(path, guid)
      return if path.to_s.empty?
      links = read_links
      link = links[key(path)]
      # Moved or renamed: same GUID, and the original is no longer there.
      link ||= links.find { |k, l| l['guid'] == guid && !File.exist?(k) }&.last
      return unless link && File.directory?(dir(link['id']))
      [link['id'], link['head']]
    end

    def bind(path, guid, id, head)
      links = read_links
      links[key(path)] = { 'id' => id, 'guid' => guid, 'head' => head }
      write_json(File.join(@root, 'links.json'), links)
    end

    def write_info(id, info)
      write_json(File.join(dir(id), 'info.json'), info)
    end

    # Copies a history. Snapshots are hard-linked where the disk allows, so this is nearly free.
    def fork(id)
      copy = create
      from = dir(id)
      Dir.glob('**/*', base: from).each do |rel|
        src = File.join(from, rel)
        dst = File.join(dir(copy), rel)
        next if rel == 'lock'
        if File.directory?(src) then FileUtils.mkdir_p(dst)
        elsif rel =~ %r{\A(snapshots|thumbs)/} then link_or_copy(src, dst)
        else FileUtils.cp(src, dst)
        end
      end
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
      linked = read_links.each_with_object({}) { |(path, l), h| h[l['id']] = path }
      Dir.children(File.join(@root, 'histories')).select { |id| File.directory?(dir(id)) }.map do |id|
        info = read_json(File.join(dir(id), 'info.json'))
        files = Dir.glob(File.join(escape(dir(id)), '**', '*')).select { |f| File.file?(f) }
        { 'id' => id, 'title' => info['title'].to_s, 'path' => linked[id], 'steps' => info['steps'].to_i,
          'bytes' => files.sum { |f| File.size?(f) || 0 }, 'updated' => files.map { |f| File.mtime(f).to_i }.max || 0,
          'open' => @locks.key?(id) }
      end.sort_by { |h| -h['updated'] }
    end

    def delete(id)
      return false unless id =~ /\A[\w-]+\z/ && File.directory?(dir(id)) && !@locks.key?(id)
      return false unless lock(id)
      unlock(id)
      FileUtils.rm_rf(dir(id))
      links = read_links.reject { |_, l| l['id'] == id }
      write_json(File.join(@root, 'links.json'), links)
      true
    end

    # Histories of models that were never saved are kept for a while in case of a crash.
    def sweep(days)
      linked = read_links.values.map { |l| l['id'] }
      cutoff = Time.now.to_i - days * 86_400
      list.each { |h| delete(h['id']) if !linked.include?(h['id']) && !h['open'] && h['updated'] < cutoff }
    end

    private

    def key(path)
      path = File.expand_path(path.tr('\\', '/'))
      RUBY_PLATFORM =~ /mswin|mingw/ ? path.downcase : path
    end

    def escape(path)
      path.gsub(/[\[\]{}*?\\]/) { |c| "\\#{c}" }
    end

    def link_or_copy(src, dst)
      File.link(src, dst)
    rescue SystemCallError, NotImplementedError
      FileUtils.cp(src, dst)
    end

    def read_links
      read_json(File.join(@root, 'links.json'))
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
