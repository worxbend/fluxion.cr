require "./spec_helper"

# Builds a throwaway sysfs tree. Each entry is a path below the root and the
# content of the attribute file there.
private def with_sysfs(files : Hash(String, String), & : String -> T) : T forall T
  root = File.tempname("fluxion-sysfs")
  begin
    files.each do |path, content|
      full = File.join(root, path)
      Dir.mkdir_p(File.dirname(full))
      File.write(full, content + "\n")
    end
    Dir.mkdir_p(root)
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

private NO_MARKERS = [] of String

# A cpuinfo that says nothing about a hypervisor, so the DMI strings decide.
private def bare_cpuinfo(root : String, flags : String = "fpu vme sse2") : String
  path = File.join(root, "cpuinfo")
  File.write(path, "processor\t: 0\nflags\t\t: #{flags}\n")
  path
end

describe Fluxion::Host::Hardware do
  describe ".gpus" do
    it "names the vendor of each display-class PCI device and ignores the rest" do
      files = {
        "bus/pci/devices/0000:00:02.0/class"  => "0x030000",
        "bus/pci/devices/0000:00:02.0/vendor" => "0x8086",
        "bus/pci/devices/0000:01:00.0/class"  => "0x030200",
        "bus/pci/devices/0000:01:00.0/vendor" => "0x10DE",
        "bus/pci/devices/0000:02:00.0/class"  => "0x020000",
        "bus/pci/devices/0000:02:00.0/vendor" => "0x1002",
      }
      with_sysfs(files) { |root| Fluxion::Host::Hardware.gpus(root).should eq(%w[intel nvidia]) }
    end

    it "reports an AMD adapter" do
      files = {"bus/pci/devices/0000:0a:00.0/class" => "0x030000", "bus/pci/devices/0000:0a:00.0/vendor" => "0x1002"}
      with_sysfs(files) { |root| Fluxion::Host::Hardware.gpus(root).should eq(%w[amd]) }
    end

    it "calls an unfamiliar vendor other rather than dropping the adapter" do
      files = {"bus/pci/devices/0000:00:01.0/class" => "0x030000", "bus/pci/devices/0000:00:01.0/vendor" => "0x1234"}
      with_sysfs(files) { |root| Fluxion::Host::Hardware.gpus(root).should eq(%w[other]) }
    end

    it "tells a bus with no display adapter from a bus it could not read" do
      # Empty means "no GPU"; nil means "unknown", which matches nothing.
      files = {"bus/pci/devices/0000:02:00.0/class" => "0x020000", "bus/pci/devices/0000:02:00.0/vendor" => "0x8086"}
      with_sysfs(files) { |root| Fluxion::Host::Hardware.gpus(root).should eq([] of String) }
      with_sysfs({} of String => String) { |root| Fluxion::Host::Hardware.gpus(root).should be_nil }
    end

    it "does not call a machine headless when its graphics card is not on the PCI bus" do
      # Apple Silicon, a Raspberry Pi: a PCI bus for USB and NVMe, and a GPU
      # the kernel drives from the device tree.
      files = {
        "bus/pci/devices/0000:01:00.0/class"  => "0x0c0330",
        "bus/pci/devices/0000:01:00.0/vendor" => "0x1106",
        "class/drm/card0/dev"                 => "226:0",
        "class/drm/version"                   => "drm 1.1.0",
      }
      with_sysfs(files) { |root| Fluxion::Host::Hardware.gpus(root).should be_nil }
    end
  end

  describe ".chassis" do
    it "maps SMBIOS chassis types onto the words a profile uses" do
      {"10" => "laptop", "3" => "desktop", "17" => "server", "1" => "other"}.each do |type, expected|
        with_sysfs({"class/dmi/id/chassis_type" => type}) do |root|
          Fluxion::Host::Hardware.chassis(root).should eq(expected)
        end
      end
    end

    it "calls a machine with a battery a laptop when SMBIOS is vague or absent" do
      battery = {"class/power_supply/BAT0/type" => "Battery"}
      with_sysfs(battery) { |root| Fluxion::Host::Hardware.chassis(root).should eq("laptop") }
      with_sysfs(battery.merge({"class/dmi/id/chassis_type" => "1"})) do |root|
        Fluxion::Host::Hardware.chassis(root).should eq("laptop")
      end
    end

    it "does not count the battery of a wireless mouse or keyboard" do
      # hidpp_battery_0 on a desktop with a Logitech receiver, whose firmware
      # leaves the chassis type vague.
      peripheral = {
        "class/dmi/id/chassis_type"                => "2",
        "class/power_supply/hidpp_battery_0/type"  => "Battery",
        "class/power_supply/hidpp_battery_0/scope" => "Device",
      }
      with_sysfs(peripheral) { |root| Fluxion::Host::Hardware.chassis(root).should eq("other") }
      with_sysfs(peripheral.merge({"class/power_supply/BAT0/type" => "Battery", "class/power_supply/BAT0/scope" => "System"})) do |root|
        Fluxion::Host::Hardware.chassis(root).should eq("laptop")
      end
    end

    it "does not mistake a mains adapter for a battery" do
      with_sysfs({"class/power_supply/AC/type" => "Mains"}) do |root|
        Fluxion::Host::Hardware.chassis(root).should be_nil
      end
    end
  end

  describe ".virtualization" do
    it "reports bare metal when nothing says otherwise" do
      with_sysfs({"class/dmi/id/sys_vendor" => "LENOVO"}) do |root|
        Fluxion::Host::Hardware.virtualization(root, NO_MARKERS, bare_cpuinfo(root)).should eq("none")
      end
    end

    it "recognises a hypervisor from the DMI strings" do
      {"sys_vendor" => "QEMU", "product_name" => "VirtualBox", "bios_vendor" => "Amazon EC2",
       "board_vendor" => "Google Compute Engine"}.each do |attribute, value|
        with_sysfs({"class/dmi/id/#{attribute}" => value}) do |root|
          Fluxion::Host::Hardware.virtualization(root, NO_MARKERS, bare_cpuinfo(root)).should eq("vm")
        end
      end
    end

    it "believes the processor over a guest's borrowed DMI strings" do
      # A KVM guest with the host's SMBIOS passed through, or a cloud image
      # whose vendor string is not in any list: the CPUID bit is still set.
      with_sysfs({"class/dmi/id/sys_vendor" => "ASUSTeK COMPUTER INC."}) do |root|
        cpuinfo = bare_cpuinfo(root, "fpu vme sse2 hypervisor lahf_lm")
        Fluxion::Host::Hardware.virtualization(root, NO_MARKERS, cpuinfo).should eq("vm")
      end
    end

    it "answers nothing when there was nothing to read" do
      # `none` is a claim that bare-metal-only steps act on.
      with_sysfs({} of String => String) do |root|
        Fluxion::Host::Hardware.virtualization(root, NO_MARKERS, File.join(root, "no-cpuinfo")).should be_nil
      end
    end

    it "reads the processor from the tree that stands in for /sys" do
      # FLUXION_SYSFS_ROOT is for trying hardware guards on another machine:
      # this one's own CPU flags must not leak into the answer.
      with_sysfs({"class/dmi/id/sys_vendor" => "LENOVO"}) do |root|
        ENV[Fluxion::Host::Hardware::SYSFS_ROOT_VARIABLE] = root
        begin
          Fluxion::Host::Hardware.cpuinfo_path.should eq(File.join(root, "cpuinfo"))
          Fluxion::Host::Hardware.virtualization(markers: NO_MARKERS).should eq("none")
          bare_cpuinfo(root, "fpu hypervisor")
          Fluxion::Host::Hardware.virtualization(markers: NO_MARKERS).should eq("vm")
        ensure
          ENV.delete(Fluxion::Host::Hardware::SYSFS_ROOT_VARIABLE)
        end
      end
      Fluxion::Host::Hardware.cpuinfo_path.should eq("/proc/cpuinfo")
    end

    it "prefers the container boundary over the hypervisor around it" do
      with_sysfs({"class/dmi/id/sys_vendor" => "QEMU", "marker" => "docker"}) do |root|
        Fluxion::Host::Hardware.virtualization(root, [File.join(root, "marker")]).should eq("container")
      end
    end
  end
end
