require "spec"
require "../src/fluxion"
require "./support/profile_helpers"
require "./support/registry_helpers"
require "./support/cli_helpers"

# Specs describe hosts they are not running on, through a fake runner. Whether
# systemd is PID 1 is read from the real filesystem, though, so without this
# every systemd example would describe "a container" on CI and "a booted
# machine" on a developer's laptop. Booted is the default; the examples about
# a host with no manager say so themselves.
Spec.before_each { Fluxion::Executor::SystemdManager.assumed = true }
