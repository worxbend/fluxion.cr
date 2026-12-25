module Fluxion::Config
  # Where each part of a composed profile was written.
  #
  # The parser reads one merged, expanded document, so the path in a
  # diagnostic — `spec.phases[3].steps[5].spec.packages[1]` — names a place
  # that exists in no file once overlays have appended to it. This maps such a
  # path back to the document that contributed it and the path it had there.
  #
  # The base profile is never reordered by a merge, so its paths only need the
  # shorthand undone. What overlays contribute is recorded piece by piece as
  # it is merged in, and the longest recorded prefix of a path wins.
  class Origins
    # A document a profile was composed from. `label` is nil when it is the
    # only one, so a single-file profile reports the bare paths it always has.
    record Document, label : String?, expansion : Sugar::Expansion do
      def written(path : String) : String
        located = expansion.written_path(path)
        label.try { |name| "#{name}: #{located}" } || located
      end
    end

    private record Contribution, document : Document, path : String

    def initialize(@base : Document)
      @contributions = {} of String => Contribution
    end

    # Notes that the merged document's `merged` came from `path` of `document`.
    def record(merged : String, document : Document, path : String) : Nil
      @contributions[merged] = Contribution.new(document, path)
    end

    # `path`, a location in the merged document, as its author wrote it.
    def locate(path : String) : String
      prefix = longest_prefix(path)
      return @base.written(path) unless prefix

      contribution = @contributions[prefix]
      contribution.document.written(contribution.path + path[prefix.size..])
    end

    # The label of the document that contributed `path`, for `fluxion render`.
    def label_of(path : String) : String?
      longest_prefix(path).try { |prefix| @contributions[prefix].document.label } || @base.label
    end

    def locate(diagnostic : Diagnostic) : Diagnostic
      Diagnostic.new(diagnostic.severity, locate(diagnostic.path), diagnostic.message, diagnostic.hint, diagnostic.rule)
    end

    # A prefix has to end where a path segment ends: `spec.phases[1]` is not a
    # prefix of `spec.phases[10]`.
    private def longest_prefix(path : String) : String?
      @contributions.each_key
        .select { |candidate| path == candidate || path.starts_with?(candidate) && path[candidate.size].in?('.', '[') }
        .max_by?(&.size)
    end
  end
end
