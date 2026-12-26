module Fluxion::Executor
  # Why pacman thinks a package is on the machine.
  #
  # pacman records it for every package: asked for by name, or pulled in as
  # a dependency. The second kind is an orphan as soon as nothing needs it,
  # and `pacman -Rns` — which is what `state: absent` runs, and what people
  # clean up with — removes orphans. A package the profile declares that
  # happened to arrive as a dependency was "installed" to the probe, was left
  # as it was, and went away with the first package that depended on it.
  #
  # `pacman -S --needed` does not change the reason of a package that is
  # already there, with or without `--asexplicit`; `pacman -D` does.
  #
  # Read from the local database rather than asked of pacman: the probe asks
  # about every package of a profile, and this costs no process. A database
  # that is somewhere else (`DBPath`) answers "no" — nothing is reported and
  # nothing is marked, which is what happened before this existed.
  module PacmanInstallReason
    extend self

    LOCAL_DATABASE = "/var/lib/pacman/local"

    # `%REASON%` and, on the next line, 1 for a dependency. An explicitly
    # installed package has 0 or no such field.
    DEPENDENCY = /^%REASON%\n1$/m

    # Whether a package of exactly this name is installed as a dependency.
    # A name another package only provides is nobody's entry, and is not.
    def dependency?(name : String, database : String = LOCAL_DATABASE) : Bool
      return false if name.empty? || name.includes?('/') || !Dir.exists?(database)

      Dir.each_child(database) do |entry|
        next unless entry.starts_with?(name) && package_of(entry) == name
        return File.read(File.join(database, entry, "desc")).matches?(DEPENDENCY)
      end
      false
    rescue File::Error
      false
    end

    def mark_argv(name : String) : Array(String)
      ["sudo", "pacman", "-D", "--asexplicit", name]
    end

    # An entry is `name-version-release`, and neither a version nor a release
    # can contain a hyphen, so the name is what is left without the last two.
    private def package_of(entry : String) : String?
      entry.rpartition('-')[0].rpartition('-')[0].presence
    end
  end
end
