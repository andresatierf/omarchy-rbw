#!/bin/bash

# Tests for the helper's `reveal` verb, run as a real process.
#
#   test/reveal.test.sh
#
# `reveal` is the one verb that hands a secret to the overlay, so it is tested
# from the outside: the whole command, its stdout, its exit code and what it
# leaves on disk. A stub `rbw` first on PATH serves fixture entries, and
# XDG_STATE_HOME points at a temporary directory so the associations file the
# helper would write is one we can watch.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
HELPER="$HERE/../bin/omarchy-rbw"

[[ -f $HELPER ]] || { echo "cannot find $HELPER" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

STUB_BIN="$TMP/bin"
ENTRIES="$TMP/entries"
mkdir -p "$STUB_BIN" "$ENTRIES"
export STUB_ENTRIES="$ENTRIES"
export STUB_LOG="$TMP/rbw.log"
export XDG_STATE_HOME="$TMP/state"
ASSOC_FILE="$XDG_STATE_HOME/omarchy-rbw/associations.json"

# A stand-in for rbw. It records every call, one per line, so a test can check
# what was asked of it — above all that nothing ever called `unlock`, which
# would bring up a pinentry behind the overlay. `get --raw --full NAME …` prints
# $STUB_ENTRIES/NAME.json, failing like rbw does when there is no such entry.
# STUB_LOCKED=1 makes `unlocked` say the vault is locked. STUB_BROKEN=1 makes
# every call past the lock check fail, as a broken agent would.
cat > "$STUB_BIN/rbw" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "${1-}" in
  unlocked) [[ ${STUB_LOCKED-} == 1 ]] && exit 1; exit 0 ;;
esac
[[ ${STUB_BROKEN-} == 1 ]] && { echo "rbw: agent error" >&2; exit 1; }
case "${1-}" in
  unlock) exit 0 ;;
  get)
    shift
    name=""
    while (( $# )); do
      case "$1" in
        --raw|--full) ;;
        --folder) shift ;;
        *) [[ -z $name ]] && name=$1 ;;
      esac
      shift
    done
    [[ -f $STUB_ENTRIES/$name.json ]] || { echo "rbw get: no entry found" >&2; exit 1; }
    cat "$STUB_ENTRIES/$name.json" ;;
  code)
    # rbw prints the current code with a newline; an entry with no TOTP fails.
    shift
    [[ -f $STUB_ENTRIES/$1.json ]] && jq -e '.data.totp' "$STUB_ENTRIES/$1.json" >/dev/null ||
      { echo "rbw code: no totp" >&2; exit 1; }
    printf '%s\n' "${STUB_CODE-492039}" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$STUB_BIN/rbw"

# notify-send would pop real notifications; the reveal must never send one, so
# a stub that records calls doubles as a check.
cat > "$STUB_BIN/notify-send" <<'STUB'
#!/bin/bash
printf 'notify %s\n' "$*" >> "$STUB_LOG"
STUB
chmod +x "$STUB_BIN/notify-send"

export PATH="$STUB_BIN:$PATH"

cat > "$ENTRIES/Example.json" <<'JSON'
{
  "notes": "first line\nsecond line",
  "data": {
    "username": "andre@example.com",
    "password": "correct horse battery",
    "totp": "JBSWY3DPEHPK3PXP",
    "uris": [{"uri": "https://example.com"}]
  },
  "fields": [
    {"name": "Account", "type": "text", "value": "acct-12345"},
    {"name": "Pin Code", "type": "hidden", "value": "8341"},
    {"name": "Recovery", "type": "hidden", "value": "abcd efgh"},
    {"name": "Enabled", "type": "boolean", "value": "true"},
    {"name": "Untyped", "value": "plain"}
  ]
}
JSON

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n     %s\n' "$1" "${2-}"; }

check_eq() {
  local what="$1" got="$2" want="$3"
  [[ $got == "$want" ]] && ok "$what" || no "$what" "got [$got] want [$want]"
}

# Runs the helper, leaving stdout byte for byte in $OUT_FILE and the exit code
# in $CODE. Command substitution would strip a trailing newline, which is
# exactly what has to be checked.
OUT_FILE="$TMP/out"
run() {
  : > "$STUB_LOG"
  "$HELPER" "$@" > "$OUT_FILE" 2>/dev/null
  CODE=$?
}

echo "reveal: password"
run reveal Example "" "" password
check_eq "exits 0"                         "$CODE" "0"
check_eq "prints the raw password, no newline" "$(od -An -c "$OUT_FILE" | tr -s ' ')" \
  "$(printf '%s' 'correct horse battery' | od -An -c | tr -s ' ')"
check_eq "sends no notification"           "$(grep -c '^notify' "$STUB_LOG")" "0"

run reveal Example "andre@example.com" "" password
check_eq "a username narrows, still reveals" "$(cat "$OUT_FILE")" "correct horse battery"

bytes() { od -An -c | tr -s ' '; }

echo
echo "reveal: hidden custom fields"
run reveal Example "" "" "custom:Pin Code"
check_eq "exits 0"                         "$CODE" "0"
check_eq "prints the raw value, no newline" "$(bytes < "$OUT_FILE")" "$(printf '%s' 8341 | bytes)"
run reveal Example "" "" "custom:Recovery"
check_eq "a value with spaces is whole"    "$(bytes < "$OUT_FILE")" "$(printf '%s' 'abcd efgh' | bytes)"
check_eq "sends no notification"           "$(grep -c '^notify' "$STUB_LOG")" "0"
run reveal Example "" "" "custom:Nope"
check_eq "a hidden field that is not there exits 2" "$CODE" "2"
check_eq "and prints nothing"              "$(wc -c < "$OUT_FILE")" "0"

echo
echo "reveal: TOTP"
run reveal Example "" "" totp
check_eq "exits 0"                         "$CODE" "0"
check_eq "prints the current code, no newline" "$(bytes < "$OUT_FILE")" "$(printf '%s' 492039 | bytes)"
check_eq "asks rbw for the code"           "$(grep -c '^code Example' "$STUB_LOG")" "1"
if grep -q JBSWY3DPEHPK3PXP "$OUT_FILE"; then
  no "never prints the seed" "seed on stdout"
else
  ok "never prints the seed"
fi
STUB_CODE=110022 run reveal Example "" "" totp
check_eq "a later reveal gets a fresh code" "$(cat "$OUT_FILE")" "110022"

cat > "$ENTRIES/NoTotp.json" <<'JSON'
{"notes": "", "data": {"username": "someone", "password": "pw"}, "fields": []}
JSON
run reveal NoTotp "" "" totp
check_eq "an entry with no TOTP exits 1"   "$CODE" "1"
check_eq "and prints nothing"              "$(wc -c < "$OUT_FILE")" "0"

echo
echo "reveal: only the masked rows"
for ref in username notes uri:0 "custom:Account" "custom:Enabled" "custom:Untyped" bogus; do
  run reveal Example "" "" "$ref"
  check_eq "$ref exits 2"                  "$CODE" "2"
  check_eq "$ref prints nothing"           "$(wc -c < "$OUT_FILE")" "0"
done

echo
echo "reveal: failures"
run reveal Missing "" "" password
check_eq "a missing entry exits 1"         "$CODE" "1"
check_eq "a missing entry prints nothing"  "$(wc -c < "$OUT_FILE")" "0"

STUB_BROKEN=1 run reveal Example "" "" password
check_eq "an rbw error exits 1"            "$CODE" "1"
check_eq "an rbw error prints nothing"     "$(wc -c < "$OUT_FILE")" "0"

cat > "$ENTRIES/NoPassword.json" <<'JSON'
{"notes": "", "data": {"username": "someone", "password": null}, "fields": []}
JSON
run reveal NoPassword "" "" password
check_eq "an entry with no password exits 1" "$CODE" "1"
check_eq "and prints nothing"              "$(wc -c < "$OUT_FILE")" "0"

echo
echo "reveal: usage"
for args in "" "Example" "Example '' '' ''" "'' '' '' password"; do
  eval "run reveal $args"
  check_eq "reveal $args exits 1"          "$CODE" "1"
  check_eq "reveal $args prints nothing"   "$(wc -c < "$OUT_FILE")" "0"
done

echo
echo "reveal: turned off"
for ref in password totp "custom:Pin Code" username bogus; do
  OMARCHY_RBW_REVEAL=0 run reveal Example "" "" "$ref"
  check_eq "$ref exits 4"                  "$CODE" "4"
  check_eq "$ref prints nothing"           "$(wc -c < "$OUT_FILE")" "0"
done
OMARCHY_RBW_REVEAL=0 run reveal Missing "" "" password
check_eq "a missing entry exits 4 too"     "$CODE" "4"
OMARCHY_RBW_REVEAL=0 run reveal
check_eq "a call with no arguments exits 4 too" "$CODE" "4"
OMARCHY_RBW_REVEAL=0 run reveal Example
check_eq "a call with no ref exits 4 too"  "$CODE" "4"
OMARCHY_RBW_PREVIEW_CLIP=0 run reveal Example "" "" password
check_eq "masking previews does not turn reveal off" "$(cat "$OUT_FILE")" "correct horse battery"

echo
echo "reveal: a locked vault"
STUB_LOCKED=1 run reveal Example "" "" password
check_eq "exits 3"                         "$CODE" "3"
check_eq "prints nothing"                  "$(wc -c < "$OUT_FILE")" "0"
check_eq "checks the lock with rbw unlocked" "$(grep -c '^unlocked' "$STUB_LOG")" "1"
check_eq "never calls rbw unlock"          "$(grep -c '^unlock\b' "$STUB_LOG")" "0"
check_eq "never reads the entry"           "$(grep -cE '^(get|code)\b' "$STUB_LOG")" "0"
check_eq "sends no notification"           "$(grep -c '^notify' "$STUB_LOG")" "0"

STUB_LOCKED=1 run reveal Example "" "" bogus
check_eq "a ref that is not revealable still exits 2" "$CODE" "2"

run reveal Example "" "" password
check_eq "an unlocked vault checks the lock too" "$(grep -c '^unlocked' "$STUB_LOG")" "1"
check_eq "and never calls rbw unlock"      "$(grep -c '^unlock\b' "$STUB_LOG")" "0"

echo
echo "reveal: associations"
rm -rf "$XDG_STATE_HOME"
run reveal Example "" "" password
if [[ -e $ASSOC_FILE ]]; then
  no "reveal does not create the associations file" "$ASSOC_FILE exists"
else
  ok "reveal does not create the associations file"
fi

mkdir -p "$(dirname "$ASSOC_FILE")"
printf '%s' '{"version":1,"keys":{"word:github":{"names":["GitHub"],"at":1}}}' > "$ASSOC_FILE"
BEFORE=$(sha256sum < "$ASSOC_FILE")
run reveal Example "" "" password
check_eq "reveal does not change the associations file" "$(sha256sum < "$ASSOC_FILE")" "$BEFORE"

echo
echo "status: reveal settings"
run status
check_eq "status exits 0"                  "$CODE" "0"
check_eq "defaults: lock state first, reveal on, 15s" "$(cat "$OUT_FILE")" \
  "$(printf 'unlocked\nreveal=1\nreveal_after=15')"

OMARCHY_RBW_REVEAL=0 OMARCHY_RBW_REVEAL_AFTER=30 run status
check_eq "turned off with a 30s timeout"   "$(cat "$OUT_FILE")" \
  "$(printf 'unlocked\nreveal=0\nreveal_after=30')"

OMARCHY_RBW_PREVIEW_CLIP=0 run status
check_eq "masking previews leaves reveal on" "$(sed -n 2p "$OUT_FILE")" "reveal=1"

OMARCHY_RBW_REVEAL_AFTER=soon run status
check_eq "a timeout that is not seconds falls back to 15" "$(sed -n 3p "$OUT_FILE")" "reveal_after=15"

echo
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 )) || exit 1
