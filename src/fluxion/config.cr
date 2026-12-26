require "yaml"
require "./core"
require "./host"
require "./paths"
require "levenshtein"
require "./config/document"
require "./config/node"
require "./config/tree"
require "./config/sugar"
require "./config/origins"
require "./config/overlay"
require "./config/sources"
require "./config/composer"
require "./config/context"
require "./config/condition_parser"
require "./config/step_parser"
require "./config/step_parser/packages"
require "./config/step_parser/repositories"
require "./config/step_parser/binaries"
require "./config/step_parser/shell"
require "./config/step_parser/system"
require "./config/step_parser/aur"
require "./config/step_parser/manifest_entries"
require "./config/step_parser/removal"
require "./config/plan_kinds"
require "./config/interpolator"
require "./config/flatpak_scopes"
require "./config/manifest"
require "./config/fields"
require "./config/schema"
require "./config/field_check"
require "./config/json_schema"
require "./config/loader"

# Reads YAML profiles and maps them onto the domain model.
#
# One frontend: the `WorkstationProfile` manifest, whose `spec.phases` become
# the `Profile` phase DAG. Diagnostics are collected rather than raised so a
# profile with several mistakes takes one run to fix.
module Fluxion::Config
end
