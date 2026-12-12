// Display model for the rbw picker: everything between `omarchy-rbw list` and
// the rows on screen. Pure functions only — no Process, no Quickshell, no
// filesystem. The overlay owns all I/O and hands the results in, which is what
// lets this file be required from node and tested on its own.
//
// This file decides nothing about what may be shown. It shapes and orders
// whatever the helper sent, and the helper is what withholds a secret: a
// password, a hidden field or a TOTP code arrives already masked. Adding a
// value to a row here would mean the helper had sent it, which is the only
// place that choice is made. A value revealed with Alt+v never passes through
// here either: this file only decides *when* the overlay must drop it.

// One list payload from the helper, normalized so the caller never has to think
// about a truncated read, a locked vault or a missing key. A parse failure and
// a locked vault both arrive here as "no rows", which is exactly how the
// overlay wants to draw them.
function parseList(raw) {
  var parsed = null
  try {
    parsed = JSON.parse(raw || "null")
  } catch (e) {
    parsed = null
  }

  var context = (parsed && parsed.context) || {}

  return {
    rows: (parsed && Array.isArray(parsed.rows)) ? parsed.rows : [],
    suggested: (parsed && Array.isArray(parsed.suggested)) ? parsed.suggested : [],
    contextKey: String(context.key || ""),
    contextLabel: String(context.label || ""),
    locked: !!(parsed && parsed.locked)
  }
}

// Identity for de-duplication. Name alone is not unique — a vault can hold two
// entries called "Google" in different folders — so the subtext joins in, on a
// unit separator that cannot occur in either half.
function rowKey(row) {
  if (!row) return ""
  return String(row.name || "") + "\u001f" + String(row.sub || "")
}

// The shape the overlay's ListModel wants. Kept flat and all-strings: a
// ListModel infers its roles from the first row it is given, so a missing or
// differently-typed key on a later row would be silently dropped.
//
// `ref` is what an entry row does not need and a field row cannot do without:
// the selector the helper resolves a single field by. Entry rows carry an empty
// one so both kinds of row present identical roles and can share one model.
function displayRow(row, suggested) {
  return {
    name: String(row.name || ""),
    user: String(row.user || ""),
    folder: String(row.folder || ""),
    sub: String(row.sub || ""),
    glyph: String(row.glyph || ""),
    ref: String(row.ref || ""),
    suggested: suggested === true,
    learned: row.learned === true,
    // Set by the helper on the rows it masked, and only those: the one thing
    // that makes Alt+v mean anything on a row.
    masked: row.masked === true
  }
}

// The rows to draw, in order.
//
// Two rules, in this order:
//
// Suggestions for the focused window come first and give up their place in the
// alphabet, so the credential you came for is already selected and no entry is
// ever on screen twice. They are an opening offer rather than a filter: pass an
// empty query to see them, and they fold away as soon as the user types.
//
// Then a name match beats a match that only landed in the subtext, so typing
// "gmail" surfaces the entry called Gmail ahead of the 160 rows that merely use
// a gmail address.
function displayRows(rows, suggested, query) {
  var values = Array.isArray(rows) ? rows : []
  var hits = Array.isArray(suggested) ? suggested : []
  var needle = String(query || "").trim().toLowerCase()

  var primary = []
  var secondary = []
  var pinned = {}

  if (needle.length === 0) {
    for (var s = 0; s < hits.length; s++) {
      var hit = hits[s]
      if (!hit || !hit.name) continue
      pinned[rowKey(hit)] = true
      primary.push(displayRow(hit, true))
    }
  }

  for (var i = 0; i < values.length; i++) {
    var row = values[i]
    if (!row || !row.name) continue
    if (pinned[rowKey(row)]) continue

    if (needle.length === 0) {
      primary.push(displayRow(row, false))
      continue
    }

    if (String(row.name).toLowerCase().indexOf(needle) >= 0)
      primary.push(displayRow(row, false))
    else if (String(row.sub || "").toLowerCase().indexOf(needle) >= 0)
      secondary.push(displayRow(row, false))
  }

  return primary.concat(secondary)
}

// Where the cursor lands once the list underneath it has changed size. Clamps
// into range rather than resetting to the top, so narrowing a filter keeps the
// selection near whatever the user was looking at.
function clampIndex(index, count) {
  if (count <= 0) return 0
  if (index >= count) return count - 1
  if (index < 0) return 0
  return index
}

// The fields of one entry, as `omarchy-rbw fields` reports them: a label, a
// selector, a glyph, and a preview the helper already decided was safe to show
// (a mask, for the ones that were not). Choosing a field only names it; the
// value is fetched by a separate `act` in the helper's own short-lived process,
// which is why a masked field is still perfectly usable.
//
// Rows come back in the same shape as entry rows, so the picker filters and
// draws both through one model and one delegate. A field with no selector is
// dropped: there would be no way to act on it.
function parseFields(raw) {
  var parsed = null
  try {
    parsed = JSON.parse(raw || "null")
  } catch (e) {
    parsed = null
  }

  var list = (parsed && Array.isArray(parsed.fields)) ? parsed.fields : []
  var out = []

  for (var i = 0; i < list.length; i++) {
    var field = list[i]
    if (!field || !field.name || !field.ref) continue
    out.push(displayRow({
      name: field.name,
      sub: field.sub,
      glyph: field.glyph,
      ref: field.ref,
      masked: field.masked
    }, false))
  }

  return out
}

// Whether Alt+v means anything on a field row: only the rows the helper masks
// (the password, hidden custom fields and the TOTP code), which it marks
// `masked`. The helper refuses every other ref anyway; this keeps the key from
// even asking.
function canReveal(row) {
  return !!row && row.masked === true && String(row.ref || "") !== ""
}

// Which row shows its real value once `event` has happened, given the row
// showing one now ("" for none). This is the whole masking policy: the overlay
// reports what happened and masks whenever the answer is not the row it is
// already showing.
//
// A reveal is the one secret the overlay ever holds, so it survives nothing
// but the absence of an event about it. Alt+v ("toggle") on the revealed row
// hides it, on another revealable row moves the reveal there — one value at a
// time — and on any other row does nothing. Every other event masks it:
// "select", "filter", "leave-fields", "close", "act" and "timeout". A toggle
// carries the row it was pressed on as `event.row`.
function revealAfter(revealed, event) {
  var current = String(revealed || "")
  var type = (event && event.type) || ""
  if (type === "toggle") {
    var row = event.row
    if (!canReveal(row)) return current
    var ref = String(row.ref)
    return ref === current ? "" : ref
  }
  // Selection, filter, leaving field mode, closing, a copy or type, the
  // timeout — and any event this list does not know, so a new one fails closed.
  return ""
}

// How long a revealed value stays on screen when the helper does not say,
// matching the helper's own default. The overlay starts from this too.
var DEFAULT_REVEAL_AFTER = 15

// One `omarchy-rbw status` reply: the lock state alone on the first line, then
// the reveal settings as key=value lines. Anything missing or malformed keeps
// the helper's own defaults (reveal on, 15s), and a state that is not one the
// helper prints reads as "" so the overlay takes the unlock path. The helper
// still refuses a reveal it has turned off, so a wrong guess here only shows a
// hint for a key that then reports "reveal is turned off".
function parseStatus(raw) {
  var lines = String(raw || "").split("\n")
  var first = lines[0].trim()
  var out = {
    state: ["unlocked", "locked", "unavailable"].indexOf(first) >= 0 ? first : "",
    reveal: true,
    revealAfter: DEFAULT_REVEAL_AFTER
  }
  for (var i = 1; i < lines.length; i++) {
    var m = /^\s*([a-z_]+)=(.*?)\s*$/.exec(lines[i])
    if (!m) continue
    if (m[1] === "reveal") out.reveal = m[2] !== "0"
    else if (m[1] === "reveal_after" && /^[0-9]+$/.test(m[2]) && Number(m[2]) > 0)
      out.revealAfter = Number(m[2])
  }
  return out
}

// What `omarchy-rbw reveal` exits with besides 0 (printed) and 1 (any other
// failure). The helper names the same numbers; nothing else reads them.
var REVEAL_NOT_REVEALABLE = 2
var REVEAL_LOCKED = 3
var REVEAL_OFF = 4

// What the overlay does with a finished `omarchy-rbw reveal`: the value to
// show, whether to run the unlock flow, whether to stop offering Alt+v (reveal
// was turned off since the overlay opened), or a short note for the row. A
// locked vault shows nothing, even after the unlock succeeds: the user asks
// again with Alt+v.
function revealResult(code, value) {
  var out = { value: "", unlock: false, disable: false, note: "" }
  if (code === REVEAL_LOCKED) {
    out.unlock = true
    return out
  }
  var text = String(value || "")
  if (code === 0 && text.length > 0) {
    out.value = text
    return out
  }
  out.disable = code === REVEAL_OFF
  out.note = code === REVEAL_NOT_REVEALABLE ? "can't be revealed"
    : code === REVEAL_OFF ? "reveal is turned off"
    : "couldn't reveal"
  return out
}

if (typeof module !== "undefined") {
  module.exports = {
    parseList: parseList,
    rowKey: rowKey,
    displayRow: displayRow,
    displayRows: displayRows,
    clampIndex: clampIndex,
    parseFields: parseFields,
    canReveal: canReveal,
    revealAfter: revealAfter,
    parseStatus: parseStatus,
    revealResult: revealResult,
    DEFAULT_REVEAL_AFTER: DEFAULT_REVEAL_AFTER
  }
}
