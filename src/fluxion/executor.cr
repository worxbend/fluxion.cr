require "./core"
require "./host"
require "./paths"
require "./state"
require "./executor/redaction"
require "./executor/command"
require "./executor/sudo_session"
require "./executor/download"
require "./executor/archive"
require "./executor/installer"
require "./executor/process_tree"
require "./executor/process_stopper"
require "./executor/process_group"
require "./executor/run_environment"
require "./executor/file_writer"
require "./executor/shell_runner"
require "./executor/lock_wait"
require "./executor/systemd_manager"
require "./executor/pacman_conf"
require "./executor/pacman_upgrade"
require "./executor/pacman_install_reason"
require "./executor/probe"
require "./executor/probes/*"
require "./executor/probe_sweep"
require "./executor/step_executor"
# downloads.cr first: it defines `DownloadSupport`, which the shell and
# repository executors include.
require "./executor/executors/downloads"
require "./executor/executors/installers"
require "./executor/executors/packages"
require "./executor/executors/package_removal"
require "./executor/executors/aur"
require "./executor/executors/system"
require "./executor/executors/shell"
require "./executor/executors/repositories"
require "./executor/executors/pacman_repository"
require "./executor/executors/tools"
require "./executor/root_requirement"
require "./executor/pins"
require "./executor/run_options"
require "./executor/orchestrator"
require "./executor/step_batch"
require "./executor/source_setups"
require "./executor/orchestrator_recorder"

# Runs the work a profile describes.
#
# Everything that touches the outside world lives here: processes, the
# filesystem, the network, and the trust checks that guard them. The layers
# above hand it a validated `Profile` and receive `ExecutionEvent`s back.
module Fluxion::Executor
end
