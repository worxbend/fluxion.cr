require "digest/sha256"
require "system/user"
require "system/group"

module Fluxion::Executor
  # Brings one file to the content, mode and ownership a profile declares —
  # and says how far the file is from that without touching it.
  #
  # The comparison and the write live together on purpose. `status` asks
  # "would apply change this file?" and `apply` asks "what do I have to
  # change?"; answered by two separate pieces of code those drift apart, and
  # the first thing lost is the promise that a converged file is left alone.
  # Here both read `Drift`, so a file the probe calls converged is a file the
  # writer does not open for writing: no new inode, no new mtime, nothing for
  # a file watcher or a backup tool to notice.
  #
  # Two ways to write, chosen by the destination's directory:
  #
  # * the directory is writable — stage a sibling created 0600, give it its
  #   final mode, rename it into place;
  # * it is a root-owned directory nobody else can write — `sudo install` a
  #   sibling carrying mode and owner, then `sudo mv -T` it into place.
  #
  # Both end in a rename within one directory, so a reader sees the old file
  # or the new one and never a truncated middle — which matters most for the
  # files this kind is used on, like `/etc/pacman.conf` or a sudoers drop-in.
  # Anything else is refused: writing as root through a directory someone
  # else can replace is not an install.
  class FileWriter
    SUDO_TIMEOUT = 1.minute

    # A new file nobody gave a mode. The conventional mode of a config file,
    # and deliberately not derived from the umask: the same profile should
    # produce the same file whoever's shell applied it.
    DEFAULT_MODE = 0o644

    # Missing directories are created with this, as `mkdir -p` under the
    # ordinary umask and `install -d` both would.
    DIRECTORY_MODE = "0755"

    BACKUP_SUFFIX = ".fluxion-bak"

    # What the profile asks for. `mode`, `owner` and `group` are nil when the
    # profile does not say, which means "not Fluxion's business": an existing
    # file keeps what it has.
    record Request,
      destination : String,
      content : String,
      mode : String? = nil,
      owner : String? = nil,
      group : String? = nil,
      backup : Bool = false do
      def mode_bits : Int32?
        mode.try(&.to_i(8))
      end
    end

    # What is at the destination now. Ids and names are both kept because a
    # profile may write either (`owner: root` or `owner: "0"`).
    record State,
      mode : Int32,
      size : Int64,
      owner_id : String,
      owner : String,
      group_id : String,
      group : String do
      def owned_by?(wanted : String) : Bool
        wanted == owner || wanted == owner_id
      end

      def in_group?(wanted : String) : Bool
        wanted == group || wanted == group_id
      end
    end

    # How a destination differs from its request.
    record Drift, missing : Bool, content : Bool, metadata : Array(String) do
      def none? : Bool
        !missing && !content && metadata.empty?
      end

      def to_s(io : IO) : Nil
        return io << "not installed" if missing
        parts = metadata.dup
        parts.unshift("content differs") if content
        io << "drifted: " << parts.join(", ")
      end
    end

    enum Outcome
      # Already as declared; nothing was touched.
      Unchanged
      # Content was right; only mode or ownership was corrected.
      Repaired
      Written
    end

    # The destination can only be looked at as root, and this writer was told
    # not to become root to look.
    class NeedsRoot < ExecutionError
    end

    # `escalate: false` is for asking without the means to act: a report, a
    # preview, the question "does this run need a password at all". It never
    # runs sudo; where only root could answer it raises `NeedsRoot` instead.
    # `sudo -n` there fails on any account that needs a password — and is
    # logged by sudo as a failed attempt each time — so the answer used to
    # depend on whether a credential happened to be cached.
    def initialize(@runner : ShellRunner, @escalate : Bool = true)
    end

    # The request for a profile item, with a `source` file read into it.
    def self.request(file : FileWriteItem) : Request
      content = file.content || read_source(file.source.not_nil!)
      Request.new(file.destination, content, file.mode, file.owner, file.group, file.backup?)
    end

    # `File.exists?` is also true for a directory, a FIFO and a socket. Reading
    # a directory or a socket raises `IO::Error` — which is not a
    # `Fluxion::Error`, so it used to escape the executor's rescue and the
    # orchestrator's and take the whole run down instead of failing one item.
    # A FIFO does not even raise: `File.read` on one blocks until something
    # opens the other end. Requiring a regular file answers both.
    # `File.info?` follows symlinks, matching what `File.read` itself does, so
    # a symlink pointing at a regular file is still copied.
    def self.read_source(source : String) : String
      info = File.info?(source)
      raise ExecutionError.new("source file not found: #{source}") unless info
      raise ExecutionError.new("source is not a regular file: #{source}") unless info.file?
      File.read(source)
    rescue error : IO::Error
      # A regular file the user cannot read raises `File::Error`, an `IO::Error`
      # subclass. The two raises above are `ExecutionError`s and pass through.
      raise ExecutionError.new("could not read source file #{source}: #{error.message}")
    end

    # Read-only: what `apply` would have to change.
    #
    # Mode and ownership first, because they can be seen without reading the
    # file: a root-only file whose mode was changed has drifted whether or
    # not anyone here may compare its bytes.
    def drift(request : Request) : Drift
      state = inspect(request.destination)
      return Drift.new(true, false, [] of String) unless state

      metadata = metadata_drift(state, request)
      content = begin
        !content_matches?(state, request)
      rescue error : NeedsRoot
        raise error if metadata.empty?
        false
      end
      Drift.new(false, content, metadata)
    end

    # Whether writing this file can take root, judged without touching sudo
    # and from the same branches `write` takes: a directory this user cannot
    # write (or search), an owner to hand the file to, a file that is someone
    # else's to chmod or chown, a backup of a file this user cannot read.
    #
    # It errs towards yes. The up-front password prompt is decided by this,
    # and only then narrowed to the files that actually differ.
    def self.escalates?(file : FileWriteItem) : Bool
      destination = file.destination
      return true unless File::Info.writable?(nearest_existing_directory(File.dirname(destination)))
      return true if file.owner.try { |owner| !current_user?(owner) }

      info = File.info?(destination)
      return false unless info
      return true unless info.owner_id == Host.effective_uid
      file.backup? && !File::Info.readable?(destination)
    rescue File::Error
      true
    end

    private def self.current_user?(owner : String) : Bool
      uid = Host.effective_uid
      owner == uid || owner == System::User.find_by?(id: uid).try(&.username)
    rescue
      false
    end

    private def self.nearest_existing_directory(path : String) : String
      until File.exists?(path) || path == "/"
        path = File.dirname(path)
      end
      path
    end

    def write(request : Request) : Outcome
      state = inspect(request.destination)
      return repair(state, request) if state && content_matches?(state, request)

      ensure_parent(request.destination)
      back_up(request.destination) if state && request.backup
      replace(state, request)
      Outcome::Written
    end

    # The directory `write` would have to create first, for a preview.
    def self.missing_parent(destination : String) : String?
      parent = File.dirname(destination)
      Dir.exists?(parent) ? nil : parent
    end

    # --- reading --------------------------------------------------------------

    private def inspect(path : String) : State?
      info = File.info?(path)
      return unless info
      raise ExecutionError.new("destination is not a regular file: #{path}") unless info.file?

      State.new(mode_of(info), info.size, info.owner_id, user_name(info.owner_id),
        info.group_id, group_name(info.group_id))
    rescue File::Error
      # A directory this user may not search — /etc/sudoers.d on some hosts —
      # hides whether the file is there at all.
      inspect_privileged(path)
    end

    STAT_FORMAT = "%a %s %u %U %g %G %F"

    private def inspect_privileged(path : String) : State?
      raise NeedsRoot.new("only root can look inside #{File.dirname(path)}") unless @escalate

      result = run(["sudo", "stat", "-L", "-c", STAT_FORMAT, "--", path])
      return if result.exit_code == 1 && result.detail.includes?("No such file")
      raise ExecutionError.new("cannot inspect #{path}: #{describe(result)}") unless result.success?

      fields = result.stdout.strip.split(' ', 7)
      raise ExecutionError.new("cannot inspect #{path}: unexpected stat output") unless fields.size == 7
      raise ExecutionError.new("destination is not a regular file: #{path}") unless fields[6].starts_with?("regular")

      State.new(fields[0].to_i(8), fields[1].to_i64, fields[2], fields[3], fields[4], fields[5])
    end

    # Permission bits plus setuid, setgid and sticky, as chmod writes them.
    private def mode_of(info : File::Info) : Int32
      bits = info.permissions.value.to_i32
      bits |= 0o4000 if info.flags.set_user?
      bits |= 0o2000 if info.flags.set_group?
      bits |= 0o1000 if info.flags.sticky?
      bits
    end

    # A file only root may read is compared by digest, through sudo: a secret
    # is exactly the file whose drift matters and whose bytes this process
    # should not need.
    private def content_matches?(state : State, request : Request) : Bool
      return false unless state.size == request.content.bytesize
      File.read(request.destination) == request.content
    rescue File::Error
      privileged_digest(request.destination) == Digest::SHA256.hexdigest(request.content)
    end

    private def privileged_digest(path : String) : String?
      raise NeedsRoot.new("only root can read #{path}") unless @escalate

      result = run(["sudo", "sha256sum", "--", path])
      unless result.success?
        raise ExecutionError.new("cannot read #{path} to compare it: #{describe(result)}")
      end
      result.stdout.split(/\s+/).first?.try(&.downcase)
    end

    private def metadata_drift(state : State, request : Request) : Array(String)
      reasons = [] of String
      request.mode_bits.try do |wanted|
        reasons << "mode is #{octal(state.mode)}, want #{octal(wanted)}" unless wanted == state.mode
      end
      request.owner.try do |wanted|
        reasons << "owner is #{state.owner}, want #{wanted}" unless state.owned_by?(wanted)
      end
      request.group.try do |wanted|
        reasons << "group is #{state.group}, want #{wanted}" unless state.in_group?(wanted)
      end
      reasons
    end

    # --- writing --------------------------------------------------------------

    # Content already matches, so the file itself is not rewritten: chmod and
    # chown change the inode's metadata and leave its mtime alone.
    private def repair(state : State, request : Request) : Outcome
      outcome = Outcome::Unchanged
      path = request.destination
      mine = state.owner_id == Host.effective_uid

      wanted_mode = request.mode_bits
      if wanted_mode && wanted_mode != state.mode
        run!(elevate(["chmod", octal(wanted_mode), "--", path], !mine), "set the mode of #{path}")
        outcome = Outcome::Repaired
      end

      owner = request.owner.try { |wanted| state.owned_by?(wanted) ? nil : wanted }
      group = request.group.try { |wanted| state.in_group?(wanted) ? nil : wanted }
      if spec = ownership(owner, group)
        # Giving a file away, or taking someone else's, needs root; moving
        # one's own file to another of one's groups does not.
        run!(elevate(["chown", spec, "--", path], owner != nil || !mine), "set the ownership of #{path}")
        outcome = Outcome::Repaired
      end
      outcome
    end

    private def replace(state : State?, request : Request) : Nil
      parent = File.dirname(request.destination)
      info = File.info?(parent)
      raise ExecutionError.new("Destination directory does not exist: #{parent}") unless info

      if File::Info.writable?(parent)
        replace_as_user(state, request)
      elsif secure_root_directory?(info)
        replace_as_root(state, request)
      else
        raise ExecutionError.new(
          "Refusing to write into #{parent}: not writable, and not a secure root-owned directory")
      end
    end

    private def replace_as_user(state : State?, request : Request) : Nil
      destination = request.destination
      staged = staging_path(destination)
      begin
        # 0600 at creation and the real mode only once the bytes are in: the
        # body of a file bound for 0600 is never readable by anyone else, not
        # even for the moment between the write and the chmod.
        File.write(staged, request.content, perm: 0o600)
        File.chmod(staged, request.mode_bits || state.try(&.mode) || DEFAULT_MODE)
        give_away(staged, request)
        # Last, so until this line the destination holds what it held before.
        File.rename(staged, destination)
      rescue error
        File.delete(staged) rescue nil
        raise error if error.is_a?(Error)
        raise ExecutionError.new("Failed to write #{destination}: #{error.message}")
      end
    end

    # A file this user just created belongs to them. Only a profile that names
    # someone else needs anything done, and that takes root.
    private def give_away(staged : String, request : Request) : Nil
      info = File.info(staged)
      owner = request.owner.try { |wanted| wanted.in?(info.owner_id, user_name(info.owner_id)) ? nil : wanted }
      group = request.group.try { |wanted| wanted.in?(info.group_id, group_name(info.group_id)) ? nil : wanted }
      spec = ownership(owner, group)
      return unless spec

      run!(elevate(["chown", spec, "--", staged], !owner.nil?), "set the ownership of #{request.destination}")
    end

    private def replace_as_root(state : State?, request : Request) : Nil
      destination = request.destination
      mode = octal(request.mode_bits || state.try(&.mode) || DEFAULT_MODE)
      owner = request.owner || state.try(&.owner_id) || "root"
      group = request.group || state.try(&.group_id) || "root"

      with_private_copy(request.content) do |temporary|
        validate_sudoers(temporary, destination) if FileWriter.sudoers?(destination)
        staged = staging_path(destination)
        begin
          # Beside the destination rather than straight onto it: `install`
          # truncates and rewrites, so a reader — or a power cut — could catch
          # /etc/pacman.conf half-written. The rename cannot be caught.
          run!(["sudo", "install", "-m", mode, "-o", owner, "-g", group, "--", temporary, staged],
            "stage #{destination}")
          run!(["sudo", "mv", "-f", "-T", "--", staged, destination], "write #{destination}")
        rescue error
          run(["sudo", "rm", "-f", "--", staged])
          raise error
        end
      end
    end

    SUDOERS         = "/etc/sudoers"
    SUDOERS_DROP_IN = "/etc/sudoers.d/"

    # Whether sudo reads the file at `destination` as policy.
    def self.sudoers?(destination : String) : Bool
      path = Path[destination].normalize.to_s
      path == SUDOERS || path.starts_with?(SUDOERS_DROP_IN)
    end

    # sudo refuses to run at all while any file of its policy has a syntax
    # error — for everyone, the user who would fix it included. So what is
    # about to become such a file is parsed by `visudo` first, the way
    # `visudo` itself guards an edit, and content it rejects is not written.
    # (The staged copy is no risk: sudo skips names with a dot in them.)
    private def validate_sudoers(candidate : String, destination : String) : Nil
      result = run([Sudo.resolve("visudo"), "-cf", candidate])
      return if result.success?

      raise ExecutionError.new(
        "#{destination} was not written: visudo rejects its content, and a sudoers file with an error " \
        "stops sudo from working at all: #{describe(result)}")
    end

    # The content on its way to `sudo install`, in a file only this user can
    # read. `File.tempfile` creates it 0600 and exclusively, so nothing in a
    # shared /tmp can read the body or be waiting under its name.
    private def with_private_copy(content : String, & : String ->) : Nil
      temporary = File.tempfile("fluxion-write", &.print(content))
      begin
        yield temporary.path
      ensure
        temporary.delete rescue nil
      end
    end

    # Created by whoever owns the nearest directory that does exist: as the
    # user under their home, as root under /etc. A directory made by root
    # inside a home, or by the user inside /etc, is the wrong owner either way.
    private def ensure_parent(destination : String) : Nil
      parent = File.dirname(destination)
      return if Dir.exists?(parent)

      ancestor = nearest_existing(parent)
      info = File.info(ancestor)
      if File::Info.writable?(ancestor)
        Dir.mkdir_p(parent)
      elsif secure_root_directory?(info)
        run!(["sudo", "install", "-d", "-m", DIRECTORY_MODE, "--", parent], "create #{parent}")
      else
        raise ExecutionError.new(
          "Refusing to create #{parent} under #{ancestor}: not writable, and not a secure root-owned directory")
      end
    rescue error : File::Error
      raise ExecutionError.new("Failed to create #{File.dirname(destination)}: #{error.message}")
    end

    private def nearest_existing(path : String) : String
      current = path
      until File.exists?(current) || current == "/"
        current = File.dirname(current)
      end
      current
    end

    # One generation, overwritten by the next change: the point is "what did
    # this file say before Fluxion replaced it", not a history.
    private def back_up(destination : String) : Nil
      backup = destination + BACKUP_SUFFIX
      if File::Info.writable?(File.dirname(destination)) && File::Info.readable?(destination)
        File.copy(destination, backup)
      else
        # `-a` keeps mode and owner, so the copy of a root-only secret is as
        # private as the original.
        run!(["sudo", "cp", "-a", "-f", "--", destination, backup], "back up #{destination}")
      end
    rescue error : File::Error
      raise ExecutionError.new("Failed to back up #{destination}: #{error.message}")
    end

    # --- helpers --------------------------------------------------------------

    private def staging_path(destination : String) : String
      "#{destination}.fluxion-#{Random::Secure.hex(8)}"
    end

    # `owner:` would mean "and that user's login group" to chown, so a missing
    # half is left out rather than left empty.
    private def ownership(owner : String?, group : String?) : String?
      return "#{owner}:#{group}" if owner && group
      return owner if owner
      ":#{group}" if group
    end

    private def elevate(argv : Array(String), privileged : Bool) : Array(String)
      privileged ? ["sudo"] + argv : argv
    end

    private def octal(mode : Int32) : String
      mode.to_s(8).rjust(4, '0')
    end

    private def user_name(id : String) : String
      System::User.find_by?(id: id).try(&.username) || id
    rescue
      id
    end

    private def group_name(id : String) : String
      System::Group.find_by?(id: id).try(&.name) || id
    rescue
      id
    end

    # Root-owned, and not writable by anyone else — a group-writable system
    # directory is as good as a writable one for an attacker in that group.
    private def secure_root_directory?(info : File::Info) : Bool
      return false unless info.directory? && info.owner_id == "0"
      permissions = info.permissions
      !permissions.group_write? && !permissions.other_write?
    end

    private def run(argv : Array(String)) : ProcessResult
      @runner.run(Command.new(argv, timeout: SUDO_TIMEOUT))
    end

    private def run!(argv : Array(String), description : String) : Nil
      result = run(argv)
      return if result.success?
      raise ExecutionError.new("Failed to #{description}: #{describe(result)}")
    end

    private def describe(result : ProcessResult) : String
      result.detail.presence || "exit #{result.exit_code}"
    end
  end
end
