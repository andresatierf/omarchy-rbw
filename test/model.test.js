// Tests for Model.js, the plugin's display model.
//
//   node --test
//
// Model.js is pure by design, so it needs no QML, no shell and no vault: the
// ranking rules that decide what you actually see are exercised here rather
// than by opening the picker and squinting at it.

const test = require("node:test")
const assert = require("node:assert/strict")

const Model = require("../Model.js")

const SEP = "\u001f"

// A row as `omarchy-rbw list` emits one.
function row(name, sub, extra) {
  return Object.assign({ name: name, user: "", folder: "", sub: sub || "", glyph: "" }, extra || {})
}

function names(rows) {
  return rows.map(function (r) { return r.name })
}

test("parseList reads a well-formed payload", function () {
  const parsed = Model.parseList(JSON.stringify({
    context: { key: "firefox:github.com", label: "github.com" },
    rows: [row("GitHub", "andre")],
    suggested: [row("GitHub", "andre")],
    locked: false
  }))

  assert.equal(parsed.rows.length, 1)
  assert.equal(parsed.suggested.length, 1)
  assert.equal(parsed.contextKey, "firefox:github.com")
  assert.equal(parsed.contextLabel, "github.com")
  assert.equal(parsed.locked, false)
})

test("parseList treats unusable input as an empty vault rather than throwing", function () {
  // A truncated read, a helper that died mid-write, and a locked vault all have
  // to arrive as "nothing to draw" — the overlay has no other way to cope.
  for (const raw of ["", null, undefined, "not json", "{", "[]", "null"]) {
    const parsed = Model.parseList(raw)
    assert.deepEqual(parsed.rows, [], "rows for " + JSON.stringify(raw))
    assert.deepEqual(parsed.suggested, [])
    assert.equal(parsed.contextKey, "")
    assert.equal(parsed.contextLabel, "")
    assert.equal(parsed.locked, false)
  }
})

test("parseList reports a locked vault", function () {
  const parsed = Model.parseList(JSON.stringify({
    context: { key: "", label: "", muted: true }, suggested: [], rows: [], locked: true
  }))
  assert.equal(parsed.locked, true)
  assert.deepEqual(parsed.rows, [])
})

test("parseList defaults every missing key", function () {
  const parsed = Model.parseList("{}")
  assert.deepEqual(parsed.rows, [])
  assert.equal(parsed.contextKey, "")
  assert.equal(parsed.locked, false)
})

test("parseList survives rows that are not an array", function () {
  const parsed = Model.parseList(JSON.stringify({ rows: "nope", suggested: 7 }))
  assert.deepEqual(parsed.rows, [])
  assert.deepEqual(parsed.suggested, [])
})

test("rowKey separates two entries that share a name", function () {
  // A vault can hold "Google" in work/ and in private/. Keyed on name alone,
  // pinning one as a suggestion would silently drop the other from the list.
  assert.notEqual(Model.rowKey(row("Google", "work")), Model.rowKey(row("Google", "private")))
  assert.equal(Model.rowKey(row("Google", "work")), Model.rowKey(row("Google", "work")))
})

test("rowKey tolerates a missing row or missing fields", function () {
  assert.equal(Model.rowKey(null), "")
  assert.equal(Model.rowKey(undefined), "")
  assert.equal(Model.rowKey({}), SEP)
})

test("displayRows puts suggestions first and does not repeat them", function () {
  const rows = [row("Amazon", "a"), row("GitHub", "andre"), row("Zoom", "z")]
  const out = Model.displayRows(rows, [row("GitHub", "andre")], "")

  assert.deepEqual(names(out), ["GitHub", "Amazon", "Zoom"])
  assert.equal(out.length, 3, "GitHub must not appear twice")
  assert.equal(out[0].suggested, true)
  assert.equal(out[1].suggested, false)
})

test("displayRows stops pinning suggestions as soon as the user types", function () {
  // Suggestions are an opening offer, not a filter. Once there is a query the
  // list is the user's again: the suggested entry keeps its alphabetical place
  // and loses the marker, and a query it does not match excludes it outright.
  const rows = [row("Amazon", "shopping"), row("GitHub", "andre")]
  const suggested = [row("GitHub", "andre")]

  const matching = Model.displayRows(rows, suggested, "git")
  assert.deepEqual(names(matching), ["GitHub"])
  assert.equal(matching[0].suggested, false, "no marker once there is a query")

  const excluded = Model.displayRows(rows, suggested, "amazon")
  assert.deepEqual(names(excluded), ["Amazon"], "a suggestion the query misses is gone")
})

test("displayRows ranks a name match above a subtext match", function () {
  // Typing "gmail" should surface the entry called Gmail ahead of the many
  // entries that merely use a gmail address as their username.
  const rows = [
    row("Airbnb", "someone@gmail.com"),
    row("Gmail", "andre"),
    row("Netflix", "other@gmail.com")
  ]

  assert.deepEqual(names(Model.displayRows(rows, [], "gmail")), ["Gmail", "Airbnb", "Netflix"])
})

test("displayRows matching is case-insensitive and ignores surrounding space", function () {
  const rows = [row("GitHub", "andre")]
  for (const query of ["github", "GITHUB", "  GitHub  ", "hub"]) {
    assert.deepEqual(names(Model.displayRows(rows, [], query)), ["GitHub"], "query " + JSON.stringify(query))
  }
})

test("displayRows returns nothing when the query matches nothing", function () {
  assert.deepEqual(Model.displayRows([row("GitHub", "andre")], [], "zzz"), [])
})

test("displayRows skips rows and suggestions with no name", function () {
  const rows = [row("GitHub", "andre"), { sub: "orphan" }, null, row("", "empty")]
  const out = Model.displayRows(rows, [null, { sub: "x" }], "")

  assert.deepEqual(names(out), ["GitHub"])
})

test("displayRows carries the learned flag through", function () {
  const out = Model.displayRows([], [row("GitHub", "andre", { learned: true })], "")
  assert.equal(out[0].learned, true)
  assert.equal(out[0].suggested, true)
})

const ROLES = ["folder", "glyph", "learned", "masked", "name", "ref", "sub", "suggested", "user"]

test("displayRows emits every role as a string so the ListModel keeps its shape", function () {
  // QML infers a ListModel's roles from the first row appended. A later row
  // carrying undefined or a number where the first had a string loses the key.
  const out = Model.displayRows([{ name: "Sparse" }], [], "")

  assert.deepEqual(Object.keys(out[0]).sort(), ROLES)
  for (const key of ["name", "user", "folder", "sub", "glyph", "ref"]) {
    assert.equal(typeof out[0][key], "string", key + " must be a string")
  }
  assert.equal(typeof out[0].suggested, "boolean")
  assert.equal(typeof out[0].learned, "boolean")
  assert.equal(typeof out[0].masked, "boolean")
})

test("entry rows and field rows present identical roles", function () {
  // The picker pours both into one ListModel. If the two shapes differed, the
  // roles fixed by whichever was appended first would drop keys from the other.
  const entry = Model.displayRows([{ name: "GitHub" }], [], "")[0]
  const field = Model.parseFields(JSON.stringify({
    fields: [{ name: "Password", ref: "password", sub: "hidden", glyph: "x" }]
  }))[0]

  assert.deepEqual(Object.keys(entry).sort(), Object.keys(field).sort())
})

test("an entry row carries an empty ref", function () {
  assert.equal(Model.displayRows([{ name: "GitHub" }], [], "")[0].ref, "")
})

test("displayRows accepts junk where it expects arrays", function () {
  assert.deepEqual(Model.displayRows(null, null, ""), [])
  assert.deepEqual(Model.displayRows("nope", 7, ""), [])
  assert.deepEqual(Model.displayRows(undefined, undefined, undefined), [])
})

test("displayRows keeps the vault's order when there is no query", function () {
  const rows = [row("zeta"), row("alpha"), row("Mid")]
  // The helper already sorted; the model must not re-sort and undo it.
  assert.deepEqual(names(Model.displayRows(rows, [], "")), ["zeta", "alpha", "Mid"])
})

test("clampIndex holds the cursor inside a list that changed size", function () {
  assert.equal(Model.clampIndex(5, 3), 2, "past the end lands on the last row")
  assert.equal(Model.clampIndex(-1, 3), 0)
  assert.equal(Model.clampIndex(1, 3), 1, "an in-range cursor is left alone")
  assert.equal(Model.clampIndex(0, 0), 0, "an empty list has no cursor to keep")
  assert.equal(Model.clampIndex(4, 0), 0)
})

test("parseFields reads labels, selectors and hints", function () {
  const fields = Model.parseFields(JSON.stringify({
    fields: [
      { name: "Password", ref: "password", sub: "hidden", glyph: "x" },
      { name: "URI 1", ref: "uri:0", sub: "uri" }
    ]
  }))

  assert.deepEqual(fields.map(function (f) { return f.name }), ["Password", "URI 1"])
  assert.deepEqual(fields.map(function (f) { return f.ref }), ["password", "uri:0"])
  assert.equal(fields[0].sub, "hidden")
  assert.equal(fields[1].glyph, "", "a missing glyph is empty, never undefined")
})

test("parseFields drops a field with no selector", function () {
  // Without a ref there is no way to ask the helper for the value, so the row
  // would be a dead end on screen.
  const fields = Model.parseFields(JSON.stringify({
    fields: [{ name: "Mystery" }, { name: "Password", ref: "password" }]
  }))

  assert.deepEqual(fields.map(function (f) { return f.name }), ["Password"])
})

test("parseFields skips nameless fields and survives junk", function () {
  assert.deepEqual(Model.parseFields(JSON.stringify({ fields: [{ ref: "password" }, null] })), [])
  for (const raw of ["", null, undefined, "not json", "{}", "null", JSON.stringify({ fields: "nope" })]) {
    assert.deepEqual(Model.parseFields(raw), [], "raw " + JSON.stringify(raw))
  }
})

test("parseFields shows only what the helper put in the preview", function () {
  // The helper decides what may be shown, and says so in `sub`. A value sent
  // under any other key was not offered for display, so the model must not
  // promote it into a row and put it on screen.
  const fields = Model.parseFields(JSON.stringify({
    fields: [{
      name: "Password",
      ref: "password",
      sub: "••••••••",
      value: "hunter2",
      password: "hunter2"
    }]
  }))

  assert.deepEqual(Object.keys(fields[0]).sort(), ROLES)
  assert.equal(fields[0].sub, "••••••••")
  assert.equal(JSON.stringify(fields).indexOf("hunter2"), -1)
})

test("field rows can be filtered by the same ranking the entry list uses", function () {
  // Field mode reuses displayRows, so typing narrows the field list too.
  const fields = Model.parseFields(JSON.stringify({
    fields: [
      { name: "Password", ref: "password", sub: "hidden" },
      { name: "Username", ref: "username", sub: "text" },
      { name: "Recovery", ref: "custom:Recovery", sub: "hidden" }
    ]
  }))

  assert.deepEqual(names(Model.displayRows(fields, [], "user")), ["Username"])
  // A name match still beats a match that only landed in the hint.
  assert.deepEqual(names(Model.displayRows(fields, [], "hidden")), ["Password", "Recovery"])
})

// Reveal: which row, if any, is showing its real value after an overlay event.
// The overlay asks this one function rather than wiring each event by hand.

test("parseFields carries the helper's masked mark, and nothing else sets it", function () {
  const fields = Model.parseFields(JSON.stringify({
    fields: [
      { name: "Password", ref: "password", sub: "••••••••", masked: true },
      { name: "Account", ref: "custom:Account", sub: "acct", masked: "yes" },
      { name: "Username", ref: "username", sub: "me" }
    ]
  }))

  assert.deepEqual(fields.map(function (f) { return f.masked }), [true, false, false])
  assert.equal(Model.displayRows([{ name: "GitHub" }], [], "")[0].masked, false, "entry rows are never masked")
})

const PASSWORD = { ref: "password", masked: true }
const TOTP = { ref: "totp", masked: true }
const PIN = { ref: "custom:Pin Code", masked: true }

function toggle(row) {
  return { type: "toggle", ref: row ? row.ref : undefined, masked: row ? row.masked : undefined }
}

test("revealAfter: Alt+v on the Password row reveals it", function () {
  assert.equal(Model.revealAfter("", toggle(PASSWORD)), "password")
})

test("revealAfter: Alt+v on a hidden custom field reveals it", function () {
  assert.equal(Model.revealAfter("", toggle(PIN)), "custom:Pin Code")
})

test("revealAfter: Alt+v on the TOTP row reveals it", function () {
  assert.equal(Model.revealAfter("", toggle(TOTP)), "totp")
})

test("revealAfter: Alt+v again on the revealed row masks it", function () {
  assert.equal(Model.revealAfter("password", toggle(PASSWORD)), "")
  assert.equal(Model.revealAfter("totp", toggle(TOTP)), "")
  assert.equal(Model.revealAfter("custom:Pin Code", toggle(PIN)), "")
})

test("revealAfter: Alt+v on another masked row moves the reveal there", function () {
  assert.equal(Model.revealAfter("password", toggle(TOTP)), "totp")
  assert.equal(Model.revealAfter("totp", toggle(PIN)), "custom:Pin Code")
})

test("revealAfter: Alt+v does nothing on a row that is not masked", function () {
  const rows = [
    { ref: "username", masked: false },
    { ref: "notes", masked: false },
    { ref: "uri:0", masked: false },
    { ref: "custom:Account", masked: false },
    { ref: "custom:Enabled" },
    // The mark is what counts: a ref that looks secret is not enough.
    { ref: "password", masked: false },
    { ref: "totp" },
    { ref: "", masked: true },
    undefined
  ]
  for (const row of rows) {
    const what = JSON.stringify(row)
    assert.equal(Model.revealAfter("", toggle(row)), "", "nothing revealed, " + what)
    assert.equal(Model.revealAfter("password", toggle(row)), "password", "password revealed, " + what)
  }
})

test("revealAfter: moving the selection masks the reveal", function () {
  assert.equal(Model.revealAfter("password", { type: "select" }), "")
})

test("revealAfter: editing the filter masks the reveal", function () {
  assert.equal(Model.revealAfter("password", { type: "filter" }), "")
})

test("revealAfter: leaving field mode masks the reveal", function () {
  assert.equal(Model.revealAfter("password", { type: "leave-fields" }), "")
})

test("revealAfter: closing the overlay masks the reveal", function () {
  assert.equal(Model.revealAfter("password", { type: "close" }), "")
})

test("revealAfter: a copy or type action masks the reveal", function () {
  assert.equal(Model.revealAfter("password", { type: "act" }), "")
})

test("revealAfter: the timeout running out masks the reveal", function () {
  assert.equal(Model.revealAfter("password", { type: "timeout" }), "")
})

test("revealAfter: with nothing revealed, no event reveals anything but Alt+v", function () {
  for (const type of ["select", "filter", "leave-fields", "close", "act", "", undefined]) {
    assert.equal(Model.revealAfter("", { type: type }), "", String(type))
  }
  assert.equal(Model.revealAfter("", null), "")
  assert.equal(Model.revealAfter(undefined, undefined), "")
})

// parseStatus: what the overlay learns from `omarchy-rbw status` on every open.

test("parseStatus: reads the lock state and the reveal settings", function () {
  assert.deepEqual(Model.parseStatus("unlocked\nreveal=1\nreveal_after=15\n"),
    { state: "unlocked", reveal: true, revealAfter: 15 })
  assert.deepEqual(Model.parseStatus("locked\nreveal=0\nreveal_after=30\n"),
    { state: "locked", reveal: false, revealAfter: 30 })
})

test("parseStatus: a bare lock state, as an older helper prints it, keeps the defaults", function () {
  assert.deepEqual(Model.parseStatus("unlocked\n"),
    { state: "unlocked", reveal: true, revealAfter: 15 })
})

test("parseStatus: nonsense falls back to locked, reveal on, 15s", function () {
  for (const raw of ["", null, undefined, "reveal_after=-3\nreveal_after=x"]) {
    const got = Model.parseStatus(raw)
    assert.equal(got.revealAfter, 15, String(raw))
    assert.equal(got.reveal, true, String(raw))
    assert.notEqual(got.state, "unlocked", String(raw))
  }
})

// What a finished `omarchy-rbw reveal` does to the overlay, from its exit code
// and stdout.

test("revealResult: a locked vault asks for the unlock flow and shows nothing", function () {
  assert.deepEqual(Model.revealResult(3, ""), { value: "", unlock: true, disable: false, note: "" })
  // Even if something did reach stdout, a locked answer is never shown.
  assert.deepEqual(Model.revealResult(3, "leaked"), { value: "", unlock: true, disable: false, note: "" })
})

test("revealResult: a printed value is shown", function () {
  assert.deepEqual(Model.revealResult(0, "correct horse"), { value: "correct horse", unlock: false, disable: false, note: "" })
})

test("revealResult: failures keep the mask and leave a note", function () {
  assert.deepEqual(Model.revealResult(2, ""), { value: "", unlock: false, disable: false, note: "can't be revealed" })
  assert.deepEqual(Model.revealResult(1, ""), { value: "", unlock: false, disable: false, note: "couldn't reveal" })
  assert.deepEqual(Model.revealResult(0, ""), { value: "", unlock: false, disable: false, note: "couldn't reveal" })
  assert.deepEqual(Model.revealResult(-1, "partial"), { value: "", unlock: false, disable: false, note: "couldn't reveal" })
})

test("revealResult: reveal turned off since the overlay opened stops offering it", function () {
  assert.deepEqual(Model.revealResult(4, ""), { value: "", unlock: false, disable: true, note: "reveal is turned off" })
})
