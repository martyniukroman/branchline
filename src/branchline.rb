# Branchline - branching history for SketchUp. Extension loader.
require 'sketchup.rb'
require 'extensions.rb'

module Branchline
  VERSION = '1.0.0'.freeze
  unless defined?(@extension)
    @extension = SketchupExtension.new('Branchline', File.join(File.dirname(__FILE__), 'branchline', 'main'))
    @extension.version     = VERSION
    @extension.creator     = 'Branchline'
    @extension.copyright   = '2026'
    @extension.description = 'Records every action into a visual history you can branch, compare and return to.'
    Sketchup.register_extension(@extension, true)
  end
end
