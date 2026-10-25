#!/bin/bash
#
# Script:   glpi-add-assets.sh
# Author:   SteelByte
# Date:     2026-10-03
# Purpose:  Add the homelab's locations, device types, devices, and services
#           to GLPI through the Legacy REST API, so tickets can name the
#           right place and the right device. Devices are assigned to the
#           GLPI account that uses them, which is what makes them appear in
#           that person's "User devices" list on the ticket form.
# Usage:    Run on the GLPI VM (VM 201) as a normal user:
#           bash ~/glpi-add-assets.sh check   (lists what would be created, changes nothing)
#           bash ~/glpi-add-assets.sh         (creates everything that is missing)
# Notes:    Published copy: household names and GLPI logins in the item list
#           are replaced with generic ones (Household A, usera, and so on).
#           Anything that already exists by name is skipped, so the script is
#           safe to run again. It never edits or deletes an existing item.
#           The API token is typed at a hidden prompt and is never written to
#           disk, to the log, or to the screen.
#

# ---------------- Variables ----------------
API="https://127.0.0.1/apirest.php"
MODE="${1:-run}"
LOG_FILE="$HOME/glpi-add-assets.log"
CREATED=0
EXISTING=0
declare -A CACHE          # itemtype -> JSON array of that type's items
declare -A PLANNED        # check mode: items already reported as WOULD CREATE
declare -A TYPE_OF=(      # asset itemtype -> its type dropdown itemtype
    [Computer]=ComputerType
    [NetworkEquipment]=NetworkEquipmentType
    [Peripheral]=PeripheralType
    [Phone]=PhoneType
    [Printer]=PrinterType
    [Appliance]=ApplianceType
)

# What to add. One item per line, fields separated by |
#   LOC|Full location path, levels separated by " > "
#   TYPE|Dropdown itemtype|Name
#   ASSET|Itemtype|Name|Location path|GLPI login of the user (or blank)|Type name|Status name|Comment
read -r -d '' ITEMS << 'EOF_ITEMS'
LOC|Home > Server Room
LOC|Home > Office
LOC|Household B
LOC|Household A
LOC|Household C
LOC|Remote (VPN)
TYPE|PeripheralType|Streaming Device
TYPE|PeripheralType|Camera
TYPE|PeripheralType|Doorbell Camera
ASSET|Computer|Desktop ASUS (STEELBYTE)|Home > Office||Desktop|In Production|Main desktop, 10.10.65.11
ASSET|Computer|MSI Laptop|Home > Office||Laptop|In Production|Travels, WireGuard peer 10.10.55.2
ASSET|Computer|STEELBYTE-R320|Home > Server Room||Server|In Production|Dell PowerEdge R320, Proxmox host, 10.10.50.10
ASSET|Computer|R730|Home > Server Room||Server|Not Running|Dell PowerEdge R730, second server
ASSET|Computer|VM 101 CVNP1606-LAB-Win11|Home > Server Room||Virtual Machine|Lab and Testing|Windows 11 coursework VM, 10.10.50.102
ASSET|Computer|VM 102 CVNP1601-LAB|Home > Server Room||Virtual Machine|Lab and Testing|Ubuntu Server coursework VM, 10.10.50.103
ASSET|Computer|VM 200 Ubuntu-RIP-01|Home > Server Room||Virtual Machine|In Production|Jellyfin and Caddy, 10.10.50.100
ASSET|Computer|VM 201 GLPI-01|Home > Server Room||Virtual Machine|In Production|GLPI, 10.10.50.201
ASSET|Computer|VM 202 Wazuh|Home > Server Room||Virtual Machine|In Production|Wazuh manager, 10.10.50.202
ASSET|NetworkEquipment|pfSense Firewall|Home > Server Room||Firewall|In Production|Firewall and router
ASSET|NetworkEquipment|STEELBYTE-SW-01|Home > Server Room||Switch|In Production|Cisco Catalyst 3850, 10.10.20.2
ASSET|NetworkEquipment|TP-Link Archer AX4400|Home > Office||Wireless Access Point|In Production|Access point mode
ASSET|Phone|iPhone - Owner|Home||Smartphone|In Production|WireGuard peer 10.10.55.4, Jellyfin app
ASSET|Phone|iPhone - User A|Household A|usera|Smartphone|In Production|WireGuard peer 10.10.55.5, Jellyfin app
ASSET|Phone|iPhone - User B|Household B|userb|Smartphone|In Production|Jellyfin app
ASSET|Phone|iPhone - User C1|Household C|userc|Smartphone|In Production|Jellyfin app
ASSET|Phone|iPhone - User C2|Household C|userc|Smartphone|In Production|Jellyfin app
ASSET|Printer|Office Printer|Home > Office|||In Production|
ASSET|Peripheral|Roku - Home|Home||Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Roku - Household B|Household B|userb|Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Roku - Household A|Household A|usera|Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Roku 1 - Household C|Household C|userc|Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Roku 2 - Household C|Household C|userc|Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Roku 3 - Household C|Household C|userc|Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Roku 4 - Household C|Household C|userc|Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Roku 5 - Household C|Household C|userc|Streaming Device|In Production|Jellyfin client
ASSET|Peripheral|Wireless Camera 1 - Home|Home||Camera|In Production|
ASSET|Peripheral|Wireless Camera 2 - Home|Home||Camera|In Production|
ASSET|Peripheral|Wireless Camera 3 - Home|Home||Camera|In Production|
ASSET|Peripheral|Wireless Camera 4 - Home|Home||Camera|In Production|
ASSET|Peripheral|Doorbell Camera 1 - Home|Home||Doorbell Camera|In Production|
ASSET|Peripheral|Doorbell Camera 2 - Home|Home||Doorbell Camera|In Production|
ASSET|Peripheral|Indoor Camera 1 - Home|Home||Camera|In Production|
ASSET|Peripheral|Indoor Camera 2 - Home|Home||Camera|In Production|
ASSET|Peripheral|Indoor Camera 3 - Home|Home||Camera|In Production|
ASSET|Peripheral|360 Camera - Home|Home||Camera|In Production|
ASSET|Peripheral|360 Camera 1 - Household A|Household A|usera|Camera|In Production|
ASSET|Peripheral|360 Camera 2 - Household A|Household A|usera|Camera|In Production|
ASSET|Peripheral|360 Camera 3 - Household A|Household A|usera|Camera|In Production|
ASSET|Peripheral|Indoor Camera - Household A|Household A|usera|Camera|In Production|
ASSET|Appliance|Jellyfin|Home > Server Room||Self-Hosted Service|In Production|Runs on VM 200
ASSET|Appliance|GLPI|Home > Server Room||Self-Hosted Service|In Production|Runs on VM 201
ASSET|Appliance|Wazuh|Home > Server Room||Self-Hosted Service|In Production|Runs on VM 202
ASSET|Appliance|WireGuard VPN|Home > Server Room||Self-Hosted Service|In Production|Runs on pfSense
ASSET|Appliance|Caddy Reverse Proxy|Home > Server Room||Self-Hosted Service|In Production|Runs on VM 200
ASSET|Appliance|CrowdSec|Home > Server Room||Self-Hosted Service|In Production|Runs on VM 200
EOF_ITEMS

# ---------------- Functions ----------------
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

api_get() {
    curl -sk -H "Session-Token: $SESSION" "$API/$1" < /dev/null
}

# Load every item of one type once and keep it for later lookups.
load() {
    local type="$1"
    if [ -z "${CACHE[$type]}" ]; then
        CACHE[$type]=$(api_get "$type/?range=0-9999")
        if ! echo "${CACHE[$type]}" | jq -e 'type == "array"' > /dev/null 2>&1; then
            CACHE[$type]="[]"
        fi
    fi
}

# Look up an item by name (or full tree path), ignoring upper and lower case.
# Sets FOUND to its id, or to nothing.
find_id() {
    local type="$1" name="$2"
    load "$type"
    FOUND=$(echo "${CACHE[$type]}" | jq -r --arg n "$name" \
        '($n | ascii_downcase) as $w
         | [.[] | select(type == "object" and (((.completename // .name // "") | ascii_downcase) == $w or ((.name // "") | ascii_downcase) == $w)) | .id][0] // empty')
}

# Create one item. Sets NEW_ID. In check mode nothing is created and NEW_ID is 0.
create() {
    local type="$1" json="$2" label="$3"
    if [ "$MODE" = "check" ]; then
        if [ -z "${PLANNED[$type|$label]}" ]; then
            log "WOULD CREATE: $type: $label"
            PLANNED[$type|$label]=1
            CREATED=$((CREATED + 1))
        fi
        NEW_ID=0
        return 0
    fi
    NEW_ID=$(curl -sk -X POST -H "Session-Token: $SESSION" -H "Content-Type: application/json" \
        -d "{\"input\": $json}" "$API/$type" < /dev/null | jq -r 'if type == "object" then (.id // empty) else empty end')
    if [[ "$NEW_ID" =~ ^[0-9]+$ ]]; then
        log "CREATED: $type: $label (id $NEW_ID)"
        CACHE[$type]=""
        CREATED=$((CREATED + 1))
    else
        log "ERROR: could not create $type: $label"
        return 1
    fi
}

# Make sure a location path exists, creating each missing level. Sets LOC_ID.
ensure_location() {
    local path="$1" parent_id=0 name="$1"
    find_id Location "$path"
    if [ -n "$FOUND" ]; then
        LOC_ID="$FOUND"
        return 0
    fi
    if [[ "$path" == *" > "* ]]; then
        name="${path##* > }"
        ensure_location "${path% > *}" || return 1
        parent_id="$LOC_ID"
    fi
    create Location "$(jq -nc --arg n "$name" --argjson p "$parent_id" '{name: $n, locations_id: $p}')" "$path" || return 1
    LOC_ID="$NEW_ID"
}

# Make sure a flat dropdown value exists. Sets FLAT_ID.
ensure_flat() {
    local type="$1" name="$2"
    find_id "$type" "$name"
    if [ -n "$FOUND" ]; then
        FLAT_ID="$FOUND"
        return 0
    fi
    create "$type" "$(jq -nc --arg n "$name" '{name: $n}')" "$name" || return 1
    FLAT_ID="$NEW_ID"
}

# ---------------- Pre-flight checks ----------------
if [ "$MODE" != "check" ] && [ "$MODE" != "run" ]; then
    echo "ERROR: use 'check' or no argument."
    exit 1
fi

for TOOL in curl jq; do
    if command -v "$TOOL" > /dev/null 2>&1; then
        :
    else
        echo "ERROR: $TOOL is not installed. Nothing was changed."
        exit 1
    fi
done

log "START: glpi-add-assets, mode $MODE"

# ---------------- Log in ----------------
read -rs -p "Paste your GLPI API token, then press Enter (input is hidden): " UTOKEN < /dev/tty
echo
UTOKEN="${UTOKEN//[[:space:]]/}"
if [ -z "$UTOKEN" ]; then
    log "ERROR: no token entered. Nothing was changed."
    exit 1
fi

SESSION=$(curl -sk -H "Content-Type: application/json" -H "Authorization: user_token $UTOKEN" "$API/initSession" < /dev/null \
    | jq -r 'if type == "object" then (.session_token // empty) else empty end')
unset UTOKEN
if [ -n "$SESSION" ]; then
    log "OK: logged in to the GLPI API"
else
    log "ERROR: login failed. Check that the Legacy REST API is enabled and the token is current. Nothing was changed."
    exit 1
fi
trap 'curl -sk -H "Session-Token: $SESSION" "$API/killSession" < /dev/null > /dev/null' EXIT

# ---------------- Check every user and status named in the list before changing anything ----------------
PROBLEMS=0
while IFS='|' read -r KIND ITEMTYPE NAME LOCATION LOGIN TYPENAME STATUS COMMENT; do
    if [ "$KIND" != "ASSET" ]; then
        continue
    fi
    if [ -z "${TYPE_OF[$ITEMTYPE]}" ]; then
        log "ERROR: $NAME has an itemtype this script does not handle: $ITEMTYPE"
        PROBLEMS=$((PROBLEMS + 1))
    fi
    if [ -n "$LOGIN" ]; then
        find_id User "$LOGIN"
        if [ -z "$FOUND" ]; then
            log "ERROR: $NAME is assigned to GLPI login '$LOGIN', which does not exist"
            PROBLEMS=$((PROBLEMS + 1))
        fi
    fi
    if [ -n "$STATUS" ]; then
        find_id State "$STATUS"
        if [ -z "$FOUND" ]; then
            log "ERROR: $NAME uses status '$STATUS', which does not exist"
            PROBLEMS=$((PROBLEMS + 1))
        fi
    fi
done <<< "$ITEMS"

if [ "$PROBLEMS" -eq 0 ]; then
    log "OK: every user and status named in the list exists"
else
    log "ERROR: $PROBLEMS problem(s) found. Nothing was changed."
    exit 1
fi

# ---------------- Work through the list ----------------
while IFS='|' read -r KIND ITEMTYPE NAME LOCATION LOGIN TYPENAME STATUS COMMENT; do
    case "$KIND" in
        LOC)
            # For LOC lines the path is in the second field.
            find_id Location "$ITEMTYPE"
            if [ -n "$FOUND" ]; then
                log "Exists: Location: $ITEMTYPE"
                EXISTING=$((EXISTING + 1))
            else
                ensure_location "$ITEMTYPE" || exit 1
            fi
            ;;
        TYPE)
            find_id "$ITEMTYPE" "$NAME"
            if [ -n "$FOUND" ]; then
                log "Exists: $ITEMTYPE: $NAME"
                EXISTING=$((EXISTING + 1))
            else
                ensure_flat "$ITEMTYPE" "$NAME" || exit 1
            fi
            ;;
        ASSET)
            find_id "$ITEMTYPE" "$NAME"
            if [ -n "$FOUND" ]; then
                log "Exists: $ITEMTYPE: $NAME"
                EXISTING=$((EXISTING + 1))
                continue
            fi
            LOC_ID=0; USER_ID=0; TYPE_ID=0; STATE_ID=0
            if [ -n "$LOCATION" ]; then
                ensure_location "$LOCATION" || exit 1
            fi
            if [ -n "$LOGIN" ]; then
                find_id User "$LOGIN"
                USER_ID="$FOUND"
            fi
            if [ -n "$TYPENAME" ]; then
                ensure_flat "${TYPE_OF[$ITEMTYPE]}" "$TYPENAME" || exit 1
                TYPE_ID="$FLAT_ID"
            fi
            if [ -n "$STATUS" ]; then
                find_id State "$STATUS"
                STATE_ID="$FOUND"
            fi
            TYPE_FIELD="$(echo "${TYPE_OF[$ITEMTYPE]}" | tr '[:upper:]' '[:lower:]')s_id"
            JSON=$(jq -nc --arg n "$NAME" --arg c "$COMMENT" --arg tf "$TYPE_FIELD" \
                --argjson l "$LOC_ID" --argjson u "$USER_ID" --argjson t "$TYPE_ID" --argjson s "$STATE_ID" \
                '{name: $n, comment: $c, locations_id: $l, users_id: $u, states_id: $s} + {($tf): $t}')
            create "$ITEMTYPE" "$JSON" "$NAME" || exit 1
            ;;
        *)
            ;;
    esac
done <<< "$ITEMS"

# ---------------- Summary ----------------
if [ "$MODE" = "check" ]; then
    log "DONE: check only. $CREATED item(s) would be created, $EXISTING already exist. Nothing was changed."
else
    log "DONE: $CREATED item(s) created, $EXISTING already existed."
fi
exit 0
