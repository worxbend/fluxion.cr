require "./fluxion"

# Before anything else: a command Fluxion starts in its own process group
# comes back through this executable, and must become that command without
# loading a profile or touching the terminal on the way.
Fluxion::Executor::ProcessGroup.exec_if_requested(ARGV)
Fluxion::Executor::ProcessGroup.enabled = true

# Before the profile is loaded: its `when` guards ask whether a command
# exists, and a tool an earlier run installed into ~/.cargo/bin is there
# whether or not this terminal has logged in again since.
Fluxion::Executor::RunEnvironment.refresh

exit Fluxion::CLI::App.new.run(ARGV).value
