#!/bin/bash

set -Eeux -o pipefail

echo ${BASH_SOURCE[0]}

SCRIPT_DIR=$(dirname "${BASH_SOURCE[0]}")
cd "${SCRIPT_DIR}"

export PATH="$(pwd)/fixtures/updates:${PATH}"
export LC_ALL=C.UTF-8

OUTPUT=$(../scripts/updates)
echo "${OUTPUT}" | grep -q -F '3/1</span>'
# The default label is nf-md-package_variant_closed from Nerd Fonts 3
if [ ! -f /var/run/reboot-required ]; then
    echo "${OUTPUT}" | grep -q -F $'\U000F03D7'
fi

# Without apt-check (Debian), the default check counts the upgrades a
# simulated dist-upgrade lists, and those from a -security suite
OUTPUT=$(apt_check=/nonexistent PATH="$(pwd)/fixtures/updates-apt-get:${PATH}" ../scripts/updates)
echo "${OUTPUT}" | grep -q -F '4/2</span>'

# Without apt-check and apt-get (Fedora), the default check counts the
# upgrades in dnf's cached metadata, and those named by security advisories;
# a click opens GNOME Software's updates page when there is no update-manager
NO_APT=$(mktemp -d)
trap 'rm -rf "${NO_APT}"' EXIT
for tool in awk cut tr; do
    ln -s "$(command -v "${tool}")" "${NO_APT}/${tool}"
done
OUTPUT=$(button=1 apt_check=/nonexistent PATH="$(pwd)/fixtures/updates-dnf:${NO_APT}" ../scripts/updates)
if [ ! -f /var/run/reboot-required ]; then
    echo "${OUTPUT}" | grep -q -F '4/2</span>'
    echo "${OUTPUT}" | grep -q -F 'i3-msg called with -q exec gnome-software --mode=updates'
fi

# Nerd Fonts 3 dropped the legacy Material Design range (U+F500-U+FD46),
# so no blocklet may use it.
if LC_ALL=C grep -rnI -E "$(printf '\357[\224-\264][\200-\277]|\357\265[\200-\206]')" ../scripts; then
    exit 1
fi

# Without apt-get (Fedora), the blocklet shows "Reboot Required" when dnf's
# needs-restarting says a reboot is needed, and the count when it says none is
# or fails. It must not let dnf reach the user's bus (see the dnf fixture).
if [ ! -f /var/run/reboot-required ]; then
    NO_APT_GET=$(mktemp -d)
    for tool in cut env tr; do
        ln -s "$(command -v "${tool}")" "${NO_APT_GET}/${tool}"
    done
    run_without_apt_get() {
        button=1 NEEDS_RESTARTING=$1 DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent \
            PATH="$(pwd)/fixtures/updates-dnf-reboot:${NO_APT_GET}" ../scripts/updates
    }
    REBOOT=$(run_without_apt_get reboot)
    NO_REBOOT=$(run_without_apt_get none)
    DNF_ERROR=$(run_without_apt_get error)
    rm -rf "${NO_APT_GET}"
    echo "${REBOOT}" | grep -q -F 'Reboot Required</span>'
    echo "${REBOOT}" | grep -q -F 'i3-msg called with -q exec /usr/bin/gnome-session-quit --reboot'
    for OUTPUT in "${NO_REBOOT}" "${DNF_ERROR}"; do
        echo "${OUTPUT}" | grep -q -F '2/1</span>'
        if echo "${OUTPUT}" | grep -q -F 'Reboot Required'; then
            exit 1
        fi
    done
fi
