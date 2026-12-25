module Fluxion::Config
  # `aur-helper`.
  module StepParser
    # A package base in the AUR: what its git URL is built from, so nothing
    # that could change the URL's shape is let through.
    AUR_PACKAGE_NAME = /\A[a-z0-9@_+][a-z0-9@._+-]*\z/

    private def aur_helper_step(context : Context, node : Node, name : String, description : String?, probe : String?) : Step?
      helper = aur_helper_choice(context, node["helper"])
      package = context.optional_string(node["package"])
      if package && !package.matches?(AUR_PACKAGE_NAME)
        context.error(node["package"].path, "is not an AUR package name: #{package}",
          "for example #{helper ? AurHelperStep.default_package(helper) : "paru-bin"}")
      end

      commit = context.optional_string(node["commit"])
      if commit && !GitRepo.commit?(commit)
        context.error(node["commit"].path, "must be an exact 40-hex commit of the AUR package's repository")
      end
      return unless helper

      AurHelperStep.new(
        name, helper, package, commit,
        timeout: context.duration(node["timeout"], AurHelperStep::DEFAULT_TIMEOUT),
        description: description,
        continue_on_error: context.bool(node["continueOnError"], false),
        probe_command: probe,
      )
    end

    # paru when the profile does not say: it is the one CachyOS packages and
    # the one the rest of the documentation uses.
    private def aur_helper_choice(context : Context, node : Node) : PackageManager?
      raw = context.optional_string(node)
      return PackageManager::Paru unless raw

      manager = PackageManager.from_config?(raw)
      return manager if manager && manager.aur?

      context.error(node.path, "unsupported AUR helper '#{raw.strip}'", "expected paru or yay")
      nil
    end
  end
end
