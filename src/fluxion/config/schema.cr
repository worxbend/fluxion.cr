module Fluxion::Config
  # Every mapping a `WorkstationProfile` may contain, top down.
  #
  # Two mappings are not reachable by nesting and are looked up by the code
  # that parses them: a `when` block (`WHEN`, recursive through `oneOf`) and a
  # step's `spec` (`step_spec`, chosen by the step's `kind`).
  module Schema
    extend self

    private def text
      Field.new(Shape::Text)
    end

    private def flag
      Field.new(Shape::Flag)
    end

    private def number
      Field.new(Shape::Number)
    end

    private def text_list
      Field.new(Shape::TextList)
    end

    private def text_map
      Field.new(Shape::TextMap)
    end

    private def free(fields : Fields? = nil)
      Field.new(Shape::Free, fields)
    end

    private def object(fields : Fields)
      Field.new(Shape::Object, fields)
    end

    private def items(fields : Fields? = nil)
      Field.new(Shape::Items, fields)
    end

    private def entries(fields : Fields? = nil)
      Field.new(Shape::Entries, fields)
    end

    # -- envelope -----------------------------------------------------------

    METADATA = Fields.new("metadata", {
      "name"   => text,
      "labels" => text_map,
    })

    TARGET_OS = Fields.new("spec.target.os", {
      "distribution" => text,
      "codename"     => text,
      "release"      => text,
    }, aliases: {"version" => "release"})

    TARGET = Fields.new("spec.target", {"os" => object(TARGET_OS)})

    POLICY = Fields.new("spec.policy", {
      "dryRun"          => flag,
      "continueOnError" => flag,
      "requireSudo"     => flag,
      "statePath"       => text,
    })

    EXECUTION = Fields.new("execution", {"continueOnError" => flag})

    RESTART_POLICY = Fields.new("restartPolicy", {
      "type"    => text,
      "message" => text,
      "shell"   => text,
    })

    # `when` and `spec` are `Free` here because their fields depend on context;
    # see the module comment.
    STEP = Fields.new("step", {
      "name"        => text,
      "description" => text,
      "kind"        => text,
      "enabled"     => flag,
      "when"        => free,
      "execution"   => object(EXECUTION),
      "spec"        => free,
    })

    PHASE = Fields.new("phase", {
      "name"          => text,
      "description"   => text,
      "enabled"       => flag,
      "when"          => free,
      "dependsOn"     => text_list,
      "restartPolicy" => object(RESTART_POLICY),
      "execution"     => object(EXECUTION),
      "steps"         => items(STEP),
    })

    SOURCE_ENTRY = Fields.new("source entry", {
      "name" => text,
      "kind" => text,
      "spec" => free,
    })

    # Derived from the section table so a new section cannot be parsed and
    # rejected at the same time.
    SOURCES = Fields.new("spec.sources",
      Manifest::SOURCE_SECTIONS.keys.to_h { |section| {section, items(SOURCE_ENTRY)} })

    SPEC = Fields.new("spec", {
      "target"  => object(TARGET),
      "policy"  => object(POLICY),
      "vars"    => text_map,
      "sources" => object(SOURCES),
      "phases"  => items(PHASE),
    })

    PROFILE = Fields.new("profile", {
      "apiVersion" => text,
      "kind"       => text,
      "metadata"   => object(METADATA),
      "spec"       => object(SPEC),
    })

    # -- what a profile may be written as -----------------------------------

    # Everything above describes the document the parser reads. A file may
    # also use the forms `Sugar` and `Composer` resolve before that: they are
    # declared here so the published JSON Schema accepts what Fluxion accepts.

    INCLUDE = Fields.new("include", {"path" => text, "optional" => flag})

    AUTHORED_SPEC = SPEC.with("spec", {
      "steps"   => items(STEP),
      "include" => items(INCLUDE),
    })

    # An overlay's spec is merged into the profile's, so it takes the same
    # fields, plus the guard that decides whether it is merged at all.
    OVERLAY_SPEC = Fields.new("overlay spec", SPEC.fields.merge({
      "steps" => items(STEP),
      "when"  => free,
    }))

    # Held to the header only: what the overlay puts under `spec` is checked
    # as part of the profile it is merged into, where a mistake is reported
    # once and against the kind of the step it lands in.
    OVERLAY = Fields.new("overlay", {
      "apiVersion" => text,
      "kind"       => text,
      "metadata"   => object(METADATA),
      "spec"       => free,
    })

    # -- when ---------------------------------------------------------------

    # The object form of one matcher: `distribution: {oneOf: [arch, fedora]}`.
    MATCHER = Fields.new("matcher", {
      "oneOf"  => text_list,
      "equals" => text_list,
      "value"  => text_list,
    })

    WHEN = Fields.new("when", {
      "os"             => free(MATCHER),
      "distribution"   => free(MATCHER),
      "version"        => free(MATCHER),
      "codename"       => free(MATCHER),
      "architecture"   => free(MATCHER),
      "hostname"       => free(MATCHER),
      "gpu"            => free(MATCHER),
      "chassis"        => free(MATCHER),
      "virtualization" => free(MATCHER),
      "env"            => free,
      "commands"       => text_list,
      "commandExists"  => text_list,
      # Each branch is itself a `when`; `ConditionParser` recurses into it.
      "oneOf" => items,
    }, aliases: {
      "osFamily"      => "os",
      "distributions" => "distribution",
      "architectures" => "architecture",
    })

    # -- step specs ---------------------------------------------------------

    # Read from every step's spec by `Manifest`, whatever the kind.
    COMMON = Fields.new("spec", {
      "probeCommand"    => text,
      "continueOnError" => flag,
    })

    CHECKSUM = Fields.new("checksum", {"algorithm" => text, "value" => text})

    PACKAGE_ACTION = Fields.new("action", {"action" => text, "args" => text_list})
    PACKAGE_ENTRY  = Fields.new("package", {"name" => text})

    PACKAGES = COMMON.with("packages spec", {
      "packages" => items(PACKAGE_ENTRY),
      "actions"  => items(PACKAGE_ACTION),
      "timeout"  => text,
    })

    # `state: absent` is declared removal. Only the managers Fluxion can ask
    # "is it installed" and tell to remove take it; see `PackageRemovalStep`.
    REMOVABLE_PACKAGES = PACKAGES.with("packages spec", {"state" => text})

    AUR_PACKAGES = REMOVABLE_PACKAGES.with("aur-packages spec", {"packageManager" => text})

    FLATPAK_PACKAGES = COMMON.with("flatpak-packages spec", {
      "apps"    => text_list,
      "remote"  => text,
      "scope"   => text,
      "timeout" => text,
      "state"   => text,
    }, aliases: {"appIds" => "apps"})

    AUR_HELPER = COMMON.with("aur-helper spec", {
      "helper"  => text,
      "package" => text,
      "commit"  => text,
      "timeout" => text,
    })

    SDKMAN_PACKAGES = COMMON.with("sdkman-packages spec", {
      "packages" => items(Fields.new("candidate", {"candidate" => text, "version" => text})),
    })

    TOOL_PACKAGES = COMMON.with("tool-packages spec", {
      "backend"  => text,
      "packages" => items(Fields.new("package", {"name" => text, "version" => text})),
    })

    ENV_VALUE = Fields.new("env value", {"value" => text, "sensitive" => flag})

    # The options a `commands` item and a `shell-scripts` item share.
    SHELL_ITEM = Fields.new("item", {
      "name"             => text,
      "when"             => free,
      "workingDir"       => text,
      "env"              => entries(ENV_VALUE),
      "sudo"             => flag,
      "allowedExitCodes" => items,
      "creates"          => text,
      "unless"           => text,
      "confirm"          => free,
      "timeoutSeconds"   => number,
      "timeout"          => text,
      "shell"            => text,
      "args"             => text_list,
    }, aliases: {"cwd" => "workingDir"})

    SCRIPT_ITEM = SHELL_ITEM.with("script", {
      "script"  => text,
      "url"     => text,
      "content" => text,
      "sha256"  => text,
    })

    COMMAND_ITEM = SHELL_ITEM.with("command", {
      "run"          => free,
      "shellCommand" => text,
      "argv"         => text_list,
      "command"      => text,
    })

    # What a step leaves in the environment of the steps after it; see
    # `Executor::RunEnvironment`.
    EXPORTS = Fields.new("exports", {
      "path"   => text_list,
      "env"    => entries(ENV_VALUE),
      "source" => text_list,
    })

    # A step with one script may declare it on the spec itself, so the spec
    # takes every item field as well as its own.
    SHELL_SCRIPTS = SCRIPT_ITEM.with("shell-scripts spec", COMMON.fields.merge({
      "scripts" => items(SCRIPT_ITEM),
      "exports" => object(EXPORTS),
    }))

    COMMANDS = COMMON.with("commands spec", {
      "shell"      => text,
      "workingDir" => text,
      "commands"   => items(COMMAND_ITEM),
      "exports"    => object(EXPORTS),
    })

    FILE_WRITE = Fields.new("file", {
      "name"        => text,
      "when"        => free,
      "destination" => text,
      "content"     => text,
      "source"      => text,
      "owner"       => text,
      "group"       => text,
      "mode"        => text,
      "backup"      => flag,
    })

    FILE_WRITES = COMMON.with("file-writes spec", {"files" => items(FILE_WRITE)},
      aliases: {"writes" => "files"})

    # `config` is `Free` so an inline object reaches the parser, which has a
    # better message for it than "must be a string".
    INSTALLER_CONFIG = COMMON.with("spec", {
      "config"           => free,
      "installerVersion" => text,
    }, aliases: {"configPath" => "config"})

    # Several dotbot configs, applied in order; instead of `config`.
    DOTFILES = INSTALLER_CONFIG.with("dotfiles-apply spec", {"configs" => text_list})

    BINSTALLER = INSTALLER_CONFIG.with("binstaller-profile spec", {
      "locked"   => flag,
      "lockFile" => text,
      "only"     => text_list,
      "skip"     => text_list,
    })

    USER_GROUPS = COMMON.with("user-groups spec", {
      "groups"            => free,
      "user"              => text,
      "createMissing"     => flag,
      "logoutCheckpoint"  => flag,
      "checkpointMessage" => text,
    })

    GIT_CONFIG = COMMON.with("git-config spec", {"entries" => text_map, "scope" => text})

    GIT_REPO = COMMON.with("git-repo spec", {
      "repos" => items(Fields.new("repo", {
        "url"        => text,
        "dest"       => text,
        "ref"        => text,
        "update"     => text,
        "depth"      => number,
        "submodules" => flag,
      }, aliases: {"destination" => "dest"})),
    })

    SYSTEMD_UNIT = COMMON.with("systemd-unit spec", {
      "scope" => text,
      "units" => items(Fields.new("unit", {
        "name"    => text,
        "state"   => text,
        "enabled" => flag,
        "mask"    => flag,
      }, aliases: {"masked" => "mask"})),
    })

    SYSTEM_SETTING = COMMON.with("system-setting spec", {
      "localRtc" => flag,
      "ntp"      => flag,
      "timezone" => text,
      "hostname" => text,
      "locale"   => text_map,
    })

    SYSTEM_UPDATE = COMMON.with("system-update spec", {
      "packageManager" => text,
      "distUpgrade"    => flag,
      "refreshOnly"    => flag,
      "timeout"        => text,
    })

    GPG_KEY = COMMON.with("gpg-key spec", {
      "keys" => items(Fields.new("key", {"url" => text, "fingerprint" => text, "keyring" => text})),
    })

    TOOLCHAIN = COMMON.with("toolchain spec", {
      "kind"                 => text,
      "installScriptUrl"     => text,
      "sha256"               => text,
      "installArgs"          => text_list,
      "postInstallEnvSource" => text,
      "shell"                => text,
      "env"                  => entries(ENV_VALUE),
      "creates"              => text,
      "exports"              => object(EXPORTS),
      "timeout"              => text,
    }, aliases: {"installScript" => "installScriptUrl"})

    # A plugin or theme cloned into oh-my-zsh's custom directory.
    OH_MY_ZSH_ADDON = Fields.new("addon", {
      "url"  => text,
      "ref"  => text,
      "name" => text,
    }, aliases: {"repo" => "url", "revision" => "ref"})

    OH_MY_ZSH = COMMON.with("oh-my-zsh spec", {
      "revision"   => text,
      "sha256"     => text,
      "installDir" => text,
      "keepZshrc"  => flag,
      "customDir"  => text,
      "plugins"    => items(OH_MY_ZSH_ADDON),
      "themes"     => items(OH_MY_ZSH_ADDON),
    })

    DEFAULT_SHELL = COMMON.with("default-shell spec", {"shell" => text}, aliases: {"shellPath" => "shell"})

    APT_REPOSITORY = COMMON.with("apt-repository spec", {
      "source"        => text,
      "sourceList"    => text,
      "signingKeyUrl" => text,
      "keyring"       => text,
      "checksum"      => object(CHECKSUM),
    })

    RPM_REPOSITORY = COMMON.with("rpm-repository spec", {
      "id"        => text,
      "baseUrl"   => text,
      "repoFile"  => text,
      "enabled"   => flag,
      "gpgCheck"  => flag,
      "gpgKeyUrl" => text,
      "checksum"  => object(CHECKSUM),
    })

    ZYPPER_REPOSITORY = RPM_REPOSITORY.with("zypper-repository spec", {"autoRefresh" => flag})

    PACMAN_REPOSITORY = COMMON.with("pacman-repository spec", {
      "repository" => text,
      "server"     => text,
      "config"     => text,
      "include"    => text,
      "enabled"    => flag,
      "sigLevel"   => text,
      "signingKey" => object(Fields.new("signingKey", {
        "fingerprint" => text,
        "url"         => text,
        "keyserver"   => text,
      })),
    })

    FLATPAK_REMOTE = COMMON.with("flatpak-remote spec", {
      "remote"   => text,
      "url"      => text,
      "scope"    => text,
      "system"   => flag,
      "checksum" => object(CHECKSUM),
    })

    INTERRUPT = COMMON.with("interrupt spec", {
      "message"      => text,
      "resumeFrom"   => text,
      "exitCode"     => number,
      "instructions" => text_list,
    })

    SHELL_RELOAD = COMMON.with("shell-reload spec", {"shell" => text})

    ASSERT = COMMON.with("assert spec", {
      "command"    => text,
      "message"    => text,
      "shell"      => text,
      "workingDir" => text,
    })

    MANUAL = COMMON.with("manual spec", {"message" => text})

    # Keyed by step kind id. `spec/config/schema_spec.cr` holds this to
    # `PlanKinds::ALL`, so a new kind cannot ship without its fields.
    STEP_SPECS = {
      "apt-packages"       => PACKAGES,
      "dnf-packages"       => PACKAGES,
      "pacman-packages"    => REMOVABLE_PACKAGES,
      "zypper-packages"    => PACKAGES,
      "cargo-packages"     => PACKAGES,
      "aur-packages"       => AUR_PACKAGES,
      "aur-helper"         => AUR_HELPER,
      "sdkman-packages"    => SDKMAN_PACKAGES,
      "flatpak-packages"   => FLATPAK_PACKAGES,
      "shell-scripts"      => SHELL_SCRIPTS,
      "commands"           => COMMANDS,
      "file-writes"        => FILE_WRITES,
      "nerd-fonts"         => INSTALLER_CONFIG,
      "dotfiles-apply"     => DOTFILES,
      "binstaller-profile" => BINSTALLER,
      "user-groups"        => USER_GROUPS,
      "git-config"         => GIT_CONFIG,
      "git-repo"           => GIT_REPO,
      "systemd-unit"       => SYSTEMD_UNIT,
      "system-setting"     => SYSTEM_SETTING,
      "system-update"      => SYSTEM_UPDATE,
      "gpg-key"            => GPG_KEY,
      "tool-packages"      => TOOL_PACKAGES,
      "toolchain"          => TOOLCHAIN,
      "oh-my-zsh"          => OH_MY_ZSH,
      "default-shell"      => DEFAULT_SHELL,
      "apt-repository"     => APT_REPOSITORY,
      "rpm-repository"     => RPM_REPOSITORY,
      "zypper-repository"  => ZYPPER_REPOSITORY,
      "pacman-repository"  => PACMAN_REPOSITORY,
      "flatpak-remote"     => FLATPAK_REMOTE,
      "interrupt"          => INTERRUPT,
      "shell-reload"       => SHELL_RELOAD,
      "assert"             => ASSERT,
      "manual"             => MANUAL,
    }

    # The fields of a step's `spec`, by the step's `kind` id.
    def step_spec(kind : String) : Fields?
      STEP_SPECS[kind]?
    end
  end
end
