# A foreign package: installed, but in no repository — what an AUR package
# is to pacman. Built by hand so the scenario needs neither the AUR nor
# base-devel.
build="$(mktemp -d)"
cd "$build" || exit 1
mkdir -p usr/share/fluxion-e2e-foreign
echo marker >usr/share/fluxion-e2e-foreign/marker
cat >.PKGINFO <<'PKGINFO'
pkgname = fluxion-e2e-foreign
pkgver = 1-1
pkgdesc = A package no repository provides
url = https://example.invalid
builddate = 1700000000
packager = fluxion e2e
size = 7
arch = any
PKGINFO
tar -cf fluxion-e2e-foreign-1-1-any.pkg.tar .PKGINFO usr
sudo pacman -U --noconfirm fluxion-e2e-foreign-1-1-any.pkg.tar >/dev/null
cd "$E2E_SCENARIO_DIR" || exit 1

pkg_installed fluxion-e2e-foreign
equals "the package is foreign and explicit" "$(pacman -Qqem)" "fluxion-e2e-foreign"
cmd_fails "no AUR helper is installed yet" bash -c 'command -v paru || command -v yay'
