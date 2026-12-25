# flatpak is given here; flatpak-sources-lazy is the scenario where the
# profile has to install it.
sudo pacman -S --needed --noconfirm flatpak >/dev/null

# A Flatpak repository of our own, with one application and two branches of
# the runtime it needs.
# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/flatpak-local-repo.sh"
flatpak_local_repo
repo=$FLATPAK_LOCAL_REPO

# The same remote name in both installations: the case where an unscoped
# `flatpak install` stops to ask which one is meant.
flatpak remote-add --user --no-gpg-verify e2e-local "file://$repo"
sudo flatpak remote-add --system --no-gpg-verify e2e-local "file://$repo"

equals "nothing is installed for the user" "$(flatpak list --user --columns=application)" ""
equals "nothing is installed system-wide" "$(flatpak list --system --columns=application)" ""
# Arch's flatpak package preconfigures Flathub system-wide (it ships
# /etc/flatpak/remotes.d/flathub.flatpakrepo), so the remote the profile adds
# goes by another name: being absent now is what makes it prove anything.
cmd_fails "e2e-flathub is not a remote yet" \
  grep -qx e2e-flathub <(flatpak remotes --columns=name)
