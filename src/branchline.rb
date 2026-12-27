# Branchline - branching history for SketchUp. Extension loader.
require 'sketchup.rb'
require 'extensions.rb'

# SketchUp runs this file again when an update is installed, while the old plugin code keeps running
# until SketchUp restarts. So every run must register the extension, or the Extension Manager shows
# a row without a name; and VERSION must stay the version of the code that is really running.
module Branchline
  release = '1.1.2'
  VERSION = release.freeze unless const_defined?(:VERSION, false)

  extension = SketchupExtension.new('Branchline', File.join(File.dirname(__FILE__), 'branchline', 'main'))
  extension.version     = release
  extension.creator     = 'Branchline'
  extension.copyright   = '2026'
  extension.description = 'Records every action into a visual history you can branch, compare and return to.'
  Sketchup.register_extension(extension, true)
end
