require "../crytui"
require "./core"
require "./host"
require "./executor"
require "./spinners"
require "./state"
require "./tui/anim"
require "./tui/palette"
require "./tui/theme"
require "./tui/keymap"
require "./tui/tree_navigation"
require "./tui/chrome"
require "./tui/resume"
require "./tui/selection"
require "./tui/selector_screen"
require "./tui/run_tree"
require "./tui/execution_screen"
require "./tui/app"
require "./tui/spinner_gallery"

# The terminal UI.
#
# Built on the vendored CryTUI: an immutable cell buffer diffed against the
# previous frame, so only what changed is written. Nothing below this layer
# knows a terminal exists.
module Fluxion::TUI
end
