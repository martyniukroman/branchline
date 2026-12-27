require 'sketchup.rb'

module Branchline
  %w[settings i18n store library summary session panel].each { |f| require File.join(__dir__, f) }

  class ModelWatcher < Sketchup::ModelObserver
    def initialize(app)
      super()
      @app = app
    end

    def onTransactionCommit(model)
      @app.event(model, :commit)
    end

    def onTransactionUndo(model)
      @app.event(model, :undo)
    end

    def onTransactionRedo(model)
      @app.event(model, :redo)
    end

    def onActivePathChanged(model)
      @app.with(model, &:path_changed)
    end

    def onPostSaveModel(model)
      @app.saved(model)
    end
  end

  class ToolWatcher < Sketchup::ToolsObserver
    def initialize(app)
      super()
      @app = app
    end

    def onActiveToolChanged(tools, name, _id)
      @app.with(tools.model, true) { |s| s.tool_changed(name) }
    end
  end

  class AppWatcher < Sketchup::AppObserver
    def initialize(app)
      super()
      @app = app
    end

    def onNewModel(model)
      @app.attach_soon(model)
    end

    def onOpenModel(model)
      @app.attach_soon(model)
    end

    def onActivateModel(_model)
      @app.activated
    end

    def onQuit
      @app.quit
    end

    def expectsStartupModelNotifications
      true
    end
  end

  # Owns the open sessions (one per model window) and the panel.
  class App
    attr_reader :library, :panel

    def initialize
      root = Settings['storage_dir']
      begin
        @library = Library.new(root.empty? ? Library.default_root : root)
      rescue SystemCallError => e
        Branchline.log(e, 'storage folder')
        @library = Library.new(Library.default_root)
      end
      @library.sweep(Settings['keep_unsaved_days'])
      @sessions = {}
      @watcher = ModelWatcher.new(self)
      @tools = ToolWatcher.new(self)
      @panel = Panel.new(self)
      Sketchup.add_observer(AppWatcher.new(self))
      attach_soon(Sketchup.active_model)
      @panel.show if Settings['open_on_start']
    end

    def session
      model = Sketchup.active_model
      model && @sessions[key(model)]
    end

    # Windows has one model window; only macOS can have several open at once.
    def key(model)
      Sketchup.platform == :platform_osx ? model : :only
    end

    def model_path
      Sketchup.active_model.path.tr('\\', '/')
    end

    # On Windows a new file reuses the model object, so the old session ends when the next begins.
    def attach_soon(model)
      return unless model
      @attaching ||= {}
      return if @attaching[key(model)]
      @attaching[key(model)] = true
      detach(model)
      UI.start_timer(0.2, false) do
        @attaching.delete(key(model))
        attach(model) if !model.respond_to?(:valid?) || model.valid?
      end
    end

    def attach(model)
      detach(model)
      @sessions[key(model)] = Session.new(model, @library) { |s| @panel.send_changes if s.equal?(session) }
      model.remove_observer(@watcher)
      model.add_observer(@watcher)
      model.tools.remove_observer(@tools)
      model.tools.add_observer(@tools)
      @panel.send_all
    rescue StandardError => e
      Branchline.log(e, 'attach')
      Branchline.toast(Branchline.t('Could not start recording: {reason}', reason: e.message), 'error')
    end

    def detach(model)
      old = @sessions.delete(key(model))
      old.close if old
    rescue StandardError => e
      Branchline.log(e, 'close')
    end

    # Observers must never raise into SketchUp.
    def with(model, fallback = false)
      s = @sessions[key(model)] || (fallback ? session : nil)
      yield s if s
    rescue StandardError => e
      Branchline.log(e, 'observer')
    end

    def event(model, kind)
      with(model) { |s| s.notify(kind) }
    end

    def saved(model)
      with(model) do |s|
        next if s.busy? # one of our own snapshots
        UI.start_timer(0, false) { with(model) { |now| now.saved(model.path) } }
      end
    end

    def activated
      @panel.send_all
    end

    def quit
      @sessions.values.each(&:close)
    rescue StandardError => e
      Branchline.log(e, 'quit')
    end

    def update_settings(changes)
      was = Settings['recording']
      session.flush if session
      Settings.update(changes)
      @sessions.each_value(&:resume) if Settings['recording'] && !was
    end

    def reset_settings
      update_settings(Settings.defaults.reject { |k, _| k == 'storage_dir' })
    end

    def step(by)
      return unless session
      result = session.step(by)
      Sketchup.status_text = Branchline.t(result[:message]) if result[:message]
    end

    def star
      node = session && session.store.head_node
      return unless node
      session.store.update_node(node['id'], 'star' => !node['star'])
      @panel.send_changes
    end

    def toggle_recording
      update_settings('recording' => !Settings['recording'])
      @panel.send_settings
      @panel.send_changes
    end
  end

  class << self
    attr_accessor :app

    def log(problem, where = nil)
      text = problem.is_a?(Exception) ? "#{problem.class}: #{problem.message}\n  #{(problem.backtrace || []).first(5).join("\n  ")}" : problem
      puts "[Branchline] #{where && "#{where}: "}#{text}"
      nil
    end

    def toast(text, tone = 'info')
      app && app.panel.visible? ? app.panel.push('toast', 'text' => text, 'tone' => tone) : Sketchup.status_text = t(text)
    end

    def icon(name)
      File.join(__dir__, 'icons', "#{name}.#{Sketchup.platform == :platform_win ? 'svg' : 'png'}")
    end

    def command(title, icon_name, tip, &action)
      title = t(title)
      cmd = UI::Command.new(title, &action)
      cmd.small_icon = cmd.large_icon = icon(icon_name)
      cmd.tooltip = title
      cmd.status_bar_text = t(tip)
      cmd
    end

    def start
      if Sketchup.version.to_i < 22
        UI.messagebox(t('Branchline needs SketchUp 2022 or newer.'))
        return
      end
      self.app = App.new
      open = command('Branchline History', 'panel', 'Show the visual history of this model') { app.panel.visible? ? app.panel.close : app.panel.show }
      open.set_validation_proc { app.panel.visible? ? MF_CHECKED : MF_UNCHECKED }
      back = command('Previous Step', 'back', 'Go one step back on this branch') { app.step(-1) }
      ahead = command('Next Step', 'ahead', 'Go one step forward on this branch') { app.step(1) }
      star = command('Star Current Step', 'star', 'Mark this step so it is easy to find and never pruned') { app.star }
      record = command('Record Actions', 'record', 'Turn recording on or off') { app.toggle_recording }
      record.set_validation_proc { Settings['recording'] ? MF_CHECKED : MF_UNCHECKED }

      menu = UI.menu('Extensions').add_submenu('Branchline')
      menu.add_item(open)
      menu.add_separator
      [back, ahead, star].each { |c| menu.add_item(c) }
      menu.add_separator
      menu.add_item(record)

      bar = UI::Toolbar.new('Branchline')
      [open, back, ahead, star].each { |c| bar.add_item(c) }
      bar.restore
    end
  end

  unless file_loaded?(__FILE__)
    file_loaded(__FILE__)
    start
  end
end
