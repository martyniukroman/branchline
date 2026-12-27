require 'json'

module Branchline
  # Typed, validated preferences. Stored as one JSON string in SketchUp's own preferences.
  module Settings
    SECTION = 'Branchline'.freeze
    # key => [default, validator]; a validator is a Range (clamped), an Array (allowed values) or :bool / :string
    SCHEMA = {
      'recording'         => [true, :bool],
      'record_context'    => [true, :bool],
      'record_invisible'  => [true, :bool],
      'on_diverge'        => ['branch', %w[branch discard]],
      'snapshot_every'    => [1, 1..25],
      'snapshot_delay'    => [0.0, 0.0..10.0],
      'deep_scan_limit'   => [50_000, 0..1_000_000],
      'thumbnails'        => [true, :bool],
      'thumbnail_width'   => [480, [320, 480, 720]],
      'prefer_undo'       => [true, :bool],
      'restore_camera'    => [false, :bool],
      'confirm_restore'   => [false, :bool],
      'max_mb'            => [2048, 100..200_000],
      'max_nodes'         => [3000, 50..50_000],
      'keep_unsaved_days' => [14, 1..365],
      'storage_dir'       => ['', :string],
      'language'          => ['auto', %w[auto en uk]],
      'theme'             => ['auto', %w[auto light dark]],
      'density'           => ['comfortable', %w[comfortable compact]],
      'click_action'      => ['details', %w[details go]],
      'time_format'       => ['relative', %w[relative clock]],
      'open_on_start'     => [false, :bool]
    }.freeze

    def self.defaults
      SCHEMA.each_with_object({}) { |(k, v), h| h[k] = v[0] }
    end

    def self.all
      @all ||= load
    end

    def self.[](key)
      all.fetch(key)
    end

    # Unknown keys are ignored and bad values fall back, so a corrupt preference never breaks startup.
    def self.update(changes)
      changes.each { |k, v| all[k] = coerce(k, v) if SCHEMA.key?(k) }
      save
      all
    end

    def self.reset
      keep = all['storage_dir']
      @all = defaults.merge('storage_dir' => keep)
      save
      all
    end

    def self.coerce(key, value)
      default, rule = SCHEMA.fetch(key)
      case rule
      when :bool   then [true, false].include?(value) ? value : default
      when :string then value.to_s
      when Array   then rule.include?(value) ? value : default
      when Range
        return default unless value.is_a?(Numeric) && value.to_f.finite?
        value = default.is_a?(Float) ? value.to_f : value.round
        [[value, rule.begin].max, rule.end].min
      end
    end

    def self.load
      raw = Sketchup.read_default(SECTION, 'settings', '{}')
      # Hex keeps quotes and backslashes away from SketchUp's preference escaping.
      data = raw =~ /\A(?:[0-9a-f]{2})+\z/ ? JSON.parse([raw].pack('H*').force_encoding('UTF-8')) : {}
      defaults.each_with_object({}) { |(k, d), h| h[k] = data.key?(k) ? coerce(k, data[k]) : d }
    rescue StandardError
      defaults
    end

    def self.save
      Sketchup.write_default(SECTION, 'settings', JSON.generate(all).unpack('H*').first)
    end
    private_class_method :load, :save
  end
end
