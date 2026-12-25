module Fluxion
  module Host
    # Hardware and platform facts, read from sysfs.
    #
    # sysfs rather than `lspci`, `dmidecode` or `systemd-detect-virt`: it needs
    # no package installed and no privilege, which matters for a tool whose
    # first job on a fresh machine is deciding what to install.
    #
    # Every reader takes the tree it reads as an argument so a spec can point
    # it at a fixture. `FLUXION_SYSFS_ROOT` does the same for the real binary;
    # it exists for testing a profile's hardware guards on a machine that does
    # not have the hardware.
    module Hardware
      extend self

      SYSFS_ROOT_VARIABLE = "FLUXION_SYSFS_ROOT"

      # PCI vendor IDs of the display adapters a profile is likely to branch on.
      GPU_VENDORS = {"0x1002" => "amd", "0x8086" => "intel", "0x10de" => "nvidia"}

      # SMBIOS chassis types, grouped the way a profile wants to ask about them.
      LAPTOP_CHASSIS  = [8, 9, 10, 14, 31, 32]
      DESKTOP_CHASSIS = [3, 4, 5, 6, 7, 13, 15, 16, 24, 35, 36]
      SERVER_CHASSIS  = [17, 23, 25, 28, 29]

      # What a hypervisor or a cloud writes into the DMI identity strings.
      # Best effort: a guest given its host's SMBIOS reports the host's.
      HYPERVISOR_NAMES = [
        "qemu", "kvm", "vmware", "virtualbox", "innotek", "xen", "bochs", "parallels", "bhyve",
        "virtual machine", "hvm domu", "amazon ec2", "google compute engine", "digitalocean",
        "hetzner", "openstack", "apple virtualization",
      ]
      HYPERVISOR_VENDOR = Regex.new(HYPERVISOR_NAMES.map { |name| Regex.escape(name) }.join('|'), Regex::Options::IGNORE_CASE)

      # The DMI attributes that can carry one of those.
      DMI_IDENTITY = %w[sys_vendor product_name bios_vendor board_vendor]

      CPUINFO = "/proc/cpuinfo"

      # Files a container runtime leaves behind: Docker, Podman, and the one
      # systemd-nspawn and LXC write.
      CONTAINER_MARKERS = ["/.dockerenv", "/run/.containerenv", "/run/systemd/container"]

      def sysfs_root : String
        ENV[SYSFS_ROOT_VARIABLE]?.presence || "/sys"
      end

      # Where the CPU flags are read. A tree that stands in for /sys stands in
      # for the processor too — its own `cpuinfo`, if it has one — or a
      # bare-metal fixture tried inside a VM would be reported as a VM.
      def cpuinfo_path : String
        ENV[SYSFS_ROOT_VARIABLE]?.presence.try { |root| File.join(root, "cpuinfo") } || CPUINFO
      end

      # Vendors of the PCI display-class devices, or nil when there is no PCI
      # bus to read — which is "could not tell", not "no GPU".
      def gpus(sysfs : String = sysfs_root) : Array(String)?
        devices = File.join(sysfs, "bus/pci/devices")
        return unless Dir.exists?(devices)

        vendors = Dir.children(devices).compact_map do |device|
          # Class 0x03xxxx is "display controller": VGA, 3D and the rest.
          next unless read(File.join(devices, device, "class")).try(&.starts_with?("0x03"))
          vendor = read(File.join(devices, device, "vendor"))
          GPU_VENDORS[vendor.downcase]? || "other" if vendor
        end
        # A graphics card the kernel drives and the PCI bus does not list — an
        # Apple Silicon or Raspberry Pi GPU, which is not a PCI device — is a
        # GPU this cannot name. "None" would select the headless-only steps on
        # a laptop with a working display.
        return if vendors.empty? && drm_card?(sysfs)
        vendors.uniq!.sort!
      end

      private def drm_card?(sysfs : String) : Bool
        cards = File.join(sysfs, "class/drm")
        Dir.exists?(cards) && Dir.children(cards).any?(&.matches?(/\Acard\d+\z/))
      end

      # A battery outranks the SMBIOS answer only when that answer is missing
      # or vague: plenty of laptops report chassis type 1 ("other").
      def chassis(sysfs : String = sysfs_root) : String?
        kind = chassis_from_dmi(read(File.join(sysfs, "class/dmi/id/chassis_type")).try(&.to_i?))
        return kind if kind && kind != "other"
        return "laptop" if battery?(sysfs)
        kind
      end

      private def chassis_from_dmi(type : Int32?) : String?
        return unless type
        return "laptop" if LAPTOP_CHASSIS.includes?(type)
        return "desktop" if DESKTOP_CHASSIS.includes?(type)
        return "server" if SERVER_CHASSIS.includes?(type)
        "other"
      end

      # A battery that powers the machine. A wireless mouse, keyboard, headset
      # or controller registers a battery of its own, with `scope` saying
      # `Device`; counted, it made a desktop with a Logitech receiver a laptop.
      def battery?(sysfs : String = sysfs_root) : Bool
        supplies = File.join(sysfs, "class/power_supply")
        return false unless Dir.exists?(supplies)
        Dir.children(supplies).any? do |supply|
          next false unless read(File.join(supplies, supply, "type")).try(&.downcase) == "battery"
          read(File.join(supplies, supply, "scope")).try(&.downcase) != "device"
        end
      end

      # `container` is checked first: a container on a virtual machine sees
      # the hypervisor's DMI strings too, and the nearer boundary is the one
      # that decides what a profile can do.
      #
      # Then the processor's own word for it, before the DMI strings: a guest
      # is told it runs under a hypervisor through a CPUID bit the kernel
      # lists as the `hypervisor` flag, whatever the guest's SMBIOS has been
      # made to say. That covers the cloud images and the passed-through
      # desktops whose DMI names no hypervisor. The strings remain for the
      # architectures that have no such flag.
      #
      # Nil when there was nothing to read, which matches no guard — `none`
      # is a claim, and bare-metal-only steps act on it.
      def virtualization(sysfs : String = sysfs_root, markers : Array(String) = CONTAINER_MARKERS,
                         cpuinfo : String = cpuinfo_path) : String?
        return "container" if markers.any? { |marker| File.exists?(marker) }
        return "vm" if File.exists?(File.join(sysfs, "hypervisor/type"))

        flags = cpu_flags(cpuinfo)
        return "vm" if flags.try(&.includes?("hypervisor"))

        dmi = File.join(sysfs, "class/dmi/id")
        identity = DMI_IDENTITY.compact_map { |name| read(File.join(dmi, name)) }
        return "vm" if identity.any?(&.matches?(HYPERVISOR_VENDOR))
        "none" if flags || Dir.exists?(dmi)
      end

      # The feature flags of the first processor: `flags` on x86, `Features`
      # on ARM. Nil when the file cannot be read.
      private def cpu_flags(cpuinfo : String) : Array(String)?
        File.each_line(cpuinfo) do |line|
          name, _, value = line.partition(':')
          return value.split if name.strip.in?("flags", "Features")
        end
        [] of String
      rescue File::Error | IO::Error
        nil
      end

      # sysfs attributes are one short line; an unreadable one is simply a
      # fact that could not be detected.
      private def read(path : String) : String?
        File.read(path).strip.presence
      rescue File::Error | IO::Error
        nil
      end
    end
  end
end
