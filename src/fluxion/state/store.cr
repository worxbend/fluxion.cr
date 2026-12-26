require "json"
require "file_utils"

module Fluxion::State
  # Whether the record of having applied an item may stand in for this probe
  # answer: only for a probe that works and that root alone could have
  # answered (`InstallationStatus::Unknown#needs_root?`). Asked by `apply`,
  # its sudo preflight and the reports, so the three agree.
  def self.answers_for?(status : InstallationStatus) : Bool
    status.is_a?(InstallationStatus::Unknown) && status.needs_root?
  end

  # What a prior run recorded about one item.
  struct ItemRecord
    include JSON::Serializable

    getter profile : String
    getter step : String

    @[JSON::Field(key: "itemKey")]
    getter item_key : String

    @[JSON::Field(key: "itemType")]
    getter item_type : String

    @[JSON::Field(key: "completedAt")]
    getter completed_at : Time

    getter version : String?
    getter checksum : String?

    # Where the artifact came from, with credentials and query parameters
    # stripped — a state file is read by humans and copied into bug reports.
    @[JSON::Field(key: "sourceUrl")]
    getter source_url : String?

    def initialize(@profile, @step, @item_key, @item_type, @completed_at,
                   @version = nil, @checksum = nil, @source_url = nil)
    end

    def matches?(step : String, key : String, type : String) : Bool
      @step == step && @item_key == key && @item_type == type
    end
  end

  # What a prior run recorded about one phase.
  struct PhaseRecord
    include JSON::Serializable

    getter phase : String
    getter status : String

    @[JSON::Field(key: "completedAt")]
    getter completed_at : Time

    # Digest of the phase's configuration at the time it completed. A completed
    # phase is only skipped while this still matches, so editing a package list
    # makes the phase run again rather than being silently considered done.
    getter fingerprint : String?

    getter reason : String?

    def initialize(@phase, @status, @completed_at, @fingerprint = nil, @reason = nil)
    end

    # Compared against the enum the writer records with, so the on-disk
    # spelling of a status is decided in one place. An exact match: a status
    # this reader does not recognise is a phase that has to run again.
    def completed? : Bool
      @status == PhaseStatus::Completed.json_name
    end
  end

  # The persisted record of what a profile has already done.
  class Document
    include JSON::Serializable

    # Bumped when the shape changes. A file from a newer Fluxion is refused
    # rather than misread.
    #
    # Numbering continues from the Java implementation, which reached 7, so a
    # machine that has run both never sees a version go backwards.
    SCHEMA_VERSION = 8

    # The last schema the Java implementation wrote. Files at or below this are
    # read through the migration below rather than refused: someone upgrading
    # should not have to reinstall everything they already have.
    LEGACY_SCHEMA_VERSION = 7

    @[JSON::Field(key: "schemaVersion")]
    property schema_version : Int32

    @[JSON::Field(key: "profileName")]
    property profile_name : String

    @[JSON::Field(key: "lastRunAt")]
    property last_run_at : Time

    @[JSON::Field(key: "fluxionVersion")]
    property fluxion_version : String

    property items : Array(ItemRecord)
    property phases : Array(PhaseRecord)

    # Where a stopped run should pick up.
    @[JSON::Field(key: "nextPhase")]
    property next_phase : String?

    # Prompt-logout phases that changed the host on a run that stopped before
    # the phase finished, so the logout is still to be asked for. Optional in
    # the file: older readers ignore it and older files lack it, so it needs no
    # schema bump.
    @[JSON::Field(key: "pendingLogout")]
    property pending_logout : Array(String) = [] of String

    # Interrupt steps that have already stopped a run, by step name. A
    # checkpoint stops a run once; the run after it walks past. Optional in
    # the file for the same reason as `pendingLogout`.
    @[JSON::Field(key: "passedCheckpoints")]
    property passed_checkpoints : Array(String) = [] of String

    def initialize(@profile_name : String,
                   @schema_version : Int32 = SCHEMA_VERSION,
                   @last_run_at : Time = Time.utc,
                   @fluxion_version : String = VERSION,
                   @items : Array(ItemRecord) = [] of ItemRecord,
                   @phases : Array(PhaseRecord) = [] of PhaseRecord,
                   @next_phase : String? = nil)
    end

    def find(step : String, key : String, type : String) : ItemRecord?
      @items.find(&.matches?(step, key, type))
    end

    # The record that says this item was applied, as the profile declares it
    # now — or nil.
    #
    # An item whose work is decided by something outside its key — a
    # delegated tool's config file, a script's body or file, the command
    # behind a named `commands` item and what it is run with — records a
    # digest of that input (`Step#item_digest`), and is only still applied
    # while the digest still matches. That digest is the only thing Fluxion
    # writes to `checksum`; a state file written when the digest covered the
    # whole step, or one migrated from the Java implementation, holds
    # something else and the item runs once more.
    def applied(item : StepItem) : ItemRecord?
      outdated?(item) ? nil : recorded_for(item)
    end

    # Whether the item was applied from different input than it has now: a
    # record exists, and the digest of what decides the item's work — see
    # `Step#item_digest` — is no longer the one recorded with it. The one
    # statement of that rule, for `apply` and for the reports alike.
    def outdated?(item : StepItem) : Bool
      expected = item.content_digest
      return false unless expected

      record = recorded_for(item)
      !record.nil? && record.checksum != expected
    end

    # The record of the item under any content, or nil.
    def recorded_for(item : StepItem) : ItemRecord?
      find(item.step_name, item.key, item.item_type.json_name)
    end

    def record(item : ItemRecord) : Nil
      @items.reject! { |existing| existing.matches?(item.step, item.item_key, item.item_type) }
      @items << item
    end

    def record(phase : PhaseRecord) : Nil
      @phases.reject! { |existing| existing.phase == phase.phase }
      @phases << phase
    end

    def phase_completed?(name : String, fingerprint : String?) : Bool
      record = @phases.find { |phase| phase.phase == name }
      return false unless record && record.completed?
      # No fingerprint recorded means the phase predates fingerprinting, and
      # trusting it would risk skipping work the user has since changed.
      return false unless recorded = record.fingerprint
      recorded == fingerprint
    end

    def forget_item(key : String, step : String? = nil, type : String? = nil) : Int32
      before = @items.size
      @items.reject! do |item|
        next false unless item.item_key == key
        next false if step && item.step != step
        next false if type && item.item_type != type
        true
      end
      before - @items.size
    end

    # Arms an interrupt checkpoint again, so it stops the next run. False when
    # no run has stopped at it.
    def forget_checkpoint(step : String) : Bool
      !@passed_checkpoints.delete(step).nil?
    end

    def forget_phase(name : String) : Bool
      before = @phases.size
      @phases.reject! { |phase| phase.phase == name }
      owed = !@pending_logout.delete(name).nil?
      before != @phases.size || owed
    end

    def any_recorded? : Bool
      !@items.empty? || !@phases.empty? || !@next_phase.nil? || !@pending_logout.empty? ||
        !@passed_checkpoints.empty?
    end
  end

  # Reads and writes state under the user's data directory.
  #
  # Two properties matter more than speed here: a partially written state file
  # must never exist, and a state file must never be readable or writable by
  # another account — it records what is installed on the machine, and a
  # writable one could make Fluxion skip work that was never done.
  class Store
    # What an unnameable profile's state is kept under, and the one name every
    # profile shared before state was keyed by `metadata.name`.
    DEFAULT_NAME = "default"

    DIRECTORY_MODE = 0o700
    FILE_MODE      = 0o600

    # Profile names become filenames, so they are constrained rather than
    # escaped: a name that needs escaping is a name that will surprise someone.
    SAFE_PROFILE = /\A[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?\z/

    getter root : String

    # A store given a root of its own keeps its locks there too; the default
    # one keeps them under `Paths.lock_root`.
    def initialize(@root : String = Store.default_root, lock_root : String? = nil)
      @lock_root = lock_root || (@root == Store.default_root ? Paths.lock_root : @root)
    end

    def self.default_root : String
      Paths.data_root
    end

    # The name a profile's state is kept under: its `metadata.name`, made
    # safe for a filename.
    #
    # Characters outside the safe set become hyphens rather than an error:
    # the name is the profile author's to choose, and "Dev Laptop" should not
    # stop an apply. Two names that collapse to the same slug share a file,
    # which is the price of not escaping.
    def self.name_for(profile_name : String) : String
      slug = profile_name.gsub(/[^A-Za-z0-9._-]+/, "-").gsub(/\.{2,}/, ".").strip("-._")
      slug.empty? ? DEFAULT_NAME : slug
    end

    def path(profile : String) : String
      File.join(@root, "#{safe_profile(profile)}.state.json")
    end

    def exists?(profile : String) : Bool
      File.exists?(path(profile))
    end

    def load(profile : String) : Document
      file = path(profile)
      return Document.new(profile) unless File.exists?(file)

      info = File.info(file, follow_symlinks: false)
      unless info.file?
        raise ExecutionError.new("State file must be a regular file: #{file}")
      end
      permissions = info.permissions
      if permissions.group_write? || permissions.other_write?
        raise ExecutionError.new("State file is writable by another account: #{file}")
      end

      parse(File.read(file), profile, file)
    rescue error : JSON::ParseException | File::Error | Time::Format::Error | Time::Error | ArgumentError
      # Every shape a bad file can take is translated: a malformed document and
      # an unreadable one are equally the state layer's problem to describe.
      # `File::Error` used to escape untranslated from `File.info`/`File.read`,
      # and because it is an `IO::Error` subclass the CLI's top-level rescue
      # turned it into exit 0.
      #
      # The three timestamp classes are here because Crystal's `Time` JSON
      # mapper does not raise inside the `JSON::ParseException` family at all.
      # Parsing a `Time` field reaches `Time::Format::ISO_8601_DATE_TIME`, which
      # raises `Time::Format::Error` (a direct `Exception`, not a `Time::Error`)
      # for text that is not a timestamp, `ArgumentError` for a field that is out
      # of range such as month 13, and `Time::Location::InvalidTimezoneOffsetError`
      # (a `Time::Error`) for an offset like `+99:00`. Callers of `load` degrade
      # gracefully on `ExecutionError` only, so any of those escaping untranslated
      # aborted a whole run over one corrupt character.
      raise ExecutionError.new("Failed to read state file #{file}: #{error.message}")
    end

    # Reads either the current shape or the one the Java implementation wrote.
    def parse(body : String, profile : String, file : String = "<memory>") : Document
      raw = JSON.parse(body)
      version = raw["schemaVersion"]?.try(&.as_i?) || 0

      if version > Document::SCHEMA_VERSION
        raise ExecutionError.new(
          "State file was written by a newer Fluxion (schema #{version}): #{file}")
      end

      document = if version <= Document::LEGACY_SCHEMA_VERSION
                   migrate(raw, profile)
                 else
                   Document.from_json(body)
                 end

      # The filename is the identity of a state file; the `profileName` field
      # inside it is a copy that a migrated or hand-edited file can disagree
      # with. `save` derives the path back from this field, so leaving a foreign
      # name here would send the next write to a different file than the one
      # that was read — the edit would look applied and then be invisible on the
      # next run. Adopting the requested name also keeps the field a value that
      # `path` already accepted, so `save` cannot fail on an unsafe slug that
      # arrived from the file's contents.
      document.profile_name = profile
      document
    end

    # Maps the Java layout onto this one.
    #
    # The vocabulary changed (`modules` became `steps`) but the meaning did
    # not, so the records carry over. `sysbootVersion` is kept as the recorded
    # version: it says which build did the work, and rewriting it would lose
    # that.
    private def migrate(raw : JSON::Any, profile : String) : Document
      items = (raw["entries"]?.try(&.as_a?) || [] of JSON::Any).compact_map do |entry|
        key = entry["itemKey"]?.try(&.as_s?)
        next unless key
        ItemRecord.new(
          profile: entry["profileName"]?.try(&.as_s?) || profile,
          step: entry["moduleName"]?.try(&.as_s?) || "",
          item_key: key,
          item_type: (entry["itemType"]?.try(&.as_s?) || "").downcase,
          completed_at: timestamp(entry["completedAt"]?),
          version: entry["version"]?.try(&.as_s?),
          checksum: entry["checksum"]?.try(&.as_s?),
          source_url: entry["sourceUrl"]?.try(&.as_s?),
        )
      end

      phases = (raw["phaseEntries"]?.try(&.as_a?) || [] of JSON::Any).compact_map do |entry|
        name = entry["phaseName"]?.try(&.as_s?)
        next unless name
        PhaseRecord.new(
          phase: name,
          status: (entry["status"]?.try(&.as_s?) || "").downcase,
          completed_at: timestamp(entry["completedAt"]?),
          fingerprint: entry["fingerprint"]?.try(&.as_s?),
          reason: entry["reason"]?.try(&.as_s?),
        )
      end

      Document.new(
        profile_name: raw["profileName"]?.try(&.as_s?) || profile,
        last_run_at: timestamp(raw["lastRunAt"]?),
        fluxion_version: raw["sysbootVersion"]?.try(&.as_s?) || "unknown",
        items: items,
        phases: phases,
        next_phase: raw["nextPlanEntry"]?.try(&.as_s?),
      )
    end

    private def timestamp(value : JSON::Any?) : Time
      text = value.try(&.as_s?)
      return Time.unix(0) unless text
      Time.parse_rfc3339(text)
    rescue Time::Format::Error | Time::Error | ArgumentError
      # A corrupt legacy timestamp becomes the epoch rather than failing the
      # migration, and corruption has three shapes here: text that is not a
      # timestamp, a field out of range such as month 13 (`ArgumentError`), and
      # an impossible zone offset (`Time::Error`). Rescuing only the first left
      # the other two aborting a read of a file this method exists to salvage.
      Time.unix(0)
    end

    # Writes through a private temporary file and an atomic rename, so a
    # crash mid-write leaves the previous state intact rather than a truncated
    # file that would be read as "nothing is installed".
    def save(document : Document) : Nil
      # The writer decides which shape was written, not the file it was read
      # from. Nothing today can reach here carrying another number — `parse`
      # refuses a newer file and migrates an older one into a fresh `Document`
      # — but the stamp describes the bytes this method is about to produce, so
      # it belongs to this method rather than to whatever was read earlier.
      document.schema_version = Document::SCHEMA_VERSION
      document.last_run_at = Time.utc
      document.fluxion_version = VERSION

      file = path(document.profile_name)
      prepare_directory

      AtomicFile.write(file, document.to_pretty_json,
        mode: FILE_MODE, description: "state file #{file}")
    end

    # Another process holds the profile's state: an apply is under way.
    class Busy < ExecutionError
    end

    # Held for as long as a process may write a profile's state. Released by
    # `release`, and by the kernel however the process ends.
    class Lock
      def initialize(@file : File? = nil)
      end

      def release : Nil
        @file.try(&.close)
        @file = nil
      rescue IO::Error
        # The descriptor is gone either way, and the lock with it.
      end
    end

    def lock_path(profile : String) : String
      File.join(@lock_root, "#{safe_profile(profile)}.lock")
    end

    # Takes the profile's state for this process, or raises `Busy`.
    #
    # Every write is the whole document, from the copy the writer read when
    # it started. Two applies of one profile — a second terminal, the TUI
    # beside a plain run — therefore each wrote the other's records away:
    # the one-off commands the other had run were forgotten and ran again,
    # and a checkpoint it had passed stopped the next run a second time.
    # `state forget` during a run was undone the same way.
    #
    # An advisory lock on a file of its own: the state file is replaced by
    # rename on every write, so a lock on it would be on an inode that is
    # gone a moment later. The file stays when the lock is released, on
    # purpose — removing it would let two processes each lock a different
    # file of the same name.
    #
    # Never waits. The other run may be forty minutes from done, and both
    # would then have changed the machine from the same starting point.
    #
    # A directory that cannot be written is not a reason to refuse: state
    # cannot be saved there either, which the run says in its own words.
    def lock(profile : String) : Lock
      file = open_lock_file(lock_path(profile))
      return Lock.new unless file

      begin
        file.flock_exclusive(blocking: false)
      rescue IO::Error
        holder = file.rewind.gets_to_end.strip
        file.close
        raise Busy.new(busy_message(profile, holder))
      end

      # For the message the next process prints. The lock is the flock, not
      # this number: a pid left behind by a run that has ended locks nothing.
      file.truncate
      file.print(Process.pid)
      file.flush
      Lock.new(file)
    end

    private def open_lock_file(path : String) : File?
      Dir.mkdir_p(@lock_root, DIRECTORY_MODE) unless Dir.exists?(@lock_root)
      File.open(path, "a+", perm: File::Permissions.new(FILE_MODE))
    rescue IO::Error
      nil
    end

    def locked(profile : String, & : -> T) : T forall T
      held = lock(profile)
      begin
        yield
      ensure
        held.release
      end
    end

    private def busy_message(profile : String, holder : String) : String
      who = holder.matches?(/\A\d+\z/) ? " (pid #{holder})" : ""
      "Another fluxion is applying profile '#{profile}'#{who}. " \
      "Two runs would each overwrite what the other records. " \
      "Nothing was changed. Wait for it to finish, or stop it, and run again."
    end

    def update(profile : String, & : Document -> _) : Document
      document = load(profile)
      yield document
      save(document)
      document
    end

    def reset(profile : String) : Bool
      file = path(profile)
      return false unless File.exists?(file)
      File.delete(file)
      true
    rescue error : File::Error
      raise ExecutionError.new("Failed to delete state file #{file}: #{error.message}")
    end

    # Deliberately absent: a per-item lookup that takes a profile name.
    #
    # Such a method has to `load` before it can answer, so calling it once per
    # item costs a file read and a JSON parse per package — quadratic in the
    # size of the state file over a run. Callers load a `Document` once and use
    # `Document#find`, which is the same answer without the re-read.

    private def prepare_directory : Nil
      return if Dir.exists?(@root)
      Dir.mkdir_p(@root, DIRECTORY_MODE)
    rescue error : File::Error
      raise ExecutionError.new("Failed to create state directory #{@root}: #{error.message}")
    end

    private def safe_profile(profile : String) : String
      return profile if profile.matches?(SAFE_PROFILE) && !profile.includes?("..")
      raise ExecutionError.new(
        "Profile name must be a safe slug (letters, digits, '.', '_', '-'): #{profile}")
    end
  end

  # Digests a phase's configuration so a completed phase is only skipped while
  # it still describes the same work.
  #
  # Every field that changes what runs contributes. Values are length-prefixed
  # so that `["a", "bc"]` and `["ab", "c"]` cannot collide.
  module Fingerprint
    extend self

    def of(phase : Phase) : String
      digest = Digest::SHA256.new
      append(digest, "phase", phase.name)
      append(digest, "continueOnStepError", phase.continue_on_step_error?.to_s)
      phase.depends_on.each { |dependency| append(digest, "dependsOn", dependency) }
      append(digest, "restart", phase.restart_policy.to_s)

      phase.steps.each do |step|
        append(digest, "step", step.name)
        append(digest, "kind", step.kind)
        append(digest, "continueOnError", step.continue_on_error?.to_s)
        step.probe_command.try { |probe| append(digest, "probe", probe) }
        # Item keys capture the packages, paths, and units a step will act on,
        # which is what actually changes when a profile is edited.
        step.items.each { |item| append(digest, "item", "#{item.fingerprint_tag}/#{item.key}") }

        # A delegated step's item key is the path to someone else's config, so
        # everything above is blind to the work actually changing. Without this
        # a completed binstaller or dotbot phase stayed completed no matter what
        # was edited behind that path.
        step.content_digest.try { |config| append(digest, "config", config) }
      end

      digest.hexfinal
    end

    private def append(digest : Digest::SHA256, key : String, value : String) : Nil
      digest << key.bytesize.to_s << ":" << key << value.bytesize.to_s << ":" << value
    end
  end
end
