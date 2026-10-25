#!/bin/bash
# Script:  fix-crowdsec-decisions-indexing.sh
# Author:  SteelByte
# Date:    2026-10-06
# Purpose: Stops the indexer from rejecting CrowdSec alerts over the field
#          data.crowdsec.alert.decisions, which arrives as a list on ban alerts
#          and as the text "null" on notify-only alerts.
#          Stage 1: adds a small index template that stores that field without
#                   parsing it, then proves it on a throwaway test index.
#          Stage 2: re-sends the 7 rejected Oct 5 alerts through Filebeat using
#                   the Wazuh recovery method, then puts Filebeat back as it was.
# Usage:   sudo bash fix-crowdsec-decisions-indexing.sh

LOG_FILE="/var/log/fix-crowdsec-decisions-indexing.log"
CERT_DIR="/etc/wazuh-indexer/certs"
INDEXER_URL="https://127.0.0.1:9200"
WAZUH_PY="/var/ossec/framework/python/bin/python3"
TEMPLATE_NAME="wazuh-crowdsec-decisions"
TEMPLATE_ORDER="10"
TEMPLATE_PATTERN="wazuh-alerts-4.x-*"
TEST_INDEX="wazuh-alerts-4.x-zz-mapping-test"
DAY_INDEX="wazuh-alerts-4.x-2026.10.05"
MISSING_FILE="/root/wazuh-missing-alerts-2026-10-05.json"
RECOVERY_FILE="/tmp/recovery.json"
MANIFEST="/usr/share/filebeat/module/wazuh/alerts/manifest.yml"
MANIFEST_BAK="/root/manifest.yml.bak-$(date +%Y%m%d-%H%M%S)"
LIVE_PATH="/var/ossec/logs/alerts/alerts.json"
FILEBEAT_LOG="/var/log/filebeat/filebeat"
WAIT_SECONDS="180"

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

api() {
    curl -s -k --cert "$CERT_DIR/admin.pem" --key "$CERT_DIR/admin-key.pem" \
        -H "Content-Type: application/json" "$@"
}

count_docs() {
    api "$INDEXER_URL/$DAY_INDEX/_count" | grep -oE '"count":[0-9]+' | grep -oE '[0-9]+'
}

stage1_fail() {
    log "ERROR: $1"
    api -X DELETE "$INDEXER_URL/$TEST_INDEX" > /dev/null
    api -X DELETE "$INDEXER_URL/_template/$TEMPLATE_NAME" > /dev/null
    log "Test index and the new template removed. Nothing else was changed."
    exit 1
}

restore_filebeat() {
    cp -p "$MANIFEST_BAK" "$MANIFEST"
    rm -f "$RECOVERY_FILE"
    systemctl restart filebeat
    log "Filebeat manifest restored. filebeat: $(systemctl is-active filebeat)"
}

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run with sudo"
    exit 1
fi

for NEEDED in "$CERT_DIR/admin.pem" "$CERT_DIR/admin-key.pem" "$WAZUH_PY" "$MANIFEST" "$MISSING_FILE"; do
    if [ ! -s "$NEEDED" ]; then
        log "ERROR: not found or empty: $NEEDED"
        exit 1
    fi
done

# ---------------- Stage 1: template ----------------
log "=== Stage 1: index template ==="
log "Templates matching wazuh before the change (name, order, patterns):"
api "$INDEXER_URL/_cat/templates/wazuh*?h=name,order,index_patterns" | tee -a "$LOG_FILE"

TEMPLATE_BODY='{"order":'"$TEMPLATE_ORDER"',"index_patterns":["'"$TEMPLATE_PATTERN"'"],"mappings":{"properties":{"data":{"properties":{"crowdsec":{"properties":{"alert":{"properties":{"decisions":{"type":"object","enabled":false}}}}}}}}}}'

if api -X PUT "$INDEXER_URL/_template/$TEMPLATE_NAME" -d "$TEMPLATE_BODY" | grep -q '"acknowledged":true'; then
    log "Template $TEMPLATE_NAME installed (order $TEMPLATE_ORDER)"
else
    stage1_fail "the indexer did not accept the template"
fi

api -X DELETE "$INDEXER_URL/$TEST_INDEX" > /dev/null
if ! api -X PUT "$INDEXER_URL/$TEST_INDEX" | grep -q '"acknowledged":true'; then
    stage1_fail "could not create the test index"
fi

CHECK=$(api "$INDEXER_URL/$TEST_INDEX/_mapping" | "$WAZUH_PY" -c '
import json, sys
props = list(json.load(sys.stdin).values())[0]["mappings"].get("properties", {})
try:
    field = props["data"]["properties"]["crowdsec"]["properties"]["alert"]["properties"]["decisions"]
except KeyError:
    field = {}
ours = field.get("enabled") is False
stock = "agent" in props and "rule" in props and "manager" in props
print("ours=%s stock=%s" % (ours, stock))
')
log "Test index mapping check: $CHECK"
if [ "$CHECK" != "ours=True stock=True" ]; then
    stage1_fail "the new template did not combine with the stock Wazuh template as expected"
fi

if api -X POST "$INDEXER_URL/$TEST_INDEX/_doc" \
    -d '{"data":{"crowdsec":{"alert":{"decisions":[{"type":"ban","duration":"24h"}]}}}}' | grep -q '"result":"created"'; then
    log "PASS: test alert with decisions as a list was accepted"
else
    stage1_fail "test alert with decisions as a list was rejected"
fi

if api -X POST "$INDEXER_URL/$TEST_INDEX/_doc" \
    -d '{"data":{"crowdsec":{"alert":{"decisions":"null"}}}}' | grep -q '"result":"created"'; then
    log "PASS: test alert with decisions as the text null was accepted in the same index"
else
    stage1_fail "test alert with decisions as text was rejected"
fi

api -X DELETE "$INDEXER_URL/$TEST_INDEX" > /dev/null
log "Test index removed. Template stays. It applies to each new daily index from the next one created."

# ---------------- Stage 2: re-send the 7 ----------------
log "=== Stage 2: re-send the rejected Oct 5 alerts ==="

TO_SEND=$(wc -l < "$MISSING_FILE")
BEFORE=$(count_docs)
if ! [[ "$BEFORE" =~ ^[0-9]+$ ]]; then
    log "ERROR: could not read the document count for $DAY_INDEX"
    exit 1
fi
TARGET=$((BEFORE + TO_SEND))

FIRST_ID=$("$WAZUH_PY" -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["id"])' "$MISSING_FILE")
ALREADY=$(api -G "$INDEXER_URL/$DAY_INDEX/_count" --data-urlencode "q=id:\"$FIRST_ID\"" | grep -oE '"count":[0-9]+' | grep -oE '[0-9]+')
if [ "${ALREADY:-0}" -gt 0 ]; then
    log "These alerts are already in the index (count $BEFORE). Not re-sending."
    log "=== Done ==="
    exit 0
fi

if ! grep -qxF "      - $LIVE_PATH" "$MANIFEST"; then
    log "ERROR: the Filebeat manifest does not have the expected alerts.json line. Not touching it."
    exit 1
fi

# The Oct 5 index typed this field as text, so the list is sent as its text form.
"$WAZUH_PY" - "$MISSING_FILE" "$RECOVERY_FILE" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as src, open(sys.argv[2], "w") as out:
    for line in src:
        alert = json.loads(line)
        inner = alert.get("data", {}).get("crowdsec", {}).get("alert", {})
        if "decisions" in inner and not isinstance(inner["decisions"], str):
            inner["decisions"] = json.dumps(inner["decisions"], separators=(",", ":"))
        out.write(json.dumps(alert, separators=(",", ":")) + "\n")
PYEOF

if [ "$(wc -l < "$RECOVERY_FILE")" -ne "$TO_SEND" ]; then
    log "ERROR: recovery file was not written correctly"
    rm -f "$RECOVERY_FILE"
    exit 1
fi

cp -p "$MANIFEST" "$MANIFEST_BAK"
sed -i "s|^      - $LIVE_PATH\$|&\n      - $RECOVERY_FILE|" "$MANIFEST"
log "Manifest backed up to $MANIFEST_BAK and recovery path added"

if systemctl restart filebeat && [ "$(systemctl is-active filebeat)" = "active" ]; then
    log "Filebeat restarted. Waiting up to $WAIT_SECONDS seconds for $TO_SEND alerts (count $BEFORE to $TARGET)"
else
    restore_filebeat
    log "ERROR: Filebeat did not restart with the recovery path"
    exit 1
fi

WAITED=0
NOW="$BEFORE"
while [ "$WAITED" -lt "$WAIT_SECONDS" ]; do
    sleep 5
    WAITED=$((WAITED + 5))
    NOW=$(count_docs)
    if [ "${NOW:-0}" -ge "$TARGET" ]; then
        break
    fi
done

restore_filebeat

AFTER=$(count_docs)
log "Oct 5 index: before $BEFORE, after $AFTER, target $TARGET"

if [ "${AFTER:-0}" -ge "$TARGET" ]; then
    log "RESULT: all $TO_SEND alerts indexed. Oct 5 is complete."
else
    log "ERROR: only $((AFTER - BEFORE)) of $TO_SEND were indexed. Latest rejection reasons:"
    grep -a "Cannot index event" "$FILEBEAT_LOG" | tail -"$TO_SEND" \
        | grep -aoE 'status=[0-9]+\): \{"type":"[a-z_]+","reason":"[^"]{0,200}' \
        | sed 's/ Preview of.*//' | sort | uniq -c | tee -a "$LOG_FILE"
    exit 1
fi

log "=== Done ==="
