#!/bin/bash

# Tests for emit_fields, the helper's policy on what the picker may show.
#
#   test/fields.test.sh
#
# emit_fields is the only place that decides whether a value is previewed or
# masked, and it is the one piece of this plugin where being wrong means a
# secret on screen. It needs nothing but $ENTRY, so it can be lifted out of the
# script and run against fixtures — no vault, no shell, no rbw.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
HELPER="$HERE/../bin/omarchy-rbw"

[[ -f $HELPER ]] || { echo "cannot find $HELPER" >&2; exit 1; }

# Lift the function and the two constants it reads out of the script, rather
# than sourcing it: sourcing would run its argument dispatch.
PREVIEW_CLIP=$(sed -n 's/^PREVIEW_CLIP=${OMARCHY_RBW_PREVIEW_CLIP:-\([0-9]*\)}$/\1/p' "$HELPER")
MASK=$(sed -n "s/^MASK='\(.*\)'$/\1/p" "$HELPER")
eval "$(sed -n '/^emit_fields() {/,/^}/p' "$HELPER")"

[[ -n $PREVIEW_CLIP && -n $MASK ]] || { echo "could not lift PREVIEW_CLIP/MASK" >&2; exit 1; }
declare -F emit_fields >/dev/null || { echo "could not lift emit_fields" >&2; exit 1; }

# Glyphs are irrelevant to the policy; give them stable stand-ins.
I_KEY=key; I_TOTP=totp; I_USER=user; I_FIELDS=field; I_NOTE=note
I_URI=uri; I_HIDDEN=hidden

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n     %s\n' "$1" "${2-}"; }

# sub for one ref, from the emit_fields output of the fixture in $ENTRY.
sub_for() {
  printf '%s' "$OUT" | jq -r --arg r "$1" '.fields[] | select(.ref == $r) | .sub'
}

check_eq() {
  local what="$1" got="$2" want="$3"
  [[ $got == "$want" ]] && ok "$what" || no "$what" "got [$got] want [$want]"
}

check_absent() {
  local what="$1" needle="$2"
  if printf '%s' "$OUT" | grep -qF -- "$needle"; then
    no "$what" "found [$needle] in the payload"
  else
    ok "$what"
  fi
}

# A fixture shaped like `rbw get --raw --full`, carrying one of everything.
ENTRY=$(cat <<'JSON'
{
  "notes": "first line\nsecond line",
  "data": {
    "username": "andre@example.com",
    "password": "correct-horse-battery",
    "totp": "JBSWY3DPEHPK3PXP",
    "uris": [{"uri": "https://example.com"}, {"uri": "androidapp://com.example"}]
  },
  "fields": [
    {"name": "Account", "type": "text", "value": "acct-12345"},
    {"name": "Remember", "type": "boolean", "value": "false"},
    {"name": "Untyped", "value": "plain"},
    {"name": "Pin Code", "type": "hidden", "value": "8341"},
    {"name": "Empty", "type": "text", "value": ""}
  ]
}
JSON
)

echo "emit_fields: previews and masks"
OUT=$(emit_fields)

check_eq "username is previewed"            "$(sub_for username)"       "andre@example.com"
check_eq "uri is previewed"                 "$(sub_for uri:0)"          "https://example.com"
check_eq "second uri is previewed"          "$(sub_for uri:1)"          "androidapp://com.example"
check_eq "text field is previewed"          "$(sub_for 'custom:Account')" "acct-12345"
check_eq "boolean field is previewed"       "$(sub_for 'custom:Remember')" "false"
check_eq "untyped field is previewed"       "$(sub_for 'custom:Untyped')" "plain"

check_eq "password is masked"               "$(sub_for password)"       "$MASK"
check_eq "hidden field is masked"           "$(sub_for 'custom:Pin Code')" "$MASK"
check_eq "totp is never previewed"          "$(sub_for totp)"           "generated on demand"

# The masks above are only worth anything if the value really did not travel.
check_absent "the password never leaves the helper" "correct-horse-battery"
check_absent "a hidden field never leaves the helper" "8341"
check_absent "the totp seed never leaves the helper" "JBSWY3DPEHPK3PXP"

check_eq "notes fold onto one line"         "$(sub_for notes)"          "first line · second line"

check_eq "a valueless field is dropped"     "$(printf '%s' "$OUT" | jq -r '[.fields[] | select(.ref == "custom:Empty")] | length')" "0"

# The overlay offers Alt+v only on the rows marked masked, so the mark must
# land on exactly the masked rows and nowhere else.
check_eq "masked rows are marked masked" \
  "$(printf '%s' "$OUT" | jq -r '[.fields[] | select(.masked == true) | .ref] | join(",")')" \
  "password,totp,custom:Pin Code"

# Every row must carry a selector, or the picker would draw a row it cannot act
# on.
check_eq "every row has a selector"         "$(printf '%s' "$OUT" | jq -r '[.fields[] | select((.ref // "") == "")] | length')" "0"

echo
echo "emit_fields: a long value is bounded"
ENTRY=$(python3 - <<'PY'
import json
print(json.dumps({"notes": "x" * 500, "data": {}, "fields": []}))
PY
)
OUT=$(emit_fields)
LEN=$(sub_for notes | wc -m)
# One over the clip is the ellipsis; wc -m counts the trailing newline too.
if (( LEN <= PREVIEW_CLIP + 2 )); then
  ok "a 500-character note is clipped to $PREVIEW_CLIP (+ellipsis)"
else
  no "a 500-character note is clipped" "preview was $LEN characters"
fi
check_eq "a clipped preview says so" "$(sub_for notes | grep -c '…$')" "1"

echo
echo "emit_fields: control characters never reach a row"
ENTRY=$(python3 - <<'PY'
import json
print(json.dumps({"notes": "a" + chr(0) + "b" + chr(16) + "c" + chr(27) + "d", "data": {}, "fields": []}))
PY
)
OUT=$(emit_fields)
if printf '%s' "$(sub_for notes)" | grep -qP '[\x00-\x1f]'; then
  no "control characters are stripped" "preview still holds one"
else
  ok "control characters are stripped"
fi

echo
echo "emit_fields: PREVIEW_CLIP=0 masks every value"
PREVIEW_CLIP=0
ENTRY=$(cat <<'JSON'
{"notes": "a note", "data": {"username": "someone", "uris": [{"uri": "https://example.com"}]},
 "fields": [{"name": "Account", "type": "text", "value": "acct-12345"}]}
JSON
)
OUT=$(emit_fields)
check_eq "username is masked"     "$(sub_for username)"         "$MASK"
check_eq "notes are masked"       "$(sub_for notes)"            "$MASK"
check_eq "uri is masked"          "$(sub_for uri:0)"            "$MASK"
check_eq "text field is masked"   "$(sub_for 'custom:Account')" "$MASK"
check_absent "no value survives" "acct-12345"

echo
echo "$PASS passed, $FAIL failed"
(( FAIL == 0 )) || exit 1
