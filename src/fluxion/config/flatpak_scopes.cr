module Fluxion::Config
  # A cross-step check: a `flatpak-packages` step can only install from a
  # remote that exists in its own installation.
  #
  # A remote added system-wide is not visible to `flatpak install --user`, and
  # the other way round, so a profile that adds `flathub` in one scope and
  # installs from it in the other fails at the first application with "remote
  # not found". It is a warning rather than an error because the remote may
  # already be on the machine, set up by something other than this profile.
  module FlatpakScopes
    extend self

    def report(context : Context, steps : Array(Step)) : Nil
      declared = Hash(String, Set(FlatpakScope)).new { |hash, remote| hash[remote] = Set(FlatpakScope).new }
      steps.each do |step|
        declared[step.remote] << step.scope if step.is_a?(FlatpakRemoteStep)
      end

      steps.each do |step|
        next unless step.is_a?(FlatpakStep)
        scopes = declared[step.remote]?
        next if scopes.nil? || scopes.includes?(step.scope)

        context.warning("step #{step.name}",
          "installs #{phrase(step.scope)} from remote '#{step.remote}', " \
          "which this profile adds #{phrase(scopes.first)} only",
          "give the flatpak-remote and the flatpak-packages step the same scope")
      end
    end

    private def phrase(scope : FlatpakScope) : String
      scope.system? ? "system-wide" : "for the user"
    end
  end
end
