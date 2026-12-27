require 'json'

module Branchline
  # The history window. Page -> Ruby: sketchup.call(action, json). Ruby -> page: BL.receive(json).
  class Panel
    ACTIONS = %w[ready restore step star note rename branch_new branch_edit branch_delete branch_switch place export github
                 settings settings_reset record library library_delete library_slim library_export open_folder].freeze

    GITHUB = 'https://github.com/martyniukroman'.freeze

    def initialize(app)
      @app = app
    end

    def visible?
      @dialog && @dialog.visible?
    end

    def show
      return @dialog.bring_to_front if visible?
      @ready = false
      @dialog = UI::HtmlDialog.new(dialog_title: 'Branchline', preferences_key: 'Branchline.Panel', scrollable: false,
                                   resizable: true, width: 1080, height: 720, min_width: 380, min_height: 420,
                                   style: UI::HtmlDialog::STYLE_DIALOG)
      @dialog.set_file(File.join(__dir__, 'ui', 'index.html'))
      @dialog.add_action_callback('call') { |_, action, json| dispatch(action, json) }
      @dialog.set_on_closed { @ready = false }
      @dialog.show
    end

    def close
      @dialog.close if visible?
    end

    def send_all
      s = session
      return unless s
      s.store.take_changes
      push('init', state(s).merge('nodes' => s.store.nodes.values.map { |n| public_node(n) }, 'settings' => Settings.all, 'defaults' => Settings.defaults,
                                  'language' => I18n.language, 'strings' => I18n.strings, 'version' => VERSION))
    end

    def send_changes
      s = session
      return unless s && @ready && visible?
      changes = s.store.take_changes
      push('patch', state(s).merge('nodes' => changes['nodes'].map { |n| public_node(n) }, 'removed' => changes['removed']))
    end

    def send_settings
      push('settings', 'settings' => Settings.all, 'language' => I18n.language, 'strings' => I18n.strings)
    end

    def push(type, data = {})
      return unless @ready && visible?
      data = data.merge('text' => Branchline.t(data['text'])) if type == 'toast'
      json = JSON.generate(data.merge('type' => type)).gsub('</', '<\/').gsub("\u2028", '\u2028').gsub("\u2029", '\u2029')
      @dialog.execute_script("BL.receive(#{json})")
    end

    private

    def session
      @app.session
    end

    def state(s)
      { 'branches' => s.store.branches.values, 'head' => s.store.head, 'info' => s.info, 'undoable' => s.reachable_by_undo,
        'recording' => Settings['recording'] }
    end

    def public_node(n)
      out = n.reject { |k, _| k == 'camera' }
      path = session.store.thumb_path(n)
      out['img'] = file_url(path) if path
      # Lets the page say when two pictures were taken from different viewpoints.
      out['view'] = Summary.sig(n['camera'].reject { |k, _| k == 'axes' }.transform_values { |v| v.is_a?(Array) ? v.map { |x| x.round(2) } : v }) if n['camera']
      out['size'] = File.size?(session.store.snapshot_path(n)) if n['snap']
      out
    end

    def file_url(path)
      parts = path.split('/').each_with_index.map do |part, i|
        i.zero? && part =~ /\A[A-Za-z]:\z/ ? part : part.b.gsub(/[^\w.~-]/n) { |c| format('%%%02X', c.ord) }
      end
      "file:///#{parts.join('/').sub(%r{\A/}, '')}"
    end

    # Leaves the page's callback before working, so the window can show that something is happening.
    def dispatch(action, json)
      return unless ACTIONS.include?(action)
      args = json.to_s.empty? ? {} : JSON.parse(json)
      UI.start_timer(0.03, false) do
        begin
          send("on_#{action}", args)
        rescue StandardError => e
          Branchline.log(e, action)
          push('toast', 'text' => Branchline.t('Something went wrong: {reason}', reason: e.message), 'tone' => 'error')
        ensure
          push('idle')
        end
      end
    end

    def report(result)
      push('toast', 'text' => result[:message], 'tone' => result[:ok] ? 'info' : 'error') if result[:message]
    end

    def error(text)
      push('toast', 'text' => text, 'tone' => 'error')
    end

    def on_ready(_)
      @ready = true
      send_all
    end

    def on_restore(a)
      report(session.restore(a['id'].to_i))
    end

    def on_step(a)
      report(session.step(a['by'].to_i))
    end

    def on_star(a)
      session.store.update_node(a['id'].to_i, 'star' => a['on'] == true)
      send_changes
    end

    def on_note(a)
      session.store.update_node(a['id'].to_i, 'note' => a['text'].to_s[0, 2000])
      send_changes
    end

    def on_rename(a)
      name = a['label'].to_s.strip[0, 80]
      session.store.update_node(a['id'].to_i, 'label' => name, 'named' => true) unless name.empty?
      send_changes
    end

    def on_branch_new(a)
      id = a['id'].to_i
      return error('That step no longer exists.') unless session.store.node(id)
      branch = session.store.add_branch(a['name'], id)
      result = session.restore(id, branch['id'])
      session.store.delete_branch(branch['id']) unless result[:ok]
      report(result)
      send_changes
    end

    def on_branch_edit(a)
      session.store.update_branch(a['id'].to_i, 'name' => a['name'], 'color' => a['color'])
      send_changes
    end

    def on_branch_delete(a)
      problem = session.store.delete_branch(a['id'].to_i)
      problem ? error(problem) : send_changes
    end

    def on_branch_switch(a)
      branch = session.store.branches[a['id'].to_i]
      return error('That branch no longer exists.') unless branch
      report(session.restore(branch['tip'], branch['id']))
    end

    def on_place(a)
      report(session.place(a['id'].to_i))
    end

    def on_export(a)
      node = session.store.node(a['id'].to_i)
      save_as(session.store.snapshot_path(node), Branchline.t('{title} - step {id}.skp', title: Branchline.t(session.info['title']), id: a['id'].to_i))
    end

    def save_as(source, name)
      return error('This step has no snapshot to save.') unless source && File.exist?(source)
      target = UI.savepanel(Branchline.t('Save step as SketchUp file'), nil, name.gsub(%r{[\\/:*?"<>|]}, '-'))
      return unless target
      target += '.skp' unless target =~ /\.skp\z/i
      return error('That file is open right now. Choose another name.') if target.tr('\\', '/').casecmp?(@app.model_path)
      FileUtils.cp(source, target)
      push('toast', 'text' => Branchline.t('Saved {name}', name: File.basename(target)), 'tone' => 'info')
    end

    def on_settings(a)
      @app.update_settings(a)
      send_settings
      send_changes
    end

    def on_settings_reset(_)
      @app.reset_settings
      send_settings
      send_changes
    end

    def on_record(a)
      on_settings('recording' => a['on'] == true)
    end

    def on_library(_)
      items = @app.library.list.map { |h| h['thumb'] ? h.merge('img' => file_url(h['thumb'])) : h }
      push('library', { 'items' => items, 'current' => session && session.id }.merge(free_space))
    end

    # The page sends ids only; which folders they are is looked up here.
    def on_library_delete(a)
      failed = ids(a).reject { |id| @app.library.delete(id) }
      error('That history is in use and can’t be deleted.') unless failed.empty?
      on_library(nil)
    end

    def on_library_slim(a)
      freed = ids(a).map { |id| session && id == session.id ? slim_current : @app.library.slim(id) }
      error('That history is in use in another window.') if freed.include?(nil)
      push('toast', 'text' => Branchline.t('Freed {size}', size: megabytes(freed.compact.sum)), 'tone' => 'info') if freed.any?
      on_library(nil)
    end

    def slim_current
      store = session.store
      before = store.bytes
      store.prune(0, store.nodes.length)
      send_changes
      before - store.bytes
    end

    def ids(a)
      (a['ids'] || []).map(&:to_s)
    end

    def megabytes(bytes)
      Branchline.t('{n} MB', n: (bytes / 1_048_576.0).round)
    end

    # Free space on the disk this model's history is on. Left out when Windows doesn't tell.
    def free_space
      return {} unless session && Sketchup.platform == :platform_win && session.store.dir =~ /\A([A-Za-z]:)/
      drive = Regexp.last_match(1).upcase
      require 'win32ole'
      { 'drive' => drive, 'free' => WIN32OLE.new('Scripting.FileSystemObject').GetDrive(drive).AvailableSpace.to_f }
    rescue LoadError, StandardError => e
      Branchline.log(e, 'free space')
      {}
    end

    def on_library_export(a)
      item = @app.library.list.find { |h| h['id'] == a['id'] }
      return error('That history no longer exists.') unless item
      folder = File.join(item['dir'], 'snapshots')
      latest = File.directory?(folder) && Dir.children(folder).select { |f| f =~ /\A\d+\.skp\z/ }.max_by(&:to_i)
      save_as(latest && File.join(folder, latest), Branchline.t('{title} - recovered.skp', title: Branchline.t(item['title'])))
    end

    def on_github(_)
      UI.openURL(GITHUB)
    end

    def on_open_folder(a)
      item = @app.library.list.find { |h| h['id'] == a['id'] }
      item ? UI.openURL(file_url(item['dir'])) : error('That history no longer exists.')
    end
  end
end
