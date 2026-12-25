# The machine an e2e scenario runs on: the distro as shipped, fully upgraded,
# plus the least that makes it look like a workstation someone is about to
# bootstrap — an ordinary user who can sudo without a password.
#
#   BASE     cachyos/cachyos:latest (default) or archlinux:latest
#   REFRESH  any string; changing it re-runs the upgrade layer
#
# Built by `./dev e2e-image`, never by hand: the tag encodes a hash of this
# directory, so editing anything here produces a new image instead of
# replacing one a neighbouring worktree is using.
ARG BASE=cachyos/cachyos:latest
FROM ${BASE}

ARG REFRESH=0

# A full -Syu rather than -Sy: the scenarios install packages against this
# sync database, and installing from a database newer than the installed
# system is the partial upgrade pacman tells you never to do.
#
# jq and python are here for the harness itself (it reads fluxion's JSON
# reports, and e2e/lib/pty-run gives a scenario a terminal), not for the
# scenarios. Do not use sudo, jq or python as the package a scenario installs.
RUN echo "refresh: ${REFRESH}" > /etc/fluxion-e2e-release \
 && pacman -Syu --noconfirm --needed sudo jq python diffutils findutils grep sed \
 && rm -rf /var/cache/pacman/pkg/* /var/log/pacman.log \
 && : > /var/log/pacman.log

# A second, read-only-by-convention package cache. pacman downloads into the
# first CacheDir it can write to — the container's own — and looks packages up
# in all of them, so a volume mounted here turns a download into a cache hit
# without any two containers ever writing the same file. The runner copies
# new packages into the volume afterwards, with an atomic rename.
RUN sed -i 's|^\[options\]$|[options]\nCacheDir = /var/cache/pacman/pkg/\nCacheDir = /var/cache/fluxion-e2e/pkg/|' /etc/pacman.conf \
 && mkdir -p /var/cache/fluxion-e2e/pkg \
 && grep -q '^CacheDir = /var/cache/fluxion-e2e/pkg/$' /etc/pacman.conf

# pacman isolates its install scriptlets and hooks from the network, which an
# unprivileged container is not allowed to do — and when it cannot, it refuses
# to run them at all, so no hook would ever fire here. Turned off only where
# this pacman knows the option; everything else about the sandbox stays on.
RUN sed -i 's|^\[options\]$|[options]\nDisableSandboxNetwork|' /etc/pacman.conf \
 && if pacman-conf 2>&1 >/dev/null | grep -q 'DisableSandboxNetwork'; then \
      sed -i '/^DisableSandboxNetwork$/d' /etc/pacman.conf; \
    fi

# uid 1000, in wheel, passwordless sudo: Fluxion refuses to apply as root and
# escalates each privileged command with `sudo -n`, so this is the account
# every scenario runs as.
RUN useradd --create-home --uid 1000 --groups wheel --shell /bin/bash tester \
 && echo 'tester ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-tester \
 && chmod 0440 /etc/sudoers.d/10-tester \
 && visudo --check --quiet \
 && install -d -o tester -g tester /e2e-out

# For the systemd mode, where this image boots with /sbin/init as PID 1.
# Units that only make sense on hardware or a real console are masked so the
# boot settles in a second or two and `is-system-running` can say "running".
RUN systemctl mask \
      systemd-firstboot.service \
      systemd-udevd.service systemd-udevd-kernel.socket systemd-udevd-control.socket \
      systemd-udev-trigger.service systemd-udev-settle.service \
      systemd-journald-audit.socket \
      getty.target console-getty.service \
      sys-kernel-config.mount sys-kernel-debug.mount sys-kernel-tracing.mount \
      >/dev/null 2>&1 || true

ENV LANG=C.UTF-8
STOPSIGNAL SIGRTMIN+3
CMD ["sleep", "infinity"]
