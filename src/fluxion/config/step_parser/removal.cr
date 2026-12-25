module Fluxion::Config
  module StepParser
    PACKAGE_STATES = %w[present absent]

    # Whether a package step's `state` asks for its list to be removed.
    #
    # `present` is the default and may be written out. Pre-install actions
    # have nothing to precede when nothing is installed, so combining them
    # with `absent` is refused rather than ignored.
    def removal?(context : Context, spec : Node) : Bool
      node = spec["state"]
      state = context.optional_string(node).try(&.strip.downcase)
      return false if state.nil? || state == "present"

      unless state == "absent"
        context.error(node.path, "unsupported state '#{state}'", "one of #{PACKAGE_STATES.join(", ")}")
        return false
      end
      if spec["actions"].present?
        context.error(spec["actions"].path, "cannot be combined with state: absent",
          "actions run before an installation; put them in a step that installs")
      end
      true
    end

    def package_removal(context : Context, spec : Node, manager : PackageManager, packages : Array(String),
                        name : String, description : String?, probe : String?) : Step
      PackageRemovalStep.new(
        name, manager, packages,
        description: description,
        continue_on_error: context.bool(spec["continueOnError"], true),
        probe_command: probe,
      )
    end
  end

  # A package one selected step installs and another removes can never
  # converge: every apply would install it and remove it again. Steps a
  # `when` leaves out on this host are not compared, which is what lets a
  # profile install a package on one machine and remove it on another.
  module RemovalConflicts
    extend self

    def check(context : Context, phases : Array(Phase)) : Nil
      steps = phases.flat_map(&.steps)
      installed = installers(steps)

      steps.each do |step|
        next unless step.is_a?(PackageRemovalStep)
        step.packages.each do |package|
          installer = installed[{family(step.package_manager), package}]?
          next unless installer
          context.error("spec.phases", "step '#{step.name}' removes #{package}, which step '#{installer}' installs",
            "a package is either present or absent; guard one of the steps with when")
        end
      end
    end

    private def installers(steps : Array(Step)) : Hash({PackageManager, String}, String)
      found = {} of {PackageManager, String} => String
      steps.each do |step|
        case step
        when PackagesStep then step.packages.each { |package| found[{family(step.package_manager), package}] = step.name }
        when FlatpakStep  then step.app_ids.each { |app| found[{PackageManager::Flatpak, app}] = step.name }
        end
      end
      found
    end

    # pacman, paru and yay install into the one package database.
    private def family(manager : PackageManager) : PackageManager
      manager.aur? ? PackageManager::Pacman : manager
    end
  end
end
