require "../spec_helper"

# What the host-configuration kinds accept in `spec:`. Kept apart from
# step_parser_spec.cr, which covers every kind's common ground, because these
# are about what each field of these kinds means on a machine.
private def parse_step(yaml : String, distribution : String = "arch")
  ProfileHelpers.parse(ProfileHelpers.manifest(yaml, distribution))
end

private def file_item(yaml : String) : Fluxion::FileWriteItem
  result = parse_step(yaml)
  result.errors.should be_empty
  result.step("files").as(Fluxion::FileWriteStep).files.first
end

describe "file-writes parsing" do
  it "refuses an unquoted mode instead of applying the number YAML made of it" do
    # YAML reads 0644 as octal 420, and "420" is itself a valid three-digit
    # mode: the file was written owner read-only, group write-only.
    result = parse_step(<<-STEP)
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/tool.conf
              content: x
              mode: 0644
      STEP

    message = result.error_messages.find!(&.includes?("must be a quoted octal string"))
    message.should contain("mode")
  end

  it "refuses a bare decimal mode too, since it cannot be told from an octal one" do
    result = parse_step(<<-STEP)
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/tool.conf
              content: x
              mode: 644
      STEP

    result.error_messages.any?(&.includes?("must be a quoted octal string")).should be_true
  end

  it "takes a quoted mode as written" do
    file_item(<<-STEP).mode.should eq("0640")
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/tool.conf
              content: x
              mode: "0640"
      STEP
  end

  it "leaves the mode unset when the item names none" do
    file_item(<<-STEP).mode.should be_nil
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/tool.conf
              content: x
      STEP
  end

  it "resolves a relative source against the profile's directory" do
    # Every other local path already did; `source` alone demanded an absolute
    # one, so a profile shipped beside its files worked on one machine only.
    source = file_item(<<-STEP).source.not_nil!
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/motd
              source: files/motd
      STEP

    source.should start_with("/")
    source.should end_with("/files/motd")
  end

  it "reads backup, off unless asked for" do
    file_item(<<-STEP).backup?.should be_true
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/tool.conf
              content: x
              backup: true
      STEP

    file_item(<<-STEP).backup?.should be_false
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/tool.conf
              content: x
      STEP
  end
end

private def unit(entry : String) : Fluxion::SystemdUnit
  result = parse_step("- name: services\n  kind: systemd-unit\n  spec:\n    units:\n      - #{entry}\n")
  result.errors.should be_empty
  result.step("services").as(Fluxion::SystemdUnitStep).units.first
end

describe "systemd-unit parsing" do
  it "enables a unit that says nothing about it" do
    unit("docker").enabled?.should be_true
    unit("{ name: docker, state: started }").enabled?.should be_true
  end

  it "reads enabled: false as a state to reach" do
    unit("{ name: bluetooth, enabled: false }").enabled?.should be_false
  end

  it "tells masked: false from a profile that does not mention masking" do
    unit("docker").unmask?.should be_false
    unit("{ name: docker, masked: false }").unmask?.should be_true
    unit("{ name: docker, masked: true }").masked?.should be_true
  end

  it "refuses to mask a unit it is also told to start" do
    result = parse_step(<<-STEP)
      - name: services
        kind: systemd-unit
        spec:
          units:
            - { name: sshd, masked: true, state: started }
      STEP

    result.error_messages.any?(&.includes?("cannot both mask and start 'sshd'")).should be_true
  end
end
