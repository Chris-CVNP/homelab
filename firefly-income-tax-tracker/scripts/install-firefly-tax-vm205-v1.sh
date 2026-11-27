#!/bin/bash
# ==========================================================
# Script:  install-firefly-tax-vm205-v1.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 205, run as root
# Purpose: Install the tax set-aside checker: 2026 rates file,
#          personal.conf template, calculator (Python core plus
#          Week 06 bash wrapper), personal-values setter,
#          systemd service and 5 minute timer (not started until
#          personal.conf is filled), the Estimated Tax Federal /
#          Estimated Tax MN categories in Firefly III, and the
#          Wazuh agent reading the event file. Prints no secrets.
# ==========================================================

EXPECTED_HOST="****-accounting"
CONF_DIR="/etc/firefly-tax"
SBIN="/usr/local/sbin"
LOG_DIR="/var/log/firefly-tax"
STATE_DIR="/var/lib/firefly-tax"
OSSEC_CONF="/var/ossec/etc/ossec.conf"
API="https://10.10.50.205/api/v1"
CA="/home/****/firefly-caddy-root.crt"
TOKEN_FILE="/root/firefly-api-token"
STAMP="$(date +%Y%m%d-%H%M%S)"
BK="/root/firefly-tax-backup-$STAMP"
LOG_FILE="/root/install-firefly-tax-$STAMP.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

fail() {
    log "ERROR: $1"
    log "FAILED. Log: $LOG_FILE"
    exit 1
}

log "=== Pre-checks ==="
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root"
    exit 1
fi
if [ "$(hostname | tr '[:upper:]' '[:lower:]')" != "$EXPECTED_HOST" ]; then
    fail "this is $(hostname), not VM 205. Nothing changed."
fi
if [ ! -s "$TOKEN_FILE" ] || [ ! -s "$CA" ]; then
    fail "API token or Caddy root certificate missing. Nothing changed."
fi
if [ -e "$SBIN/firefly-tax-setaside.py" ]; then
    fail "tax set-aside already installed. Nothing changed."
fi
mkdir -p "$BK" "$CONF_DIR" "$LOG_DIR" "$STATE_DIR"
chmod 700 "$CONF_DIR" "$STATE_DIR"
touch "$LOG_DIR/events.json" "$LOG_DIR/run.log"
chmod 640 "$LOG_DIR/events.json" "$LOG_DIR/run.log"
log "Host OK, folders ready"

log "=== 1. Rates file and personal.conf template ==="
cat > "$CONF_DIR/tax-rates.conf" <<'RATES'
# ==========================================================
# File:    /etc/firefly-tax/tax-rates.conf
# Author:  SteelByte
# Purpose: Tax year figures used by firefly-tax-setaside.py.
#          Replace this file each year with the new year's
#          figures. Brackets are threshold:rate pairs; each rate
#          applies to taxable income above its threshold.
# Not modeled: QBI deduction (estimate runs slightly high, the
#          safe direction), Additional Medicare Tax (applies only
#          to high incomes), credits, itemized deductions.
# ==========================================================
TAX_YEAR=2026

# Federal standard deduction. IRS IR-2025-103 / Rev. Proc. 2025-32;
# Journal of Accountancy Oct 2025; CNBC; Tax Foundation.
FED_STD_DEDUCTION_SINGLE=16100
FED_STD_DEDUCTION_MARRIED_JOINT=32200

# Federal brackets 2026. IRS IR-2025-103; Journal of Accountancy;
# CNBC; Tax Foundation; NerdWallet.
FED_BRACKETS_SINGLE=0:0.10,12400:0.12,50400:0.22,105700:0.24,201775:0.32,256225:0.35,640600:0.37
FED_BRACKETS_MARRIED_JOINT=0:0.10,24800:0.12,100800:0.22,211400:0.24,403550:0.32,512450:0.35,768700:0.37

# Self-employment tax. IRS Topic 554 (92.35%, $400, deduct half);
# SSA contribution and benefit base 2026 ($184,500, 12.4% OASDI,
# 2.9% HI for self-employed); EY; Journal of Accountancy.
SE_NET_EARNINGS_FACTOR=0.9235
SE_MIN_NET_EARNINGS=400
SS_WAGE_BASE=184500
SE_OASDI_RATE=0.124
SE_MEDICARE_RATE=0.029

# Minnesota 2026. MN Department of Revenue press release 2025-12-16
# and Income Tax Rates page; Paylocity MN tax facts; ProSalaryTax.
MN_STD_DEDUCTION_SINGLE=15300
MN_STD_DEDUCTION_MARRIED_JOINT=30600
MN_BRACKETS_SINGLE=0:0.0535,33310:0.068,109430:0.0785,203150:0.0985
MN_BRACKETS_MARRIED_JOINT=0:0.0535,48700:0.068,193480:0.0785,337930:0.0985

# Estimated payment due dates (federal and Minnesota share them).
# MN 2026 Estimated Tax Payment Record; IRS / Taxpayer Advocate.
DUE_DATES=2026-04-15,2026-06-15,2026-09-15,2027-01-15

# Federal prior-year safe harbor is 110% instead of 100% when the
# prior-year AGI was over $150,000. 26 USC 6654(d)(1)(C);
# IRS Form 2210 instructions.
FED_PRIOR_YEAR_HIGH_AGI_PCT=1.10
RATES
chmod 644 "$CONF_DIR/tax-rates.conf"
if [ ! -e "$CONF_DIR/personal.conf" ]; then
    printf 'FILING_STATUS=\nW2_WAGES=\nFED_WITHHELD=\nMN_WITHHELD=\nPRIOR_YEAR_FED_TAX=\nPRIOR_YEAR_MN_TAX=\nPRIOR_YEAR_AGI_OVER_150K=\n' > "$CONF_DIR/personal.conf"
fi
chmod 600 "$CONF_DIR/personal.conf"
log "tax-rates.conf (TAX_YEAR $(grep '^TAX_YEAR=' "$CONF_DIR/tax-rates.conf" | cut -d= -f2)) and personal.conf template written"

log "=== 2. Calculator ==="
cat > "$SBIN/firefly-tax-setaside.py" <<'PYCORE'
#!/usr/bin/env python3
# ==========================================================
# Script:  firefly-tax-setaside.py
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 205, run as root by firefly-tax-setaside.sh
# Purpose: Read Business Income / Business Expense / estimated
#          tax payment categories from the Firefly III API,
#          estimate federal (income + self-employment) and
#          Minnesota tax for the tax year, and write one JSON
#          event line per new income entry, due-date reminder,
#          or error change. Wazuh ships the lines and pushes.
#          Never prints or logs the API token.
# ==========================================================
import json, os, ssl, sys, urllib.request, urllib.parse
from datetime import date, datetime

RATES_FILE    = "/etc/firefly-tax/tax-rates.conf"
PERSONAL_FILE = "/etc/firefly-tax/personal.conf"
TOKEN_FILE    = "/root/firefly-api-token"
CA_FILE       = "/home/****/firefly-caddy-root.crt"
API           = "https://10.10.50.205/api/v1"
STATE_FILE    = "/var/lib/firefly-tax/state.json"
EVENT_FILE    = "/var/log/firefly-tax/events.json"
RUN_LOG       = "/var/log/firefly-tax/run.log"
CAT_INCOME    = "Business Income"
CAT_EXPENSE   = "Business Expense"
CAT_FED_PAID  = "Estimated Tax Federal"
CAT_MN_PAID   = "Estimated Tax MN"
REMIND_DAYS   = 14
TODAY         = date.fromisoformat(os.environ["FFTAX_TODAY"]) if os.environ.get("FFTAX_TODAY") else date.today()


def log(msg):
    line = f"[{datetime.now():%Y-%m-%d %H:%M:%S}] {msg}"
    print(line)
    with open(RUN_LOG, "a") as f:
        f.write(line + "\n")


def emit(event, **fields):
    rec = {"firefly_tax": {"event": event, **{k: str(v) for k, v in fields.items()}}}
    with open(EVENT_FILE, "a") as f:
        f.write(json.dumps(rec) + "\n")
    log(f"event {event}")


def read_conf(path):
    conf = {}
    with open(path) as f:
        for raw in f:
            line = raw.split("#", 1)[0].strip()
            if "=" in line:
                k, v = line.split("=", 1)
                conf[k.strip()] = v.strip().strip('"')
    return conf


def brackets(conf, prefix):
    out = []
    for item in conf[prefix].split(","):
        thr, rate = item.split(":")
        out.append((float(thr), float(rate)))
    return out


def bracket_tax(income, table):
    tax = 0.0
    for i, (start, rate) in enumerate(table):
        end = table[i + 1][0] if i + 1 < len(table) else None
        if income <= start:
            break
        top = income if end is None else min(income, end)
        tax += (top - start) * rate
    return tax


def api_get(path, params=None):
    with open(TOKEN_FILE) as f:
        token = f.read().strip()
    url = f"{API}/{path}"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + token,
                                               "Accept": "application/json"})
    ctx = ssl.create_default_context(cafile=CA_FILE)
    with urllib.request.urlopen(req, context=ctx, timeout=30) as r:
        return json.load(r)


def category_ids():
    data = api_get("categories", {"limit": 500})["data"]
    return {c["attributes"]["name"]: c["id"] for c in data}


def splits(cat_id, year):
    out, page = [], 1
    while True:
        resp = api_get(f"categories/{cat_id}/transactions",
                       {"start": f"{year}-01-01", "end": f"{year}-12-31", "limit": 100, "page": page})
        groups = resp.get("data", [])
        for g in groups:
            out.extend(g["attributes"]["transactions"])
        total_pages = resp.get("meta", {}).get("pagination", {}).get("total_pages", 1)
        if not groups or page >= int(total_pages):
            return out
        page += 1


def estimate(rates, me, net_se):
    """Annual estimate on year-to-date figures. Returns dict of dollars."""
    status = me["FILING_STATUS"]
    w2 = float(me["W2_WAGES"])
    se_base = max(0.0, net_se) * float(rates["SE_NET_EARNINGS_FACTOR"])
    if se_base < float(rates["SE_MIN_NET_EARNINGS"]):
        se_base = 0.0
    ss_room = max(0.0, float(rates["SS_WAGE_BASE"]) - w2)
    se_tax = min(se_base, ss_room) * float(rates["SE_OASDI_RATE"]) + se_base * float(rates["SE_MEDICARE_RATE"])
    agi = w2 + max(0.0, net_se) - se_tax / 2
    fed_taxable = max(0.0, agi - float(rates[f"FED_STD_DEDUCTION_{status.upper()}"]))
    fed_income = bracket_tax(fed_taxable, brackets(rates, f"FED_BRACKETS_{status.upper()}"))
    mn_taxable = max(0.0, agi - float(rates[f"MN_STD_DEDUCTION_{status.upper()}"]))
    mn_income = bracket_tax(mn_taxable, brackets(rates, f"MN_BRACKETS_{status.upper()}"))
    fed_total = fed_income + se_tax
    fed_due = max(0.0, fed_total - float(me["FED_WITHHELD"]))
    mn_due = max(0.0, mn_income - float(me["MN_WITHHELD"]))
    return {"se_tax": se_tax, "agi": agi, "fed_total": fed_total, "mn_total": mn_income,
            "fed_due": fed_due, "mn_due": mn_due}


def money(x):
    return f"${x:,.2f}"


def main():
    os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
    os.makedirs(os.path.dirname(EVENT_FILE), exist_ok=True)
    state = {}
    if os.path.exists(STATE_FILE):
        with open(STATE_FILE) as f:
            state = json.load(f)
    first_run = "seen_income" not in state
    state.setdefault("seen_income", [])
    state.setdefault("reminders_sent", [])
    state.setdefault("last_error", "")

    try:
        rates = read_conf(RATES_FILE)
        me = read_conf(PERSONAL_FILE)
        if me.get("FILING_STATUS") not in ("single", "married_joint"):
            raise ValueError("personal.conf FILING_STATUS must be single or married_joint")
        for key in ("W2_WAGES", "FED_WITHHELD", "MN_WITHHELD", "PRIOR_YEAR_FED_TAX", "PRIOR_YEAR_MN_TAX"):
            float(me.get(key, "x"))
        year = int(rates["TAX_YEAR"])
        dues = [date.fromisoformat(d) for d in rates["DUE_DATES"].split(",")]
        cats = category_ids()
        for name in (CAT_INCOME, CAT_EXPENSE, CAT_FED_PAID, CAT_MN_PAID):
            if name not in cats:
                raise ValueError(f"Firefly III category missing: {name}")
        income = [s for s in splits(cats[CAT_INCOME], year) if s["type"] == "deposit"]
        expense = [s for s in splits(cats[CAT_EXPENSE], year) if s["type"] == "withdrawal"]
        fed_paid = sum(float(s["amount"]) for s in splits(cats[CAT_FED_PAID], year) if s["type"] == "withdrawal")
        mn_paid = sum(float(s["amount"]) for s in splits(cats[CAT_MN_PAID], year) if s["type"] == "withdrawal")
    except Exception as exc:  # one push per distinct error, not every run
        msg = f"{type(exc).__name__}: {exc}"[:200]
        if msg != state["last_error"]:
            emit("error", message=msg)
            state["last_error"] = msg
        log(f"ERROR {msg}")
        with open(STATE_FILE, "w") as f:
            json.dump(state, f)
        return 1

    if state["last_error"]:
        emit("recovered", message="Firefly III tax set-aside script is working again")
        state["last_error"] = ""

    tot_income = sum(float(s["amount"]) for s in income)
    tot_expense = sum(float(s["amount"]) for s in expense)
    net_now = tot_income - tot_expense
    est_now = estimate(rates, me, net_now)
    next_due = next((d for d in dues if d >= TODAY), None)
    next_due_txt = next_due.strftime("%b %d, %Y") if next_due else "none left this tax year"

    new = [s for s in income if s["transaction_journal_id"] not in state["seen_income"]]
    if first_run:
        state["seen_income"] = [s["transaction_journal_id"] for s in income]
        emit("baseline", message=f"Started tracking {year}: {len(income)} income entries already recorded")
        new = []
    for s in sorted(new, key=lambda x: x["date"]):
        amt = float(s["amount"])
        est_before = estimate(rates, me, net_now - amt)
        emit("setaside", amount=money(amt),
             fed_setaside=money(est_now["fed_due"] - est_before["fed_due"]),
             mn_setaside=money(est_now["mn_due"] - est_before["mn_due"]),
             fed_ytd=money(est_now["fed_due"]), mn_ytd=money(est_now["mn_due"]),
             next_due=next_due_txt)
        state["seen_income"].append(s["transaction_journal_id"])

    for d in dues:
        key = d.isoformat()
        if key in state["reminders_sent"] or not (0 <= (d - TODAY).days <= REMIND_DAYS):
            continue
        fed_owed = max(0.0, est_now["fed_due"] - fed_paid)
        mn_owed = max(0.0, est_now["mn_due"] - mn_paid)
        mult = float(rates["FED_PRIOR_YEAR_HIGH_AGI_PCT"]) if me.get("PRIOR_YEAR_AGI_OVER_150K", "no") == "yes" else 1.0
        fed_sh = float(me["PRIOR_YEAR_FED_TAX"]) * mult / 4
        mn_sh = float(me["PRIOR_YEAR_MN_TAX"]) / 4
        emit("reminder", due=d.strftime("%b %d, %Y"), fed_owed=money(fed_owed), mn_owed=money(mn_owed),
             fed_safe_harbor=money(fed_sh), mn_safe_harbor=money(mn_sh))
        state["reminders_sent"].append(key)

    if TODAY > dues[-1] and not state.get("rates_warned"):
        emit("rates_outdated", message=f"Tax year {year} is over; load next year's rates file")
        state["rates_warned"] = True

    with open(STATE_FILE, "w") as f:
        json.dump(state, f)
    log(f"OK year={year} income_entries={len(income)} new={len(new)} "
        f"fed_due={money(est_now['fed_due'])} mn_due={money(est_now['mn_due'])}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
PYCORE
cat > "$SBIN/firefly-tax-setaside.sh" <<'WRAP'
#!/bin/bash
# ==========================================================
# Script:  firefly-tax-setaside.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 205, run as root by firefly-tax-setaside.timer
# Purpose: Run the tax set-aside calculator and record the
#          result. Events for Wazuh go to events.json.
# ==========================================================

CORE="/usr/local/sbin/firefly-tax-setaside.py"
LOG_FILE="/var/log/firefly-tax/run.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

if /usr/bin/python3 "$CORE" >/dev/null 2>>"$LOG_FILE"; then
    exit 0
else
    log "ERROR: calculator exited with an error (see lines above)"
    exit 1
fi
WRAP
cat > "$SBIN/firefly-tax-personal.sh" <<'PERS'
#!/bin/bash
# ==========================================================
# Script:  firefly-tax-personal.sh
# Author:  SteelByte
# Date:    2026-11-21
# Host:    VM 205, run as root
# Purpose: Fill in /etc/firefly-tax/personal.conf by prompting
#          for each value (Enter keeps the current value), check
#          them, then start the tax set-aside timer.
# ==========================================================

CONF="/etc/firefly-tax/personal.conf"
LOG_FILE="/var/log/firefly-tax/run.log"
KEYS="FILING_STATUS W2_WAGES FED_WITHHELD MN_WITHHELD PRIOR_YEAR_FED_TAX PRIOR_YEAR_MN_TAX PRIOR_YEAR_AGI_OVER_150K"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

declare -A HELP=(
  [FILING_STATUS]="single or married_joint"
  [W2_WAGES]="2026 W-2 wages, whole dollars, 0 if none"
  [FED_WITHHELD]="2026 federal income tax withheld from W-2 pay, 0 if none"
  [MN_WITHHELD]="2026 Minnesota tax withheld from W-2 pay, 0 if none"
  [PRIOR_YEAR_FED_TAX]="2025 total federal tax (Form 1040 total tax line), 0 if none"
  [PRIOR_YEAR_MN_TAX]="2025 total Minnesota tax (Form M1 total tax line), 0 if none"
  [PRIOR_YEAR_AGI_OVER_150K]="yes or no: was your 2025 AGI over 150000"
)
TMP="$(mktemp)"
chmod 600 "$TMP"
for K in $KEYS; do
    CUR="$(grep "^$K=" "$CONF" 2>/dev/null | cut -d= -f2)"
    read -r -p "$K (${HELP[$K]}) [$CUR]: " VAL
    VAL="${VAL:-$CUR}"
    VAL="${VAL//[$,]/}"
    echo "$K=$VAL" >> "$TMP"
done
FS="$(grep '^FILING_STATUS=' "$TMP" | cut -d= -f2)"
AGI="$(grep '^PRIOR_YEAR_AGI_OVER_150K=' "$TMP" | cut -d= -f2)"
BAD=0
if [ "$FS" != "single" ] && [ "$FS" != "married_joint" ]; then echo "FILING_STATUS must be single or married_joint"; BAD=1; fi
if [ "$AGI" != "yes" ] && [ "$AGI" != "no" ]; then echo "PRIOR_YEAR_AGI_OVER_150K must be yes or no"; BAD=1; fi
for K in W2_WAGES FED_WITHHELD MN_WITHHELD PRIOR_YEAR_FED_TAX PRIOR_YEAR_MN_TAX; do
    V="$(grep "^$K=" "$TMP" | cut -d= -f2)"
    if ! [[ "$V" =~ ^[0-9]+(\.[0-9]{1,2})?$ ]]; then echo "$K must be a number, got '$V'"; BAD=1; fi
done
if [ "$BAD" -ne 0 ]; then
    rm -f "$TMP"
    echo "ERROR: nothing saved. Run the script again."
    exit 1
else
    install -m 600 "$TMP" "$CONF"
    rm -f "$TMP"
    log "personal.conf saved"
fi
if systemctl enable --now firefly-tax-setaside.timer >/dev/null 2>&1 && systemctl start firefly-tax-setaside.service; then
    log "Timer running; first check done:"
    tail -n 2 "$LOG_FILE"
else
    echo "ERROR: timer or first run failed; see $LOG_FILE"
    exit 1
fi
PERS
chmod 700 "$SBIN/firefly-tax-setaside.py" "$SBIN/firefly-tax-setaside.sh" "$SBIN/firefly-tax-personal.sh"
if /usr/bin/python3 -m py_compile "$SBIN/firefly-tax-setaside.py" && bash -n "$SBIN/firefly-tax-setaside.sh" && bash -n "$SBIN/firefly-tax-personal.sh"; then
    log "Calculator, wrapper and setter installed and syntax-checked"
else
    fail "syntax check of installed scripts"
fi

log "=== 3. systemd service and timer (enabled later by firefly-tax-personal.sh) ==="
cat > /etc/systemd/system/firefly-tax-setaside.service <<'UNIT'
[Unit]
Description=Firefly III tax set-aside check
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/firefly-tax-setaside.sh
UNIT
cat > /etc/systemd/system/firefly-tax-setaside.timer <<'UNIT'
[Unit]
Description=Run the Firefly III tax set-aside check every 5 minutes

[Timer]
OnBootSec=3min
OnUnitActiveSec=5min
Unit=firefly-tax-setaside.service

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload && log "Units installed (timer not started yet)"
if command -v logrotate >/dev/null 2>&1; then
    printf '/var/log/firefly-tax/run.log {\n    weekly\n    rotate 8\n    compress\n    missingok\n    notifempty\n}\n' > /etc/logrotate.d/firefly-tax
    log "logrotate rule added for run.log"
fi

log "=== 4. Estimated tax payment categories in Firefly III ==="
HDR="/root/.ff-auth-header"
install -m 600 /dev/null "$HDR"
printf 'Authorization: Bearer %s\n' "$(cat "$TOKEN_FILE")" > "$HDR"
trap 'rm -f "$HDR"' EXIT
EXISTING=$(curl -s --cacert "$CA" -H @"$HDR" -H 'Accept: application/json' "$API/categories?limit=500" | \
           python3 -c 'import json,sys;print("\n".join(c["attributes"]["name"] for c in json.load(sys.stdin)["data"]))' 2>/dev/null)
for NAME in "Estimated Tax Federal" "Estimated Tax MN"; do
    if grep -qxF "$NAME" <<< "$EXISTING"; then
        log "Category already exists: $NAME"
        continue
    fi
    BODY=$(python3 -c 'import json,sys;print(json.dumps({"name":sys.argv[1]}))' "$NAME")
    CODE=$(curl -s --cacert "$CA" -o /dev/null -w '%{http_code}' -X POST -H @"$HDR" \
           -H 'Accept: application/json' -H 'Content-Type: application/json' -d "$BODY" "$API/categories")
    if [ "$CODE" = "200" ]; then
        log "Created category: $NAME"
    else
        fail "creating category $NAME returned HTTP $CODE"
    fi
done

log "=== 5. Wazuh agent reads the event file ==="
cp -a "$OSSEC_CONF" "$BK/ossec.conf"
cat >> "$OSSEC_CONF" <<'XML'

<!-- Added by install-firefly-tax-vm205-v1.sh: tax set-aside events. -->
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>/var/log/firefly-tax/events.json</location>
  </localfile>
</ossec_config>
XML
if /var/ossec/bin/wazuh-logcollector -t >>"$LOG_FILE" 2>&1; then
    log "Agent configuration test passed"
else
    cp -a "$BK/ossec.conf" "$OSSEC_CONF"
    fail "agent configuration test failed, ossec.conf restored"
fi
if systemctl restart wazuh-agent && sleep 15 && systemctl is-active --quiet wazuh-agent; then
    log "wazuh-agent restarted and active"
else
    cp -a "$BK/ossec.conf" "$OSSEC_CONF"
    systemctl restart wazuh-agent
    fail "wazuh-agent not active after restart, ossec.conf restored"
fi

log "DONE. Next: run $SBIN/firefly-tax-personal.sh to fill in personal.conf and start the timer. Log: $LOG_FILE"
