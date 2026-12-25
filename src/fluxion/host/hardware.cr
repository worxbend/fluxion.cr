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

      HYPERVISOR_VENDOR = /qemu|kvm|vmware|virtualbox|innotek|xen|bochs|parallels|bhyve|virtual machine|hvm domu/i

      # Files a container runtime leaves behind: Docker, Podman, and the one
      # systemd-nspawn and LXC write.
      CONTAINER_MARKERS = ["/.dockerenv", "/run/.containerenv", "/run/systemd/container"]

      def sysfs_root : String
        ENV[SYSFS_ROOT_VARIABLE]?.presence || "/sys"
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
        vendors.uniq!.sort!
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

      def battery?(sysfs : String = sysfs_root) : Bool
        supplies = File.join(sysfs, "class/power_supply")
        return false unless Dir.exists?(supplies)
        Dir.children(supplies).any? do |supply|
          read(File.join(supplies, supply, "type")).try(&.downcase) == "battery"
        end
      end

      # `container` is checked first: a container on a virtual machine sees
      # the hypervisor's DMI strings too, and the nearer boundary is the one
      # that decides what a profile can do.
      def virtualization(sysfs : String = sysfs_root, markers : Array(String) = CONTAINER_MARKERS) : String
        return "container" if markers.any? { |marker| File.exists?(marker) }
        return "vm" if File.exists?(File.join(sysfs, "hypervisor/type"))

        identity = %w[sys_vendor product_name].compact_map { |name| read(File.join(sysfs, "class/dmi/id", name)) }
        identity.any?(&.matches?(HYPERVISOR_VENDOR)) ? "vm" : "none"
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
