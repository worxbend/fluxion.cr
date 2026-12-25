# pci ROOT SLOT CLASS VENDOR — one PCI device in a fake sysfs.
pci() {
  mkdir -p "$1/bus/pci/devices/$2"
  echo "$3" >"$1/bus/pci/devices/$2/class"
  echo "$4" >"$1/bus/pci/devices/$2/vendor"
}

work="$(mktemp -d)"

# An AMD desktop: a network card, then a Radeon.
pci "$work/amd" 0000:02:00.0 0x020000 0x8086
pci "$work/amd" 0000:0a:00.0 0x030000 0x1002
mkdir -p "$work/amd/class/dmi/id" && echo 3 >"$work/amd/class/dmi/id/chassis_type"

# A hybrid laptop: Intel iGPU plus an NVIDIA 3D controller, and a battery.
pci "$work/laptop" 0000:00:02.0 0x030000 0x8086
pci "$work/laptop" 0000:01:00.0 0x030200 0x10DE
mkdir -p "$work/laptop/class/dmi/id" "$work/laptop/class/power_supply/BAT0"
echo 10 >"$work/laptop/class/dmi/id/chassis_type"
echo Battery >"$work/laptop/class/power_supply/BAT0/type"

# A headless box: a PCI bus with no display adapter on it.
pci "$work/headless" 0000:02:00.0 0x020000 0x8086

# No PCI bus at all: the fact is unknown, which must match nothing.
mkdir -p "$work/empty"

# A desktop whose firmware leaves the chassis type vague, with a wireless
# mouse: the mouse has a battery, and the machine is not a laptop for it.
pci "$work/mouse" 0000:0a:00.0 0x030000 0x1002
mkdir -p "$work/mouse/class/dmi/id" "$work/mouse/class/power_supply/hidpp_battery_0"
echo 2 >"$work/mouse/class/dmi/id/chassis_type"
echo Battery >"$work/mouse/class/power_supply/hidpp_battery_0/type"
echo Device >"$work/mouse/class/power_supply/hidpp_battery_0/scope"

# A board whose GPU is not a PCI device (Apple Silicon, a Raspberry Pi): the
# bus holds a USB controller, and the kernel still has a graphics card.
pci "$work/soc" 0000:01:00.0 0x0c0330 0x1106
mkdir -p "$work/soc/class/drm/card0"

# selected ROOT — the step names `plan` would run, comma-separated.
selected() {
  FLUXION_SYSFS_ROOT="$1" fluxion plan -c "$E2E_PROFILE" --format json |
    jq -r '[.phases[].steps[].name] | join(",")'
}
fact() { FLUXION_SYSFS_ROOT="$1" fluxion facts --format json | jq -c ".$2"; }

equals "AMD desktop: gpu fact" "$(fact "$work/amd" gpu)" '["amd"]'
equals "AMD desktop: chassis fact" "$(fact "$work/amd" chassis)" '["desktop"]'
equals "AMD desktop gets radeontop only" "$(selected "$work/amd")" "amd-gpu-tools"

equals "hybrid laptop: gpu fact" "$(fact "$work/laptop" gpu)" '["intel","nvidia"]'
equals "hybrid laptop: chassis fact" "$(fact "$work/laptop" chassis)" '["laptop"]'
equals "hybrid laptop gets both drivers and power tools" "$(selected "$work/laptop")" \
  "intel-gpu-tools,nvidia-gpu-tools,laptop-power"

equals "headless: gpu fact" "$(fact "$work/headless" gpu)" '["none"]'
equals "headless gets no GPU tools" "$(selected "$work/headless")" "headless"

equals "unreadable bus: gpu fact" "$(fact "$work/empty" gpu)" '[]'
equals "an undetected fact selects nothing, not even gpu: none" "$(selected "$work/empty")" ""

equals "a mouse's battery does not make a laptop" "$(fact "$work/mouse" chassis)" '["other"]'
equals "and its owner gets no laptop power tools" "$(selected "$work/mouse")" "amd-gpu-tools"

equals "a GPU off the PCI bus is unknown, not none" "$(fact "$work/soc" gpu)" '[]'
equals "so nothing for a headless machine is selected" "$(selected "$work/soc")" ""

reason="$(FLUXION_SYSFS_ROOT="$work/amd" fluxion plan -c "$E2E_PROFILE" --format json |
  jq -r '.skippedEntries[] | select(.name == "intel-gpu-tools") | .reason')"
equals "the skip names the fact and the need" "$reason" "when.gpu is amd, needs intel"

# The container boundary is detected from the real root, whatever sysfs says.
equals "virtualization fact" "$(fact "$work/amd" virtualization)" '["container"]'
