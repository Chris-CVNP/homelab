#!/bin/bash
# Script:  factfind-crowdsec-decisions.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Read-only. Shows what shape the field data.crowdsec.alert.decisions
#          takes in the CrowdSec alerts on disk (text, list, object, absent),
#          and how each October index has mapped it. Explains why the indexer
#          rejects some CrowdSec ban alerts.
# Usage:   sudo bash factfind-crowdsec-decisions.sh

LOG_FILE="/var/log/factfind-crowdsec-decisions.log"
CERT_DIR="/etc/wazuh-indexer/certs"
ALERT_DIR="/var/ossec/logs/alerts"
INDEX_PATTERN="wazuh-alerts-4.x-2026.10.*"
FIELD_PATTERN="data.crowdsec.alert.decisions*"
INDEXER_URL="https://127.0.0.1:9200"
WAZUH_PY="/var/ossec/framework/python/bin/python3"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

for NEEDED in "$CERT_DIR/admin.pem" "$CERT_DIR/admin-key.pem" "$ALERT_DIR/alerts.json" "$WAZUH_PY"; do
    if [ ! -e "$NEEDED" ]; then
        log "ERROR: not found: $NEEDED"
        exit 1
    fi
done

log "=== Shape of the decisions field in CrowdSec alerts on disk (October) ==="

"$WAZUH_PY" - "$ALERT_DIR" <<'PYEOF' | tee -a "$LOG_FILE"
import collections, glob, gzip, json, os, sys

alert_dir = sys.argv[1]
files = sorted(glob.glob(os.path.join(alert_dir, "2026", "Oct", "ossec-alerts-*.json.gz")))
files.append(os.path.join(alert_dir, "alerts.json"))

counts = collections.Counter()
previews = {}

def shape_of(value):
    if value is None:
        return "null"
    if isinstance(value, str):
        return "text"
    if isinstance(value, list):
        kinds = sorted({type(x).__name__ for x in value}) or ["empty"]
        return "list of " + "/".join(kinds)
    if isinstance(value, dict):
        return "object"
    return type(value).__name__

for path in files:
    opener = gzip.open if path.endswith(".gz") else open
    label = os.path.basename(path).replace("ossec-alerts-", "Oct ").replace(".json.gz", "")
    if label == "alerts.json":
        label = "today"
    with opener(path, "rt", errors="replace") as fh:
        for line in fh:
            if '"crowdsec"' not in line:
                continue
            try:
                alert = json.loads(line)
            except ValueError:
                continue
            cs = alert.get("data", {}).get("crowdsec") if isinstance(alert.get("data"), dict) else None
            if not isinstance(cs, dict):
                continue
            inner = cs.get("alert")
            if not isinstance(inner, dict):
                shape = "no alert object"
            elif "decisions" not in inner:
                shape = "absent"
            else:
                shape = shape_of(inner["decisions"])
                if shape == "text" and shape not in previews:
                    previews[shape] = inner["decisions"][:80]
            counts[(label, str(alert.get("rule", {}).get("id")), shape)] += 1

if not counts:
    print("No CrowdSec alerts found on disk.")
for (label, rule, shape), n in sorted(counts.items()):
    print("%-7s rule %-7s decisions is %-22s x %d" % (label, rule, shape, n))
for shape, text in previews.items():
    print("Example of a %s value (first 80 characters): %s" % (shape, text))
PYEOF

log "=== How each October index mapped the decisions field ==="

TMP_MAP="$(mktemp)"
if curl -s -k --cert "$CERT_DIR/admin.pem" --key "$CERT_DIR/admin-key.pem" \
    "$INDEXER_URL/$INDEX_PATTERN/_mapping/field/$FIELD_PATTERN" -o "$TMP_MAP"; then
    "$WAZUH_PY" - "$TMP_MAP" <<'PYEOF' | tee -a "$LOG_FILE"
import json, sys

with open(sys.argv[1]) as fh:
    data = json.load(fh)

for index in sorted(data):
    fields = data[index].get("mappings", {})
    if not fields:
        print("%s: field not mapped (no CrowdSec alert that day)" % index)
        continue
    parts = []
    for name in sorted(fields):
        mapping = fields[name].get("mapping", {})
        kind = next(iter(mapping.values()), {}).get("type", "?")
        parts.append("%s=%s" % (name.replace("data.crowdsec.alert.", ""), kind))
    shown = ", ".join(parts[:6]) + (" ... (%d fields)" % len(parts) if len(parts) > 6 else "")
    print("%s: %s" % (index, shown))
PYEOF
else
    log "ERROR: could not query the indexer"
    rm -f "$TMP_MAP"
    exit 1
fi

rm -f "$TMP_MAP"
log "=== Done ==="
