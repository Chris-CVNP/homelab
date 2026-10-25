#!/bin/bash
# wazuh-stack-upgrade.sh  Author: SteelByte  Date: 2026-10-15
# Upgrades the all-in-one Wazuh stack on VM 202 (indexer, manager, filebeat, dashboard)
# from [version] to [version], following the Wazuh central components upgrade guide.
# Rollback point: VM 202 snapshot pre-wazuh-[version] taken on the R320 before this runs.
TARGET="[version]"; FB_MODULE="0.5"; STAMP=$(date +%Y%m%d-%H%M%S)
BK="/root/wazuh-upgrade-$STAMP"; LOG="/var/log/wazuh-upgrade-[version].log"
IDX="https://127.0.0.1:****"; CERTS="/etc/wazuh-indexer/certs"
REPO="/etc/apt/sources.list.d/wazuh.list"; MOD="/usr/share/filebeat/module/wazuh"
PKGS="wazuh-indexer wazuh-manager wazuh-dashboard filebeat"
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
APTI="apt-get install -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }
fail() { log "FAIL $*"; log "Backups: $BK  Rollback: restore VM 202 snapshot pre-wazuh-[version] on the R320"; exit 1; }
cleanup() { apt-mark hold $PKGS >/dev/null 2>&1; sed -i 's/^deb /#deb /' "$REPO"; apt-get update -qq >/dev/null 2>&1; log "packages held again, Wazuh repo disabled again"; }
api() { curl -sk --cert "$CERTS/admin.pem" --key "$CERTS/admin-key.pem" "$@"; }
health() { api "$IDX/_cluster/health" | grep -o '"status":"[a-z]*"' | cut -d'"' -f4; }
wait_health() { for i in $(seq 1 72); do case "$(health)" in green|yellow) return 0;; esac; sleep 5; done; return 1; }
wait_active() { for i in $(seq 1 36); do systemctl is-active --quiet "$1" && return 0; sleep 5; done; return 1; }

if [ "$(id -u)" -ne 0 ]; then echo "run with sudo"; exit 1; fi
log "=== Wazuh upgrade to $TARGET started ==="
# --- pre-checks
CUR=$(dpkg-query -W -f='${Version}' wazuh-manager 2>/dev/null)
if [[ "$CUR" == ${TARGET}-* ]]; then log "manager already $CUR, nothing to do"; exit 0; fi
if [[ "$CUR" != [version]-* ]]; then fail "manager is $CUR, expected [version]"; fi
if [ "$(health)" != "green" ] && [ "$(health)" != "yellow" ]; then fail "indexer not answering with the admin certificate (health: $(health))"; fi
FREE=$(df -Pm / | awk 'NR==2{print $4}'); if [ "$FREE" -lt 4096 ]; then fail "only ${FREE} MB free on /"; fi
trap cleanup EXIT
sed -i 's/^#deb /deb /' "$REPO" && apt-get update -qq >/dev/null 2>&1 || fail "apt update with Wazuh repo"
for p in wazuh-indexer wazuh-manager wazuh-dashboard; do
  v=$(apt-cache madison "$p" | awk '{print $3}' | grep "^${TARGET}-" | head -1)
  if [ -z "$v" ]; then fail "$p $TARGET not in repo"; fi
  eval "V_${p#wazuh-}=$v"; log "$p will install $v"
done
# --- backups
mkdir -p "$BK" && cp -a /var/ossec/etc "$BK/ossec-etc" && cp -a /var/ossec/integrations "$BK/integrations" \
 && cp -a /etc/filebeat "$BK/filebeat-etc" && cp -a "$MOD" "$BK/filebeat-module-wazuh" \
 && cp -a /etc/wazuh-indexer/jvm.options /etc/wazuh-indexer/opensearch.yml /etc/wazuh-dashboard/opensearch_dashboards.yml "$BK/" \
 || fail "backups"
api "$IDX/_template/wazuh-crowdsec-decisions" > "$BK/template-wazuh-crowdsec-decisions.json"
log "backups saved to $BK"
# --- prepare (guide: stop filebeat and dashboard, back up security config, primaries only, flush, stop manager)
systemctl stop filebeat wazuh-dashboard
/usr/share/wazuh-indexer/bin/indexer-security-init.sh --options "-backup /etc/wazuh-indexer/opensearch-security -icl -nhnv" >> "$LOG" 2>&1 || fail "security config backup"
cp -a /etc/wazuh-indexer/opensearch-security "$BK/opensearch-security"
api -X PUT "$IDX/_cluster/settings" -H 'Content-Type: application/json' -d '{"persistent":{"cluster.routing.allocation.enable":"primaries"}}' | grep -q '"acknowledged":true' || fail "set allocation primaries"
api -X POST "$IDX/_flush" | grep -q '"failed":0' || fail "flush"
systemctl stop wazuh-manager; log "prepared: filebeat, dashboard, manager stopped; allocation primaries; flushed"
# --- indexer
apt-mark unhold $PKGS >/dev/null
systemctl stop wazuh-indexer
cp /etc/wazuh-indexer/jvm.options /etc/wazuh-indexer/jvm.options.old
$APTI wazuh-indexer="$V_indexer" >> "$LOG" 2>&1 || fail "indexer install"
systemctl daemon-reload; systemctl enable wazuh-indexer >/dev/null 2>&1; systemctl start wazuh-indexer
wait_health || fail "indexer did not come back"
/usr/share/wazuh-indexer/bin/indexer-security-init.sh >> "$LOG" 2>&1 || fail "security config apply"
api -X PUT "$IDX/_cluster/settings" -H 'Content-Type: application/json' -d '{"persistent":{"cluster.routing.allocation.enable":"all"}}' | grep -q '"acknowledged":true' || fail "set allocation all"
wait_health || fail "cluster health after allocation"
log "indexer upgraded, health $(health)"
# --- manager (ossec.conf and local rules are kept by the package)
$APTI wazuh-manager="$V_manager" >> "$LOG" 2>&1 || fail "manager install"
systemctl daemon-reload; systemctl enable wazuh-manager >/dev/null 2>&1; systemctl start wazuh-manager
wait_active wazuh-manager || fail "manager did not start"
log "manager upgraded"
# --- filebeat (module, template, package, setup)
curl -sf "https://packages.wazuh.com/4.x/filebeat/wazuh-filebeat-${FB_MODULE}.tar.gz" | tar -xz -C /usr/share/filebeat/module || fail "filebeat module download"
for f in $(cd "$BK/filebeat-module-wazuh" && find . -type f); do
  if ! cmp -s "$BK/filebeat-module-wazuh/$f" "$MOD/$f"; then log "module file differs, kept the existing one: $f"; diff "$BK/filebeat-module-wazuh/$f" "$MOD/$f" >> "$LOG"; cp -a "$BK/filebeat-module-wazuh/$f" "$MOD/$f"; fi
done
curl -sf -o /tmp/wazuh-template.json "https://raw.githubusercontent.com/wazuh/wazuh/v${TARGET}/extensions/elasticsearch/7.x/wazuh-template.json" \
 && python3 -m json.tool /tmp/wazuh-template.json >/dev/null && mv /tmp/wazuh-template.json /etc/filebeat/wazuh-template.json && chmod go+r /etc/filebeat/wazuh-template.json || fail "alerts template download"
cp /etc/filebeat/filebeat.yml /etc/filebeat/filebeat.yml.old
$APTI filebeat >> "$LOG" 2>&1 || fail "filebeat install"
cp /etc/filebeat/filebeat.yml.old /etc/filebeat/filebeat.yml
systemctl daemon-reload; systemctl enable filebeat >/dev/null 2>&1; systemctl start filebeat
filebeat setup --pipelines >> "$LOG" 2>&1 || fail "filebeat setup pipelines"
filebeat setup --index-management -E output.logstash.enabled=false >> "$LOG" 2>&1 || fail "filebeat setup index-management"
wait_active filebeat || fail "filebeat did not start"
log "filebeat updated"
# --- dashboard
cp /etc/wazuh-dashboard/opensearch_dashboards.yml /etc/wazuh-dashboard/opensearch_dashboards.yml.old
$APTI wazuh-dashboard="$V_dashboard" >> "$LOG" 2>&1 || fail "dashboard install"
systemctl daemon-reload; systemctl enable wazuh-dashboard >/dev/null 2>&1; systemctl start wazuh-dashboard
wait_active wazuh-dashboard || fail "dashboard did not start"
for f in /etc/wazuh-indexer/jvm.options /etc/wazuh-dashboard/opensearch_dashboards.yml /etc/filebeat/filebeat.yml; do
  [ -f "$f.dpkg-dist" ] && { log "new package default saved as $f.dpkg-dist (kept current file), differences:"; diff "$f" "$f.dpkg-dist" | tee -a "$LOG"; }
done
# --- verify
sleep 60
log "--- verification"
for p in $PKGS; do log "$p $(dpkg-query -W -f='${Version}' $p)  $(systemctl is-active ${p})"; done
log "cluster health: $(health)"
api "$IDX/_template/wazuh-crowdsec-decisions" | grep -q '"order":10' && log "custom template wazuh-crowdsec-decisions present" || log "WARN custom template wazuh-crowdsec-decisions missing (copy in $BK)"
log "dashboard HTTPS answer: $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1/)"
/var/ossec/bin/wazuh-control info | grep VERSION | tee -a "$LOG"
/var/ossec/bin/agent_control -l | tee -a "$LOG"
for p in wazuh-indexer wazuh-manager wazuh-dashboard; do [[ "$(dpkg-query -W -f='${Version}' $p)" == ${TARGET}-* ]] || fail "$p not at $TARGET"; done
log "RESULT: WAZUH STACK UPGRADED TO $TARGET"
