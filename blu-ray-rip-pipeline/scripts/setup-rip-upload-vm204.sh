#!/bin/bash
#
# Script:   setup-rip-upload-vm204.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Stage A on VM 204: the receiving side of desktop rip uploads.
#           1. Lays out /srv/scratch: drop (SFTP jail), drop/incoming
#              (uploads), drop/results (verify answers), verified, work.
#           2. Creates user ****: SFTP only, jailed in /srv/scratch/drop,
#              no shell, no terminal, no forwarding.
#           3. Adds the sshd Match block, checks sshd -t, checks that
#              **** is unaffected, reloads ssh. Restores on failure.
#           4. Installs rip-verify.sh plus a systemd path unit. When a job
#              manifest lands in incoming, every file is checked by size
#              and SHA-256 against the desktop's values. Pass: files move to
#              /srv/scratch/verified/<job> and results/<job>.ok is written.
#              Fail: the bad copies are deleted and results/<job>.bad is
#              written, so the desktop keeps its files and can resend.
# Usage:    sudo bash ~/setup-rip-upload-vm204.sh    (run on VM 204)
#           Needs ~/****.pub copied from the desktop first.
#

# ---------------- Variables ----------------
EXPECTED_HOST="RipEncode-01"
DROP_USER="****"
WORK_USER="****"
PUBKEY_IN="/home/****/****.pub"
SCRATCH="/srv/scratch"
DROP_DIR="/srv/scratch/drop"
VERIFIED_DIR="/srv/scratch/verified"
WORK_DIR="/srv/scratch/work"
SSHD_DROPIN="/etc/ssh/sshd_config.d/50-****.conf"
VERIFY_SCRIPT="/usr/local/sbin/rip-verify.sh"
UNIT_DIR="/etc/systemd/system"
EVENT_DIR="/var/log/homelab-rip"
LOG_FILE="/var/log/setup-rip-upload-vm204.log"

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    exit 1
}

# ---------------- Pre-checks ----------------
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo."
    exit 1
fi
if [ "$(hostname)" != "$EXPECTED_HOST" ]; then
    echo "ERROR: this is $(hostname), not $EXPECTED_HOST. Nothing was changed."
    exit 1
fi
if ! mountpoint -q "$SCRATCH"; then
    fail "$SCRATCH is not mounted. Nothing was changed."
fi
if [ ! -f "$PUBKEY_IN" ] || ! grep -q '^ssh-ed25519 ' "$PUBKEY_IN" || ! ssh-keygen -l -f "$PUBKEY_IN" > /dev/null 2>&1; then
    fail "$PUBKEY_IN is missing or not an ed25519 public key. Nothing was changed."
fi

# ---------------- 1. Folder layout ----------------
# The SFTP jail and every folder above it must be root-owned and not
# writable by group or others, or sshd refuses the login.
chown root:root "$SCRATCH" && chmod 755 "$SCRATCH" || fail "could not set $SCRATCH to root:root 755"
install -d -m 755 -o root -g root "$DROP_DIR"
if ! id "$DROP_USER" > /dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /incoming --shell /usr/sbin/nologin "$DROP_USER" \
        || fail "could not create $DROP_USER"
fi
# '*' = no password at all (key only). The default '!' marks the account
# locked, and sshd refuses key logins to locked accounts.
usermod -p '*' "$DROP_USER" || fail "could not set $DROP_USER to key-only"
install -d -m 750 -o "$DROP_USER" -g "$DROP_USER" "$DROP_DIR/incoming"
install -d -m 750 -o root -g "$DROP_USER" "$DROP_DIR/results"
install -d -m 750 -o "$WORK_USER" -g "$WORK_USER" "$VERIFIED_DIR"
install -d -m 750 -o "$WORK_USER" -g "$WORK_USER" "$WORK_DIR"
install -d -m 750 -o root -g root "$EVENT_DIR"
log "OK 1: $SCRATCH root:root 755, jail $DROP_DIR, incoming and results, verified and work for $WORK_USER"

# ---------------- 2. **** key ----------------
install -d -m 755 -o root -g root /etc/ssh/authorized_keys.d
printf 'restrict %s\n' "$(awk '{print $1, $2}' "$PUBKEY_IN")" > "/etc/ssh/authorized_keys.d/$DROP_USER"
chmod 644 "/etc/ssh/authorized_keys.d/$DROP_USER"
if ! ssh-keygen -l -f "/etc/ssh/authorized_keys.d/$DROP_USER" > /dev/null 2>&1; then
    fail "the **** key file did not verify"
fi
log "OK 2: $DROP_USER key $(ssh-keygen -l -f "/etc/ssh/authorized_keys.d/$DROP_USER" | awk '{print $2}') installed with restrict"

# ---------------- 3. sshd Match block ----------------
T_WORK_BEFORE="$(sshd -T -C "user=$WORK_USER,host=desktop,addr=10.10.65.11")"
BACKUP=""
if [ -f "$SSHD_DROPIN" ]; then
    BACKUP="$SSHD_DROPIN.bak-$(date '+%Y%m%d-%H%M%S')"
    cp -p "$SSHD_DROPIN" "$BACKUP"
fi
cat > "$SSHD_DROPIN" <<EOF
# Stage A rip uploads (SteelByte). **** can only use SFTP inside $DROP_DIR.
Match User $DROP_USER
    AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u
    ChrootDirectory $DROP_DIR
    ForceCommand internal-sftp -u 0027
    AllowTcpForwarding no
    AllowAgentForwarding no
    X11Forwarding no
    PermitTTY no
EOF
chmod 644 "$SSHD_DROPIN"
restore_sshd() {
    if [ -n "$BACKUP" ]; then cp -p "$BACKUP" "$SSHD_DROPIN"; else rm -f "$SSHD_DROPIN"; fi
}
if ! sshd -t; then
    restore_sshd
    fail "sshd -t rejected the new config, $SSHD_DROPIN restored"
fi
T_DROP="$(sshd -T -C "user=$DROP_USER,host=desktop,addr=10.10.65.11")"
T_WORK="$(sshd -T -C "user=$WORK_USER,host=desktop,addr=10.10.65.11")"
if ! printf '%s\n' "$T_DROP" | grep -qx "chrootdirectory $DROP_DIR" \
   || ! printf '%s\n' "$T_DROP" | grep -qx "forcecommand internal-sftp -u 0027"; then
    restore_sshd
    fail "sshd -T does not show the jail for $DROP_USER, $SSHD_DROPIN restored"
fi
if [ "$T_WORK" != "$T_WORK_BEFORE" ]; then
    restore_sshd
    fail "the Match block changed $WORK_USER's effective sshd settings, $SSHD_DROPIN restored"
fi
if systemctl is-active --quiet ssh; then
    systemctl reload ssh || { restore_sshd; systemctl reload ssh; fail "ssh reload failed, $SSHD_DROPIN restored"; }
fi
log "OK 3: sshd jail for $DROP_USER active, $WORK_USER effective sshd settings identical to before"

# ---------------- 4. Verifier and path unit ----------------
cat > "$VERIFY_SCRIPT" <<'EOF'
#!/bin/bash
#
# Script:   rip-verify.sh
# Author:   SteelByte
# Date:     2026-10-30
# Purpose:  Check every desktop upload job in /srv/scratch/drop/incoming.
#           A job is <job>.json (written last by the desktop) listing each
#           uploaded file with its size and SHA-256. All match: files move
#           to /srv/scratch/verified/<job>/ and results/<job>.ok is written.
#           Any mismatch or missing file: that job's uploads are deleted and
#           results/<job>.bad says why. Started by rip-verify.path.
# Usage:    rip-verify.sh    (run by systemd as root)
#

# ---------------- Variables ----------------
INCOMING="/srv/scratch/drop/incoming"
RESULTS="/srv/scratch/drop/results"
VERIFIED="/srv/scratch/verified"
WORK_USER="****"
DROP_GROUP="****"
EVENT_FILE="/var/log/homelab-rip/rip.json"
LOG_FILE="/var/log/rip-verify.log"
RESULT_KEEP_DAYS=7

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

event() {
    printf '{"homelab_rip":{"host":"%s","job":"%s","stage":"verify","status":"%s","detail":"%s"}}\n' \
        "$(hostname)" "$1" "$2" "$(printf '%s' "$3" | tr -d '"\\' | tr '\n' ' ')" >> "$EVENT_FILE"
}

result() {
    local job="$1" status="$2" detail="$3"
    printf '%s\n%s\n' "$status" "$detail" > "$RESULTS/$job.$status.tmp"
    chown root:"$DROP_GROUP" "$RESULTS/$job.$status.tmp"
    chmod 640 "$RESULTS/$job.$status.tmp"
    mv -f "$RESULTS/$job.$status.tmp" "$RESULTS/$job.$status"
}

# ---------------- Main ----------------
find "$RESULTS" -maxdepth 1 -type f -mtime +"$RESULT_KEEP_DAYS" -delete 2>/dev/null
# Uploads left over from an interrupted send (no manifest ever arrived)
find "$INCOMING" -maxdepth 1 -type f -name '*.part' -mmin +1440 -delete 2>/dev/null
for MANIFEST in "$INCOMING"/*.json; do
    [ -e "$MANIFEST" ] || continue
    JOB="$(basename "$MANIFEST" .json)"
    if ! printf '%s' "$JOB" | grep -qE '^[0-9]{8}-[0-9]{6}$'; then
        log "BAD: $MANIFEST has an unexpected name, deleted"
        rm -f -- "$MANIFEST"
        continue
    fi
    # One line per file: name<TAB>size<TAB>sha256 (python3 validates the JSON)
    LIST="$(python3 -I - "$MANIFEST" <<'PY'
import json, re, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8-sig"))
    files = data["files"]
    assert isinstance(files, list) and files
    for f in files:
        name, size, sha = f["upload"], int(f["size"]), str(f["sha256"]).lower()
        assert re.fullmatch(r"[0-9]{8}-[0-9]{6}-[0-9]{2}\.mkv", name)
        assert re.fullmatch(r"[0-9a-f]{64}", sha) and size > 0
        print(f"{name}\t{size}\t{sha}")
except Exception as e:
    print(f"ERROR\t{e}", file=sys.stderr)
    sys.exit(1)
PY
)"
    if [ $? -ne 0 ] || [ -z "$LIST" ]; then
        result "$JOB" bad "manifest unreadable or invalid"
        rm -f -- "$INCOMING/$JOB"-*.mkv "$INCOMING/$JOB"-*.part "$MANIFEST"
        event "$JOB" failed "manifest unreadable or invalid"
        log "BAD: $JOB manifest invalid, uploads deleted"
        continue
    fi
    REASON=""
    while IFS=$'\t' read -r NAME SIZE SHA; do
        F="$INCOMING/$NAME"
        if [ ! -f "$F" ]; then REASON="$NAME missing"; break; fi
        ACTUAL_SIZE="$(stat -c %s "$F")"
        if [ "$ACTUAL_SIZE" != "$SIZE" ]; then REASON="$NAME size $ACTUAL_SIZE, desktop says $SIZE"; break; fi
        ACTUAL_SHA="$(sha256sum "$F" | awk '{print $1}')"
        if [ "$ACTUAL_SHA" != "$SHA" ]; then REASON="$NAME SHA-256 does not match"; break; fi
    done <<< "$LIST"
    COUNT="$(printf '%s\n' "$LIST" | wc -l)"
    if [ -n "$REASON" ]; then
        rm -f -- "$INCOMING/$JOB"-*.mkv "$INCOMING/$JOB"-*.part "$MANIFEST"
        result "$JOB" bad "$REASON"
        event "$JOB" failed "$REASON"
        log "BAD: $JOB $REASON, uploads deleted, desktop keeps its copy"
        continue
    fi
    DEST="$VERIFIED/$JOB"
    mkdir -p "$DEST"
    while IFS=$'\t' read -r NAME SIZE SHA; do
        mv -f -- "$INCOMING/$NAME" "$DEST/$NAME"
    done <<< "$LIST"
    mv -f -- "$MANIFEST" "$DEST/job.json"
    chown -R "$WORK_USER:$WORK_USER" "$DEST"
    result "$JOB" ok "$COUNT file(s) verified by size and SHA-256"
    event "$JOB" ok "$COUNT file(s) verified by size and SHA-256"
    log "OK: $JOB $COUNT file(s) verified, moved to $DEST"
done
exit 0
EOF
chmod 750 "$VERIFY_SCRIPT"
bash -n "$VERIFY_SCRIPT" || fail "$VERIFY_SCRIPT has a syntax error"
cat > "$UNIT_DIR/rip-verify.path" <<EOF
[Unit]
Description=Start rip-verify when a desktop upload manifest arrives

[Path]
PathExistsGlob=$DROP_DIR/incoming/*.json
Unit=rip-verify.service

[Install]
WantedBy=multi-user.target
EOF
cat > "$UNIT_DIR/rip-verify.service" <<EOF
[Unit]
Description=Verify desktop rip uploads by size and SHA-256

[Service]
Type=oneshot
ExecStart=$VERIFY_SCRIPT
Nice=5
EOF
systemctl daemon-reload
systemctl enable --now rip-verify.path > /dev/null 2>&1 || fail "rip-verify.path did not start"
systemctl is-active --quiet rip-verify.path || fail "rip-verify.path is not active"
rm -f "$PUBKEY_IN"
log "OK 4: $VERIFY_SCRIPT installed, rip-verify.path watching $DROP_DIR/incoming"
log "DONE: Stage A receiving side ready on VM 204."
exit 0
