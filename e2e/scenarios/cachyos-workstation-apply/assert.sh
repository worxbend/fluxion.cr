bootstrap="$HOME/.system-bootstrap"
files="$bootstrap/.files"
# What Fluxion matched `when` against. Every fact is a list: a machine can
# have two GPUs, and CachyOS answers to `cachyos` and to `arch`.
facts="$(fluxion facts --format json)"
fact_has() { jq -e --arg value "$2" '.[$fact] | index($value)' --arg fact "$1" <<<"$facts" >/dev/null; }

# -- system ------------------------------------------------------------------
pkg_installed zsh fzf flatpak fuse3 wget power-profiles-daemon upower
pkg_installed pipewire pipewire-alsa pipewire-pulse wireplumber easyeffects
unit_enabled NetworkManager.service
equals "the hardware clock is kept in UTC" "$(timedatectl show -p LocalRTC --value)" "no"
equals "git user.name" "$(git -C / config --global user.name)" "w0rxbend"
equals "git pull.rebase" "$(git -C / config --global pull.rebase)" "true"
equals "git init.defaultBranch" "$(git -C / config --global init.defaultBranch)" "main"
equals "git core.autocrlf" "$(git -C / config --global core.autocrlf)" "input"

# -- packages: something from every group of 02-base-packages.sh -------------
pkg_installed alacritty kitty tmux bat yq hyperfine asciinema xsensors stress
pkg_installed vlc mpv ffmpeg gst-plugins-ugly gst-libav libva-utils libvdpau-va-gl v4l2loopback-dkms
pkg_installed gnome-tweaks
pkg_installed llvm clang lld lldb cmake ninja meson ccache dfu-util zip unzip
pkg_installed gtk3 gtk4 gobject-introspection libxxf86vm mesa mesa-utils
pkg_installed ttf-fira-code woff2-font-awesome noto-fonts noto-fonts-emoji
pkg_installed zathura zathura-pdf-mupdf mupdf texlive-basic texlive-bin texlive-xetex
pkg_installed qemu-full virt-manager libvirt dnsmasq vde2 openbsd-netcat
pkg_installed docker docker-compose docker-buildx

# The steps a `when` decides, checked against the facts Fluxion matched on.
if fact_has gpu amd; then pkg_installed radeontop; else pkg_absent radeontop; fi
if fact_has gpu intel; then pkg_installed intel-media-driver; else pkg_absent intel-media-driver; fi
if fact_has distribution cachyos; then pkg_installed stacer; else pkg_absent stacer; fi

# parts/container.yaml: both daemons enabled, dockerd not started, and the
# clock's NTP setting left as the container has it.
unit_enabled libvirtd.service
unit_enabled docker.service
equals "docker was not started" "$(systemctl is-active docker.service || true)" "inactive"
equals "NTP was left alone" "$(timedatectl show -p NTP --value)" "no"

# -- shell -------------------------------------------------------------------
file_exists "$HOME/.oh-my-zsh/oh-my-zsh.sh"
# What the revision pins is the installer script. The checkout it makes is the
# tip of upstream's branch, so that `omz update` works; asserting the pinned
# commit here held only until upstream's next commit.
equals "oh-my-zsh is a checkout of upstream" \
  "$(git -C "$HOME/.oh-my-zsh" remote get-url origin)" "https://github.com/ohmyzsh/ohmyzsh.git"
equals "oh-my-zsh is on upstream's branch, not a detached commit" \
  "$(git -C "$HOME/.oh-my-zsh" symbolic-ref --short HEAD)" "master"
plugins="$HOME/.oh-my-zsh/custom/plugins"
equals "zsh-syntax-highlighting is at its pin" \
  "$(git -C "$plugins/zsh-syntax-highlighting" rev-parse HEAD)" "0c549153c86faeac6078497c9c34a4abb11da001"
equals "zsh-autosuggestions is at its pin" \
  "$(git -C "$plugins/zsh-autosuggestions" rev-parse HEAD)" "85919cd1ffa7d2d5412f6d3fe437ebdbeeec4fc5"
equals "zsh-history-substring-search is at its pin" \
  "$(git -C "$plugins/zsh-history-substring-search" rev-parse HEAD)" "a0bdb0d47dbaba31dba2db7af8c48a5d9c74049a"

# -- toolchains --------------------------------------------------------------
pkg_installed go pyenv python-poetry uv pnpm starship helm kustomize
cmd_ok "rustup installed a toolchain" "$HOME/.cargo/bin/cargo" --version
cmd_ok "cargo-binstall runs" "$HOME/.cargo/bin/cargo-binstall" -V
file_exists "$HOME/.sdkman/bin/sdkman-init.sh"
file_exists "$HOME/.nvm/nvm.sh"
cmd_ok "juliaup runs" "$HOME/.juliaup/bin/juliaup" --version
cmd_ok "conda runs" "$HOME/.miniforge3/bin/conda" --version
cmd_ok "dotenvx runs" "$HOME/.local/bin/dotenvx" --version

# -- dev-tools ---------------------------------------------------------------
# The crate names of cargo-packages.sh and the binaries they install.
for binary in eza lsd fd rg bingrep hx just sd procs dust gping tree-sitter macchina multibg-wayland btm broot; do
  file_exists "$HOME/.cargo/bin/$binary"
done
for candidate in java gradle maven sbt scala micronaut vertx visualvm; do
  dir_exists "$HOME/.sdkman/candidates/$candidate/current"
done
cmd_ok "the SDKMAN java runs" "$HOME/.sdkman/candidates/java/current/bin/java" -version

# -- binaries ----------------------------------------------------------------
for binary in yazi/bin/yazi zig/bin/zig minikube/bin/minikube xplr/bin/xplr kind/bin/kind zellij/bin/zellij \
  kubectl/bin/kubectl neovide/bin/neovide neovim/bin/nvim lazygit/bin/lazygit jujutsu/bin/jj dotbot/bin/dotbot; do
  cmd_ok "$binary is executable" test -x "$HOME/.apps/$binary"
done
# binstaller's own sudo: the profile's root-owned links.
symlink_to /usr/bin/nvim "$HOME/.apps/neovim/bin/nvim"
cmd_ok "nvim runs from the PATH" nvim --version

# -- fonts -------------------------------------------------------------------
for family in JetBrainsMono FiraCode NerdFontsSymbolsOnly; do
  cmd_ok "$family is unpacked" sh -c "ls '$HOME/.local/share/fonts/NerdFonts/$family'/*.ttf >/dev/null"
done
cmd_ok "fontconfig lists the Nerd Fonts" sh -c "fc-list | grep -q 'JetBrainsMono Nerd Font'"
cmd_ok "fontconfig lists the packaged fonts" sh -c "fc-list | grep -q 'Fira Code'"

# -- dotfiles ----------------------------------------------------------------
symlink_to "$HOME/.zshrc" "$files/.zshrc"
symlink_to "$HOME/.tmux.conf" "$files/.tmux.conf"
symlink_to "$HOME/.config/nvim" "$files/nvim"
symlink_to "$HOME/.config/starship.toml" "$files/starship.toml"
symlink_to "$HOME/.config/kitty/kitty.conf" "$files/kitty.conf"
symlink_to "$HOME/.config/zellij/layouts/editor.kdl" "$files/.config/zellij/layouts/editor.kdl"
symlink_to "$HOME/.config/binstaller/config.yaml" "$files/.config/binstaller/config.yaml"
dir_exists "$HOME/Downloads"
# The Arch overlay, resolved from its own directory.
symlink_to "$HOME/system-update.sh" "$files/arch/arch-system-update.sh"
symlink_to "$HOME/.local/backgrounds" "$bootstrap/assets/arch-backgrounds"
log="$HOME/.local/state/e2e-gsettings.log"
file_contains "$log" "^set org.gnome.desktop.wm.keybindings move-to-workspace-9 \['<Super><Shift>9'\]$"
# No installer wrote to the dotfiles through the ~/.zshrc link.
cmd_ok "the checkout's .zshrc is as it was" cmp -s "$files/.zshrc" /repo/e2e/fixtures/system-bootstrap/.files/.zshrc

# -- tmux --------------------------------------------------------------------
equals "TPM is at its pin" \
  "$(git -C "$HOME/.tmux/plugins/tpm" rev-parse HEAD)" "e261deb1b47614eed3400089ce7197dc68acc4eb"
for plugin in tmux-sensible tmux-yank vim-tmux-navigator tmux2k tmux-better-mouse-mode; do
  dir_exists "$HOME/.tmux/plugins/$plugin/.git"
done

# -- apps --------------------------------------------------------------------
installed="$(flatpak list --system --columns=application)"
for app in com.pojtinger.felicitas.Sessions com.rafaelmardojai.Blanket io.github.nozwock.Packet \
  org.localsend.localsend_app io.gitlab.news_flash.NewsFlash io.github.diegopvlk.Dosage dev.Cogitri.Health \
  io.github.nokse22.Exhibit com.obsproject.Studio com.obsproject.Studio.Plugin.DroidCam \
  com.obsproject.Studio.Plugin.BackgroundRemoval com.obsproject.Studio.Plugin.Gstreamer \
  com.obsproject.Studio.Plugin.GStreamerVaapi com.obsproject.Studio.Plugin.OBSPWVideo \
  com.obsproject.Studio.Plugin.AitumMultistream com.obsproject.Studio.Plugin.CompositeBlur \
  com.obsproject.Studio.Plugin.AdvancedMasks com.obsproject.Studio.Plugin._3DEffect \
  com.obsproject.Studio.Plugin.Shaderfilter; do
  if grep -qxF "$app" <<<"$installed"; then ok "flatpak $app is installed"; else fail "flatpak $app is not installed"; fi
done
# hosts/e2e.yaml: the groups left out for want of disk were not touched.
for app in com.google.Chrome org.telegram.desktop org.blender.Blender com.github.tchx84.Flatseal; do
  if grep -qxF "$app" <<<"$installed"; then fail "flatpak $app was installed"; else ok "flatpak $app was left out"; fi
done
equals "Flathub is the system remote" \
  "$(flatpak remotes --system --columns=name,url | tr -s '\t ' ' ')" "flathub https://dl.flathub.org/repo/"

# -- session -----------------------------------------------------------------
equals "zsh is the login shell" "$(getent passwd "$(id -un)" | cut -d: -f7)" "/usr/bin/zsh"
for group in libvirt docker; do
  if id -nG "$(id -un)" | tr ' ' '\n' | grep -qx "$group"; then ok "in group $group"; else fail "not in group $group"; fi
done

# -- the whole of it, from the shell the owner will open ---------------------
# An interactive zsh reading the linked ~/.zshrc: Oh My Zsh with its plugins,
# then every tool the file sets up, found by name.
shell_finds() {
  local name
  for name in "$@"; do
    cmd_ok "zsh finds $name" zsh -ic "whence $name >/dev/null" 2>/dev/null
  done
}
shell_finds cargo rustup cargo-binstall eza lsd fd rg just btm broot
shell_finds go pyenv poetry uv pnpm starship helm kustomize dotenvx
shell_finds nvm sdk java gradle
shell_finds nvim kubectl zellij lazygit yazi jj zig kind minikube
shell_finds _zsh_highlight _zsh_autosuggest_start history-substring-search-up
