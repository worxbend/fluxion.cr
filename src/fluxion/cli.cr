require "json"
require "option_parser"
require "levenshtein"

# Every layer this one actually uses. The list doubles as this file's statement
# of what `cli` depends on, so an omission makes the dependency graph read as
# smaller than it is — `version`, `registry` and `state` were all reached
# through another file's requires rather than declared here.
require "./version"
require "./core"
require "./host"
require "./paths"
require "./config"
require "./state"
require "./executor"
require "./registry"
require "./spinners"
require "./tui"
require "./cli/style"
require "./cli/exit_code"
require "./cli/deps"
require "./cli/profile_locator"
require "./cli/command"
require "./cli/group_command"
require "./cli/spinner"
require "./cli/run_record"
require "./cli/run_log"
require "./cli/run_json"
require "./cli/kind_reference"
require "./cli/reporter"
require "./cli/run_observation"
require "./cli/commands/validate"
require "./cli/commands/plan"
require "./cli/commands/apply"
require "./cli/commands/status"
require "./cli/commands/doctor_checks"
require "./cli/commands/doctor"
require "./cli/commands/facts"
require "./cli/commands/render"
require "./cli/commands/state"
require "./cli/commands/report"
require "./cli/commands/tools"
require "./cli/commands/pin"
require "./cli/commands/generate"
require "./cli/commands/snapshot"
require "./cli/commands/import"
require "./cli/commands/registry"
require "./cli/commands/registry/sources"
require "./cli/commands/registry/catalogue"
require "./cli/commands/registry/configurations"
require "./cli/commands/registry/init"
require "./cli/commands/spinners"
require "./cli/completion/tree"
require "./cli/completion/scripts"
require "./cli/commands/completion"
require "./cli/app"

# The command-line interface.
#
# Commands own their own option parsing and rendering; everything below this
# layer is unaware that a terminal exists.
module Fluxion::CLI
end
