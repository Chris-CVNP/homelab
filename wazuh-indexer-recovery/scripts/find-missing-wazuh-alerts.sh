#!/bin/bash
# Script:  find-missing-wazuh-alerts.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Read-only against Wazuh. Finds which alerts in one day's on-disk
#          alert file are absent from that day's index, prints a summary of
#          each (no log contents), and saves the full lines to a root-only file.
# Usage:   sudo bash find-missing-wazuh-alerts.sh

LOG_FILE="/var/log/find-missing-wazuh-alerts.log"
CERT_DIR="/etc/wazuh-indexer/certs"
ALERT_FILE="/var/ossec/logs/alerts/2026/Oct/ossec-alerts-05.json.gz"
INDEX="wazuh-alerts-4.x-2026.10.05"
INDEXER_URL="https://127.0.0.1:9200"
WAZUH_PY="/var/ossec/framework/python/bin/python3"
OUT_FILE="/root/wazuh-missing-alerts-2026-10-05.json"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

for NEEDED in "$CERT_DIR/admin.pem" "$CERT_DIR/admin-key.pem" "$ALERT_FILE" "$WAZUH_PY"; do
    if [ ! -e "$NEEDED" ]; then
        log "ERROR: not found: $NEEDED"
        exit 1
    fi
done

TMP_IDS="$(mktemp)"

if curl -s -k --cert "$CERT_DIR/admin.pem" --key "$CERT_DIR/admin-key.pem" \
    "$INDEXER_URL/$INDEX/_search?size=10000&_source=id&filter_path=hits.hits._source.id" \
    -o "$TMP_IDS"; then
    log "Indexed alert IDs fetched from $INDEX"
else
    log "ERROR: could not query the indexer"
    rm -f "$TMP_IDS"
    exit 1
fi

log "=== Alerts on disk that are not in the index ==="

"$WAZUH_PY" - "$TMP_IDS" "$ALERT_FILE" "$OUT_FILE" <<'PYEOF' | tee -a "$LOG_FILE"
import gzip, json, os, sys

ids_path, alert_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]

with open(ids_path) as fh:
    hits = json.load(fh).get("hits", {}).get("hits", [])
indexed = {h["_source"]["id"] for h in hits if "id" in h.get("_source", {})}
print("Indexed IDs read: %d" % len(indexed))

missing = 0
unreadable = 0
with gzip.open(alert_path, "rt", errors="replace") as src, open(out_path, "w") as out:
    for line in src:
        try:
            alert = json.loads(line)
        except ValueError:
            unreadable += 1
            print("UNREADABLE LINE: %d bytes (not valid JSON)" % len(line))
            out.write(line)
            continue
        if alert.get("id") in indexed:
            continue
        missing += 1
        rule = alert.get("rule", {})
        data = alert.get("data", {})
        keys = ",".join(sorted(data.keys())) if isinstance(data, dict) else "(none)"
        print("MISSING %d: time=%s rule=%s level=%s agent=%s decoder=%s bytes=%d" % (
            missing, alert.get("timestamp"), rule.get("id"), rule.get("level"),
            alert.get("agent", {}).get("name"), alert.get("decoder", {}).get("name"), len(line)))
        print("   description: %s" % str(rule.get("description"))[:120])
        print("   data fields: %s" % (keys or "(none)"))
        out.write(line)

os.chmod(out_path, 0o600)
print("Total missing: %d, unreadable lines: %d" % (missing, unreadable))
PYEOF

rm -f "$TMP_IDS"
log "Full lines saved to $OUT_FILE (root only)"
log "=== Done ==="
