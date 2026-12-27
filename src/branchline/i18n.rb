require 'json'

module Branchline
  # English text is the key; other languages come from i18n/<language>.json, which the panel uses too.
  # Steps and branches are stored in English and translated when shown, so a history can be read in
  # either language. Names the user typed are never translated.
  module I18n
    LANGUAGES = %w[en uk].freeze

    module_function

    def language
      choice = Settings['language']
      choice == 'auto' ? system_language : choice
    end

    def strings
      lang = language
      return {} if lang == 'en'
      @tables ||= {}
      @tables[lang] ||= JSON.parse(File.read(File.join(__dir__, 'i18n', "#{lang}.json"), encoding: 'UTF-8'))
    rescue StandardError => e
      Branchline.log(e, 'language file')
      {}
    end

    def t(text, values = {})
      out = strings.fetch(text.to_s, text.to_s)
      values.empty? ? out : out.gsub(/\{(\w+)\}/) { values.fetch(Regexp.last_match(1).to_sym, '').to_s }
    end

    def step(node)
      label = node['label'].to_s
      return label if node['named']
      return t('step:Paint {name}', name: label[6..-1]) if label.start_with?('Paint ') && strings.key?('step:Paint {name}')
      strings.fetch("step:#{label}", label)
    end

    # SketchUp itself is not available in Ukrainian, so ask Windows first.
    def system_language
      @system_language ||= begin
        found = windows_languages.first || Sketchup.get_locale.to_s
        found.downcase.start_with?('uk') ? 'uk' : 'en'
      end
    end

    def windows_languages
      return [] unless Sketchup.platform == :platform_win
      require 'win32/registry'
      [['Control Panel\Desktop', 'PreferredUILanguages'], ['Control Panel\International', 'LocaleName']].map do |path, name|
        begin
          Win32::Registry::HKEY_CURRENT_USER.open(path) { |key| [key[name]].flatten.first }
        rescue StandardError
          nil
        end
      end.compact
    rescue LoadError, StandardError
      []
    end
  end

  def self.t(text, values = {})
    I18n.t(text, values)
  end
end
