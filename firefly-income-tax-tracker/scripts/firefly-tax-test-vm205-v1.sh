#!/bin/bash
# ==========================================================
# Script:  firefly-tax-test-vm205-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 205, run as root
# Purpose: End-to-end tests for the tax set-aside checker.
#          create   : temporary asset account + $1,000 Business
#                     Income deposit, then run the check (expect
#                     exactly one push)
#          failtest : stop Firefly III, run the check twice
#                     (expect one push), start it, run again
#                     (logged "working again", no push)
#          cleanup  : delete the test deposit and test account
#          Never prints the API token.
# ==========================================================

MODE="$1"
API="https://10.10.50.205/api/v1"
CA="/home/****/firefly-caddy-root.crt"
TOKEN_FILE="/root/firefly-api-token"
HDR="/root/.ff-auth-header"
IDS="/root/firefly-tax-test.ids"
EVENTS="/var/log/firefly-tax/events.json"
TEST_ACCOUNT="TEST Set-aside Checking"
LOG_FILE="/root/firefly-tax-test-$(date +%Y%m%d-%H%M%S).log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

api() {
    curl -s --cacert "$CA" -H @"$HDR" -H 'Accept: application/json' -H 'Content-Type: application/json' "$@"
}

run_check() {
    systemctl start firefly-tax-setaside.service
    log "Check ran. Last event line:"
    tail -n 1 "$EVENTS" | tee -a "$LOG_FILE"
}

if [ "$MODE" != "create" ] && [ "$MODE" != "failtest" ] && [ "$MODE" != "cleanup" ]; then
    echo "Usage: $0 create | failtest | cleanup"
    exit 1
fi
install -m 600 /dev/null "$HDR"
printf 'Authorization: Bearer %s\n' "$(cat "$TOKEN_FILE")" > "$HDR"
trap 'rm -f "$HDR"' EXIT

if [ "$MODE" = "create" ]; then
    if [ -e "$IDS" ]; then
        log "ERROR: $IDS exists, test data already created. Run cleanup first."
        exit 1
    fi
    ACC=$(api -X POST -d "{\"name\":\"$TEST_ACCOUNT\",\"type\":\"asset\",\"account_role\":\"defaultAsset\"}" "$API/accounts" | \
          python3 -c 'import json,sys;print(json.load(sys.stdin)["data"]["id"])' 2>/dev/null)
    if [ -n "$ACC" ]; then
        log "Test account created (id $ACC)"
    else
        log "ERROR: test account not created"
        exit 1
    fi
    BODY=$(python3 -c 'import json,sys,datetime;print(json.dumps({"error_if_duplicate_hash":False,"apply_rules":False,"transactions":[{"type":"deposit","date":datetime.date.today().isoformat(),"amount":"1000.00","description":"TEST tax set-aside","source_name":"TEST Client","destination_id":sys.argv[1],"category_name":"Business Income"}]}))' "$ACC")
    GRP=$(api -X POST -d "$BODY" "$API/transactions" | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"]["id"])' 2>/dev/null)
    if [ -n "$GRP" ]; then
        printf 'ACCOUNT=%s\nGROUP=%s\n' "$ACC" "$GRP" > "$IDS"
        log "Test deposit of 1000.00 in Business Income created (group $GRP)"
    else
        printf 'ACCOUNT=%s\nGROUP=\n' "$ACC" > "$IDS"
        log "ERROR: test deposit not created (account id saved for cleanup)"
        exit 1
    fi
    run_check
    log "Expect one push: received \$1,000.00, federal \$****, MN \$****"
elif [ "$MODE" = "failtest" ]; then
    if docker stop firefly_iii_core >/dev/null; then
        log "Firefly III core stopped"
    else
        log "ERROR: could not stop firefly_iii_core"
        exit 1
    fi
    run_check
    run_check
    log "Expect exactly one failure push from the two runs above"
    if docker start firefly_iii_core >/dev/null; then
        log "Firefly III core started, waiting for it"
    else
        log "ERROR: could not start firefly_iii_core"
        exit 1
    fi
    for _ in $(seq 1 30); do
        if [ "$(curl -s --cacert "$CA" -o /dev/null -w '%{http_code}' https://10.10.50.205/)" = "302" ]; then
            break
        fi
        sleep 5
    done
    run_check
    log "Expect a 'recovered' line above and no push for it"
else
    if [ ! -e "$IDS" ]; then
        log "ERROR: $IDS not found, nothing to clean up"
        exit 1
    fi
    ACC=$(grep '^ACCOUNT=' "$IDS" | cut -d= -f2)
    GRP=$(grep '^GROUP=' "$IDS" | cut -d= -f2)
    if [ -n "$GRP" ]; then
        CODE=$(api -o /dev/null -w '%{http_code}' -X DELETE "$API/transactions/$GRP")
        log "Delete test deposit (group $GRP): HTTP $CODE (200 or 204 means deleted)"
    fi
    CODE=$(api -o /dev/null -w '%{http_code}' -X DELETE "$API/accounts/$ACC")
    log "Delete test account (id $ACC): HTTP $CODE (200 or 204 means deleted)"
    if [ "$CODE" = "204" ] || [ "$CODE" = "200" ]; then
        rm -f "$IDS"
        log "Cleanup done"
    else
        log "ERROR: account not deleted; $IDS kept"
        exit 1
    fi
fi
log "DONE. Log: $LOG_FILE"
