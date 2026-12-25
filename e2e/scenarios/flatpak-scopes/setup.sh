# flatpak is given here; flatpak-sources-lazy is the scenario where the
# profile has to install it.
sudo pacman -S --needed --noconfirm flatpak >/dev/null

# A Flatpak repository of our own, with one application and two branches of
# the runtime it needs — a few hundred bytes each. A real application from
# Flathub drags in a platform runtime of more than a gigabyte; these install
# through exactly the same code in flatpak and take a second.
repo=/var/tmp/fluxion-e2e-flatpak
work="$(mktemp -d)"
mkdir -p "$work/runtime/files" "$work/runtime/usr" "$work/app/files/bin" "$work/app/export"

runtime_metadata() {
  printf '[Runtime]\nname=org.fluxion.e2e.Platform\nruntime=org.fluxion.e2e.Platform/x86_64/%s\nsdk=org.fluxion.e2e.Platform/x86_64/%s\n' "$1" "$1"
}
for branch in 1 2; do
  runtime_metadata "$branch" >"$work/runtime/metadata"
  flatpak build-export --runtime "$repo" "$work/runtime" "$branch" >/dev/null
done

printf '#!/bin/sh\necho hello\n' >"$work/app/files/bin/hello"
chmod +x "$work/app/files/bin/hello"
printf '[Application]\nname=org.fluxion.e2e.Hello\nruntime=org.fluxion.e2e.Platform/x86_64/1\nsdk=org.fluxion.e2e.Platform/x86_64/1\ncommand=hello\n' >"$work/app/metadata"
flatpak build-export "$repo" "$work/app" stable >/dev/null
flatpak build-update-repo "$repo" >/dev/null
rm -rf "$work"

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
