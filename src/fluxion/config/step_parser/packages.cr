module Fluxion::Config
  # The package kinds: tool packages and system updates, with the checks on
  # package names that other parsers share.
  module StepParser
    # -- package kinds ------------------------------------------------------

    private def package_actions(context : Context, node : Node, manager : PackageManager) : Array(PackageAction)
      return [] of PackageAction unless node.present?

      node.items.map do |entry|
        action_name, args = if entry.scalar?
                              {entry.string? || "", [] of String}
                            else
                              {context.require_string(entry["action"], "action"), entry["args"].string_list}
                            end

        if action_name.empty?
          context.error(entry.path, "action must not be blank")
        elsif !PackageAction.supported?(manager, action_name)
          supported = PackageAction.supported_for(manager)
          hint = supported.empty? ? "#{manager} accepts no pre-install actions" : "expected one of #{supported.join(", ")}"
          context.error(entry.path, "unsupported action '#{action_name}' for #{manager}", hint)
        end

        PackageAction.new(action_name, args)
      end
    end

    private def tool_packages(context : Context, node : Node, name : String, description : String?, probe : String?) : Step?
      backend_node = node["backend"]
      backend = ToolBackend.from_config?(backend_node.string?)
      unless backend
        if raw = context.optional_string(backend_node)
          context.error(backend_node.path, "'#{raw.strip}' is not a supported backend",
            "expected one of #{ToolBackend.config_names.join(", ")}")
        else
          context.error(backend_node.path, "backend is required")
        end
        return
      end

      packages_node = node["packages"]
      packages = packages_node.items.map do |entry|
        if entry.scalar?
          split_versioned(entry.string? || "")
        else
          ToolPackage.new(
            context.require_string(entry["name"], "package name"),
            context.optional_string(entry["version"]),
          )
        end
      end

      if packages.empty?
        context.error(packages_node.path, "must contain at least one package")
      end
      # Same guard the system package kinds have always had. These names go
      # into argv positions too — `npm install -g <name>`, `cargo install
      # --locked <name>` — so a name reading as an option is an option.
      packages.each_with_index do |package, index|
        validate_package_name(context, "#{packages_node.path}[#{index}]", package.name)
      end
      report_duplicates(context, packages_node.path, packages.map(&.name), "package")

      ToolPackagesStep.new(
        name, backend, packages,
        description: description,
        continue_on_error: context.bool(node["continueOnError"], true),
        probe_command: probe,
      )
    end

    # Splits at the last `@` so a scoped npm name like `@scope/pkg@1.0` keeps
    # its leading marker and still pins correctly.
    private def split_versioned(raw : String) : ToolPackage
      at = raw.rindex('@')
      return ToolPackage.new(raw) if at.nil? || at == 0
      ToolPackage.new(raw[0, at], raw[(at + 1)..])
    end

    private def system_update(context : Context, node : Node, name : String, description : String?, probe : String?) : Step?
      manager_node = node["packageManager"]
      manager = PackageManager.from_config?(manager_node.string?)
      unless manager
        context.error(manager_node.path, "packageManager is required")
        return
      end
      unless manager.supports_system_update?
        context.error(manager_node.path, "does not support system-update: #{manager}",
          "use tool-packages or a flatpak step instead")
        return
      end

      dist_upgrade = context.bool(node["distUpgrade"], false)
      refresh_only = context.bool(node["refreshOnly"], false)
      if dist_upgrade && refresh_only
        context.error(node.path,
          "cannot be both distUpgrade and refreshOnly",
          "one asks for the largest possible upgrade and the other for none at all")
      end

      if refresh_only && (manager.pacman? || manager.aur?)
        context.error(node["refreshOnly"].path,
          "refreshOnly is not available with #{manager}: `pacman -Sy` alone sets up a partial upgrade",
          "every later `pacman -S` would install against databases newer than the system; " \
          "drop refreshOnly and the step refreshes and upgrades together")
      end

      SystemUpdateStep.new(
        name, manager,
        dist_upgrade: dist_upgrade,
        refresh_only: refresh_only,
        timeout: context.duration(node["timeout"], SystemUpdateStep::DEFAULT_TIMEOUT),
        description: description,
        continue_on_error: context.bool(node["continueOnError"], false),
        probe_command: probe,
      )
    end

    # -- helpers ------------------------------------------------------------

    UNSAFE_PACKAGE_CHARS = /[\s$;|&`><"'\\]/

    private def validate_package_name(context : Context, path : String, value : String) : Nil
      if value.strip.empty?
        context.error(path, "package name must not be blank")
      elsif value.starts_with?('-')
        context.error(path, "package name must not be interpreted as an option: #{value}")
      elsif value.matches?(UNSAFE_PACKAGE_CHARS)
        context.error(path, "package name contains unsafe shell characters: #{value}")
      end
    end

    private def report_duplicates(context : Context, path : String, values : Array(String), subject : String) : Nil
      seen = Set(String).new
      values.each do |value|
        # A duplicate is a warning, not an error: installing something twice is
        # wasteful rather than wrong, and refusing would block a profile that
        # merges two fragments.
        context.warning(path, "duplicate #{subject}: #{value}") unless seen.add?(value)
      end
    end
  end
end
