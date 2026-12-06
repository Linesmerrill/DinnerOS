#!/bin/bash
# The invite free month code pool (decisions 755 and 772).
#
#   scripts/offer-codes.sh import codes.csv "Invite free month" 2026-11-a 2027-02-15
#   scripts/offer-codes.sh stock
#   scripts/offer-codes.sh refill
#   scripts/offer-codes.sh report 2026-11-30
#
# Auth: OFFER_CODES_ADMIN_TOKEN (the API's admin token, as the daily workflow uses), or
# OPERATOR_TOKEN (the access token of a user in OPERATOR_USER_IDS). API_BASE defaults to
# https://api.tlps.dev. Prints counts only, never a code. Delete an imported CSV once it's in.
#
# refill runs one refill now: it imports any batch Apple has ready and makes a 2,000-code batch
# if fewer than 1,000 lasting codes are in the pool or on their way. With the refill switched off
# on the API (OFFER_CODES_AUTO_REFILL) it says so and exits 0.
set -euo pipefail
API_BASE=${API_BASE:-https://api.tlps.dev}

usage() {
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
}

auth=()
if [ -n "${OFFER_CODES_ADMIN_TOKEN:-}" ]; then
    auth=(-H "X-DinnerOS-Admin-Token: $OFFER_CODES_ADMIN_TOKEN")
elif [ -n "${OPERATOR_TOKEN:-}" ]; then
    auth=(-H "Authorization: Bearer $OPERATOR_TOKEN")
else
    echo "Set OFFER_CODES_ADMIN_TOKEN, or OPERATOR_TOKEN to an operator's access token." >&2
    exit 2
fi

urlencode() { python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"; }

# call METHOD PATH [curl args...]: prints the body, and returns the HTTP status in $status.
call() {
    local method=$1 path=$2
    shift 2
    local out
    out=$(mktemp)
    status=$(curl -sS -o "$out" -w '%{http_code}' -X "$method" "$API_BASE/api/v1$path" "${auth[@]}" "$@") || {
        rm -f "$out"
        echo "Couldn't reach $API_BASE" >&2
        exit 1
    }
    body=$(cat "$out")
    rm -f "$out"
}

pretty() { python3 -m json.tool <<<"$body" 2>/dev/null || printf '%s\n' "$body"; }

case ${1:-} in
import)
    [ $# -eq 5 ] || usage
    file=$2 offer=$3 batch=$4 expires=$5
    [ -f "$file" ] || { echo "No file at $file"; exit 1; }
    call POST "/admin/plus/offer-codes?offer=$(urlencode "$offer")&batch=$(urlencode "$batch")&expiresAt=$(urlencode "$expires")" \
        -H 'Content-Type: text/csv' --data-binary "@$file"
    pretty
    [ "$status" = 200 ]
    ;;
stock)
    call GET /admin/plus/offer-codes/stock
    pretty
    [ "$status" = 200 ]
    ;;
refill)
    call POST /admin/plus/offer-codes/refill
    case $status in
    200)
        pretty
        ;;
    409)
        if grep -q '"refill_off"' <<<"$body"; then
            echo "The automatic refill is off on the API (OFFER_CODES_AUTO_REFILL). Nothing was made."
            exit 0
        fi
        pretty
        exit 1
        ;;
    *)
        echo "Refill failed (HTTP $status). The API emailed the details to REPORT_ALERT_EMAIL." >&2
        pretty
        exit 1
        ;;
    esac
    ;;
report)
    [ $# -eq 2 ] || usage
    call GET "/admin/plus/free-months/report?since=$(urlencode "$2")"
    pretty
    [ "$status" = 200 ]
    ;;
*) usage ;;
esac
