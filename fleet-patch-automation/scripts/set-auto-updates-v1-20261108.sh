#!/bin/bash
#
# Script:   set-auto-updates-v1-20261108.sh
# Author:   SteelByte
# Date:     2026-11-08
# Purpose:  Close the patching gaps found on 2026-11-08. On Ubuntu and Debian
#           guests, unattended-upgrades also installs the distribution's
#           regular updates pocket (bug fixes, tzdata), not only security.
#           Installs and enables unattended-upgrades where it is missing
#           (CT 241). On RipEncode-01, stops needrestart from restarting the
#           rip-* services so an update never kills a running encode.
#           Tests with an unattended-upgrade dry run and undoes every change
#           if a check fails. Wazuh holds are not touched.
# Usage:    bash set-auto-updates-v1-20261108.sh   (as root on the guest)
#

# ---------------- Variables ----------------
DROPIN="/etc/apt/apt.conf.d/52unattended-upgrades-local"
AUTO_FILE="/etc/apt/apt.conf.d/20auto-upgrades"
NR_CONF="/etc/needrestart/conf.d/90-homelab-rip.conf"
DRYRUN_OUT="/root/uu-dryrun-$(date '+%Y%m%d-%H%M%S').txt"
LOG_FILE="/var/log/set-auto-updates.log"
INSTALLED_UU=0
WROTE_AUTO=0
WROTE_NR=0

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $(hostname) $1" | tee -a "$LOG_FILE"
}

undo_and_exit() {
    log "ERROR: $1"
    rm -f "$DROPIN"
    [ "$WROTE_NR" -eq 1 ] && rm -f "$NR_CONF"
    [ "$WROTE_AUTO" -eq 1 ] && rm -f "$AUTO_FILE"
    [ "$INSTALLED_UU" -eq 1 ] && DEBIAN_FRONTEND=noninteractive apt-get purge -y unattended-upgrades > /dev/null 2>&1
    log "ROLLBACK: changes from this script were removed"
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root."
    exit 1
fi
. /etc/os-release
case "$ID" in
    ubuntu) LINE='Unattended-Upgrade::Allowed-Origins { "${distro_id}:${distro_codename}-updates"; };' ;;
    debian) LINE='Unattended-Upgrade::Origins-Pattern { "origin=Debian,codename=${distro_codename}-updates,label=Debian"; };' ;;
    *) log "ERROR: $PRETTY_NAME is not Ubuntu or Debian. Nothing was changed."; exit 1 ;;
esac
if [ -e "$DROPIN" ]; then
    if [ "$(cat "$DROPIN")" = "$LINE" ]; then
        log "OK: $DROPIN is already in place. Nothing was changed."
        exit 0
    fi
    log "ERROR: $DROPIN exists with other content. Nothing was changed."
    exit 1
fi

# ---------------- Install unattended-upgrades if missing ----------------
if ! dpkg-query -W -f='${Status}' unattended-upgrades 2>/dev/null | grep -q 'install ok installed'; then
    if apt-get update > /dev/null 2>&1 && DEBIAN_FRONTEND=noninteractive apt-get install -y unattended-upgrades > /dev/null 2>&1; then
        INSTALLED_UU=1
        log "OK: unattended-upgrades installed"
    else
        log "ERROR: could not install unattended-upgrades. Nothing was changed."
        exit 1
    fi
fi
if ! apt-config dump APT::Periodic::Unattended-Upgrade | grep -q '"1"' \
   || ! apt-config dump APT::Periodic::Update-Package-Lists | grep -q '"1"'; then
    if [ -e "$AUTO_FILE" ]; then
        undo_and_exit "$AUTO_FILE exists but does not turn on daily updates; check it by hand"
    fi
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "$AUTO_FILE" \
        || undo_and_exit "could not write $AUTO_FILE"
    WROTE_AUTO=1
    log "OK: daily list update and unattended upgrade turned on in $AUTO_FILE"
fi

# ---------------- Add the updates pocket ----------------
echo "$LINE" > "$DROPIN" || undo_and_exit "could not write $DROPIN"
log "OK: wrote $DROPIN"

# ---------------- needrestart exclusion on RipEncode-01 ----------------
if [ "$(hostname)" = "RipEncode-01" ] && [ -d /etc/needrestart/conf.d ]; then
    echo '$nrconf{override_rc}{qr(^rip-)} = 0;' > "$NR_CONF" || undo_and_exit "could not write $NR_CONF"
    WROTE_NR=1
    if perl -e 'our %nrconf; do $ARGV[0]; die $@ if $@; exit(exists $nrconf{override_rc}{qr(^rip-)} && !$nrconf{override_rc}{qr(^rip-)} ? 0 : 1)' "$NR_CONF"; then
        log "OK: needrestart will not restart rip-* services ($NR_CONF)"
    else
        undo_and_exit "$NR_CONF did not parse as expected"
    fi
fi

# ---------------- Verify ----------------
if ! apt-config dump | grep -qF "${VERSION_CODENAME}-updates" && ! apt-config dump | grep -qF '${distro_codename}-updates'; then
    undo_and_exit "apt-config does not show the updates pocket"
fi
if unattended-upgrade --dry-run -v > "$DRYRUN_OUT" 2>&1; then
    if grep -q "Allowed origins are:.*${VERSION_CODENAME}-updates" "$DRYRUN_OUT"; then
        log "OK: dry run passed and lists ${VERSION_CODENAME}-updates as allowed (full output: $DRYRUN_OUT)"
    else
        undo_and_exit "dry run did not list ${VERSION_CODENAME}-updates as allowed (see $DRYRUN_OUT)"
    fi
else
    undo_and_exit "unattended-upgrade dry run failed (see $DRYRUN_OUT)"
fi
WOULD="$(grep -m1 'Packages that will be upgraded:' "$DRYRUN_OUT" | sed 's/.*upgraded: //')"
log "Would install on the next run: ${WOULD:-nothing}"
log "DONE: automatic updates now include ${VERSION_CODENAME}-updates and ${VERSION_CODENAME}-security"
exit 0
