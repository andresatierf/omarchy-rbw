import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Ui
import "Model.js" as Model

// Bitwarden (rbw) vault picker.
//
// The list and every action come from `omarchy-rbw`, which runs as its own
// short-lived process. What the overlay holds is whatever that helper chose to
// send: entry names, usernames, folders, and — in the field list — a preview of
// each value it judged safe to show. The password, any field rbw marks hidden,
// and the TOTP code arrive masked; `emit_fields` in the helper is the whole of
// that policy.
//
// The security rule: this overlay receives one secret, only when the user
// explicitly asks for it, and drops it as soon as possible. That is a
// deliberate loosening of the original rule, "the overlay never receives a
// secret". Alt+v in field mode runs `omarchy-rbw reveal` for the selected
// masked row and holds the answer in `revealState` — never in
// the field list or the display model. `Model.revealAfter` decides when it is
// dropped, which is on anything else the user does: moving the selection,
// editing the filter, leaving field mode, closing, or any copy or type — and
// after OMARCHY_RBW_REVEAL_AFTER seconds regardless. OMARCHY_RBW_REVEAL=0 turns
// reveal off; both settings come from `omarchy-rbw status` on every open.
//
// `omarchy-rbw list` also reports which entries suit the focused window, so the
// credential you came for is usually the one already selected. Picking an entry
// teaches that pairing; see the `learn` verb in omarchy-rbw.
//
// Nothing is drawn until the vault is known to be unlocked. rbw's agent asks
// for the master password through pinentry, which is an ordinary toplevel
// window: it would open *underneath* this overlay, where it cannot be answered
// and cannot be seen.
Item {
  id: root

  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null

  // The helper ships in this plugin's own bin/, which is not on PATH. The shell
  // stamps __sourceDir onto every manifest it loads, so ask the manifest where
  // we were installed rather than guessing at a path. A bare name is the
  // fallback: someone who put the helper on PATH themselves still gets a
  // working picker.
  readonly property string pluginDir: (root.manifest && root.manifest.__sourceDir) || ""
  readonly property string helper: root.pluginDir === ""
    ? "omarchy-rbw"
    : root.pluginDir + "/bin/omarchy-rbw"

  property bool opened: false
  property string filterText: ""
  property int selectedIndex: 0
  property bool cursorActive: false
  property var rows: []
  property var suggested: []
  property string contextKey: ""
  property string contextLabel: ""
  property bool loading: false
  property bool locked: false
  property bool unlocking: false
  // Set while an unlock started by Alt+v runs: on success the card comes back
  // as it was, on the same field list and row, rather than opening afresh.
  property bool resumeAfterUnlock: false

  // Field mode: the same card, listing what one entry stores rather than the
  // vault. `fieldEntry` is the row we descended from, kept so an action can
  // name its entry and so Escape has somewhere to go back to.
  property bool fieldMode: false
  property var fields: []
  property var fieldEntry: null
  property string entryFilterText: ""

  // The one secret the overlay may hold: which row Alt+v is about, and either
  // that it is still being fetched (`pending`), its value, or why it failed
  // (`note`, shown beside the mask). Kept here, beside the model rather than in
  // it, so no list or ListModel ever carries the value, and always replaced
  // whole, so masking is one assignment and bindings see every change.
  // `revealGeneration` moves on every mask, so an answer that arrives after it
  // is recognised and thrown away.
  readonly property var noReveal: ({ ref: "", pending: false, value: "", note: "" })
  property var revealState: root.noReveal
  property int revealGeneration: 0
  // The reveal settings, learned from `status` on every open. Off hides the
  // Alt+v hint and ignores the key; the helper refuses a reveal regardless.
  property bool revealAllowed: true
  property int revealAfterSeconds: Model.DEFAULT_REVEAL_AFTER
  // How much taller the revealed row is than a normal one, once a long value
  // has wrapped. The list grows by this much, up to maxListHeight; past that
  // keepRevealedInView scrolls the row into view instead.
  property int revealExtraHeight: 0

  // Suggestions are an opening offer, not a filter: the moment you type, the
  // list is yours again and the banner gets out of the way.
  readonly property bool showSuggestions: !root.fieldMode
    && root.suggested.length > 0 && root.filterText.length === 0

  // Shares the [menu] surface tokens, so any theme that styles the Omarchy
  // menu styles this the same way.
  property color background: Color.menu.background
  property color foreground: Color.menu.text
  property color border: Color.menu.border
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property color scrim: Color.menu.scrim
  property color selectedBackground: Color.menu.selectedBackground
  property color selectedText: Color.menu.selectedText
  readonly property int cornerRadius: Style.cornerRadius
  property string fontFamily: Style.font.menuFamily
  property int contentMargin: Style.spacing.panelPadding
  property int headerHeight: Math.max(Style.space(34), Style.font.title + Style.spacing.controlPaddingY * 2)
  property int footerHeight: Math.max(Style.space(22), Style.font.caption + Style.spacing.controlPaddingY)
  property int contentSpacing: Style.spacing.md
  property int bannerHeight: Math.max(Style.space(20), Style.font.bodySmall + Style.spacing.controlPaddingY)
  property int rowHeight: Math.max(Style.space(58), Style.font.body + Style.font.caption + Style.spacing.rowPaddingX * 2)
  property int cardWidth: Math.min(Style.space(720), panel.width - Style.gapsOut * 2)

  readonly property int rowSpacing: Style.space(2)
  readonly property int rowPitch: rowHeight + rowSpacing
  // What the card spends on chrome: borders, padding, header, footer, and the
  // two gaps around the list.
  readonly property int chromeHeight: card.contentTopInset + card.contentBottomInset
    + headerHeight + footerHeight + contentSpacing * 2
    + (root.showSuggestions ? bannerHeight + contentSpacing : 0)
  readonly property int maxCardHeight: Math.min(Style.space(700), panel.height - Style.gapsOut * 2)
  readonly property int maxListHeight: Math.max(rowPitch, maxCardHeight - chromeHeight)
  // Whole rows, and no more of them than there are results: the card shrinks to
  // its content rather than leaving dead space under the hints, and never slices
  // a row in half against the footer.
  readonly property int fittedListHeight: Math.floor((maxListHeight + rowSpacing) / rowPitch) * rowPitch - rowSpacing
  readonly property int listHeight: displayModel.count === 0
    ? Math.min(maxListHeight, rowPitch * 3)
    : Math.min(maxListHeight, root.revealExtraHeight
        + Math.max(rowHeight, Math.min(displayModel.count * rowPitch - rowSpacing, fittedListHeight)))
  property int cardHeight: chromeHeight + listHeight

  readonly property string entryHints: "Enter autotype   Alt+2 user   Alt+3 pass   Alt+4 totp   Alt+c/u/t copy   Alt+m fields   Alt+p pin   Alt+s sync"
  readonly property string fieldHints: "Enter copy   Alt+c copy   Alt+t type   "
    + (root.revealAllowed ? "Alt+v " + (root.revealState.value !== "" ? "hide" : "reveal") + "   " : "")
    + "Esc back"
  readonly property string hints: root.fieldMode ? root.fieldHints : root.entryHints

  readonly property string suggestGlyph: "\uf0eb"
  readonly property string learnedGlyph: "\uf005"

  function open(payloadJson) {
    // A pinentry prompt is already on screen and waiting; a second summon must
    // not stack another one behind it.
    if (root.unlocking || statusProc.running) return
    statusProc.collected = ""
    statusProc.running = true
  }

  // Open the card on a fresh entry list.
  function showCard() {
    root.opened = true
    root.fieldMode = false
    root.fields = []
    root.fieldEntry = null
    root.filterText = ""
    root.entryFilterText = ""
    root.selectedIndex = 0
    root.cursorActive = true
    root.disarmPointer()
    root.reload()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() {
    root.revealEvent("close")
    root.opened = false
  }

  function dismiss() {
    root.revealEvent("close")
    root.opened = false
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide((root.manifest && root.manifest.id) || "io.github.andresatierf.rbw")
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  // Cheap enough to re-run on every summon (~0.25s for 550 entries), which
  // keeps the list honest after a sync or an edit in another client.
  function reload() {
    if (listProc.running) return
    root.loading = true
    listProc.collected = ""
    listProc.running = true
  }

  function loadRows(raw) {
    var parsed = Model.parseList(raw)
    root.rows = parsed.rows
    root.suggested = parsed.suggested
    root.contextKey = parsed.contextKey
    root.contextLabel = parsed.contextLabel
    root.locked = parsed.locked
    root.loading = false
    root.rebuildDisplay()
  }

  function rebuildDisplay() {
    // Rows about to be replaced under the pointer must not be allowed to claim
    // the cursor on their way in.
    root.disarmPointer()

    // Field rows arrive in the entry-row shape, so one model, one delegate and
    // one filter serve both lists. Fields have no suggestions to pin.
    var rows = root.fieldMode
      ? Model.displayRows(root.fields, [], root.filterText)
      : Model.displayRows(root.rows, root.suggested, root.filterText)

    displayModel.clear()
    for (var i = 0; i < rows.length; i++) {
      var row = rows[i]
      displayModel.append({
        name: row.name,
        user: row.user,
        folder: row.folder,
        sub: row.sub,
        glyph: row.glyph,
        ref: row.ref,
        suggested: row.suggested,
        learned: row.learned,
        masked: row.masked
      })
    }

    root.selectedIndex = Model.clampIndex(root.selectedIndex, displayModel.count)
    root.cursorActive = displayModel.count > 0

    Qt.callLater(function() {
      if (displayModel.count > 0) resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    })
  }

  function select(delta) {
    if (displayModel.count === 0) return
    root.disarmPointer()
    if (!root.cursorActive) {
      root.cursorActive = true
      root.selectedIndex = delta < 0 ? displayModel.count - 1 : 0
    } else {
      root.selectedIndex = (root.selectedIndex + delta + displayModel.count) % displayModel.count
    }
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  function selectPage(delta) {
    if (displayModel.count === 0) return
    var visibleRows = Math.max(1, Math.floor(resultList.height / root.rowHeight))
    var next = root.selectedIndex + delta * visibleRows
    if (next < 0) next = 0
    if (next >= displayModel.count) next = displayModel.count - 1
    root.disarmPointer()
    root.cursorActive = true
    root.selectedIndex = next
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  function selectEdge(toEnd) {
    if (displayModel.count === 0) return
    root.disarmPointer()
    root.cursorActive = true
    root.selectedIndex = toEnd ? displayModel.count - 1 : 0
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  function setFilter(nextFilter) {
    root.revealEvent("filter")
    root.filterText = nextFilter
    root.selectedIndex = 0
    root.cursorActive = true
    root.rebuildDisplay()
  }

  // Called wherever the list is rebuilt or the cursor is placed by anything
  // other than the pointer, so the next hover event has to prove real movement
  // before it may take the selection.
  function disarmPointer() {
    pointerGate.reset()
  }

  function selectFromPointer(index, item, mouse) {
    if (!pointerGate.moved(item, mouse)) return
    root.cursorActive = true
    root.selectedIndex = index
  }

  function currentRow() {
    if (!root.cursorActive || root.selectedIndex < 0 || root.selectedIndex >= displayModel.count) return null
    return displayModel.get(root.selectedIndex) || null
  }

  // Actions are argv, never a shell string: an entry named `; rm -rf ~` is
  // just an awkward name.
  //
  // In field mode the entry comes from where we descended and the highlighted
  // row supplies the selector, so one `act` covers both lists.
  function act(action, fieldRef) {
    var entry = root.fieldMode ? root.fieldEntry : root.currentRow()
    if (!entry) return

    // A field action with no selector would reach the helper as "act on
    // nothing" and close the picker as though it had worked. Stay open and say
    // so instead: the only way here is a bug on our side.
    if (root.fieldMode && !fieldRef) {
      console.warn("rbw: field action", action, "has no selector; not acting")
      return
    }

    root.revealEvent("act")
    root.dismiss()
    Quickshell.execDetached([root.helper, "act", action,
      entry.name, entry.user, entry.folder, root.contextKey, fieldRef || ""])
  }

  // Descend into one entry's fields. The helper answers with labels and
  // selectors only, so nothing secret crosses into the shell to be listed.
  function openFields() {
    if (root.fieldMode || fieldsProc.running) return
    var row = root.currentRow()
    if (!row) return

    root.fieldEntry = { name: row.name, user: row.user, folder: row.folder }
    fieldsProc.collected = ""
    fieldsProc.command = [root.helper, "fields", row.name, row.user, row.folder]
    fieldsProc.running = true
  }

  function loadFields(raw) {
    var fields = Model.parseFields(raw)
    if (fields.length === 0) {
      // An entry with nothing addressable would be an empty card with no way
      // out but Escape. Stay where we are instead.
      root.fieldEntry = null
      return
    }

    // The entry list's filter is put aside rather than dropped: coming back up
    // should land where you left, not at the top of 550 rows.
    root.entryFilterText = root.filterText
    root.fields = fields
    root.fieldMode = true
    root.filterText = ""
    root.selectedIndex = 0
    root.cursorActive = true
    root.rebuildDisplay()
  }

  function closeFields() {
    root.revealEvent("leave-fields")
    root.fieldMode = false
    root.fields = []
    root.fieldEntry = null
    root.filterText = root.entryFilterText
    root.entryFilterText = ""
    root.selectedIndex = 0
    root.cursorActive = true
    root.rebuildDisplay()
  }

  // Reveal. Every event that could end a reveal is reported here, and
  // Model.revealAfter says which row, if any, should show its value afterwards.
  // Anything but the row already showing means mask first: one value at a time.
  function revealEvent(type, row) {
    var state = root.revealState
    var shown = state.pending || state.value !== "" ? state.ref : ""
    var next = Model.revealAfter(shown, { type: type, row: row })
    if (next === shown) return
    root.maskReveal()
    if (next !== "") root.requestReveal(next)
  }

  function toggleReveal() {
    if (!root.fieldMode || !root.fieldEntry || !root.revealAllowed) return
    root.revealEvent("toggle", root.currentRow())
  }

  // Drop the secret: the state emptied, any reveal still running killed, and
  // whatever it might still say marked stale.
  function maskReveal() {
    root.revealGeneration++
    root.revealState = root.noReveal
    revealTimer.stop()
    if (revealProc.running) revealProc.running = false
  }

  function requestReveal(ref) {
    root.revealState = { ref: ref, pending: true, value: "", note: "" }
    // A reveal being killed finishes in its own time; the next one starts from
    // its exit handler instead.
    if (!revealProc.running) root.launchReveal()
  }

  function launchReveal() {
    var entry = root.fieldEntry
    if (!entry || !root.revealState.pending || revealProc.running) return
    revealProc.ref = root.revealState.ref
    revealProc.generation = root.revealGeneration
    revealProc.exitSeen = false
    revealProc.streamSeen = false
    revealProc.value = ""
    // argv, never a shell string, and the value only ever comes back on stdout.
    revealProc.command = [root.helper, "reveal", entry.name, entry.user, entry.folder, revealProc.ref]
    revealProc.running = true
  }

  // Runs once both the exit code and the whole of stdout are in, in whichever
  // order the two arrive.
  function finishReveal() {
    if (!revealProc.exitSeen || !revealProc.streamSeen) return
    var ref = revealProc.ref
    var value = revealProc.value
    var code = revealProc.code
    revealProc.value = ""

    var state = root.revealState
    if (revealProc.generation !== root.revealGeneration || !state.pending || ref !== state.ref) {
      // Masked while it ran. Throw the answer away; start the reveal that was
      // asked for meanwhile, if any.
      if (state.pending) Qt.callLater(root.launchReveal)
      return
    }

    var result = Model.revealResult(code, value)
    if (result.unlock) {
      root.revealState = root.noReveal
      root.unlockForReveal()
    } else if (result.value !== "") {
      root.revealState = { ref: ref, pending: false, value: result.value, note: "" }
      // Every reveal starts its own countdown, so revealing again restarts it.
      revealTimer.restart()
    } else {
      root.revealState = { ref: ref, pending: false, value: "", note: result.note }
      if (result.disable) root.revealAllowed = false
    }
  }

  Timer {
    id: revealTimer
    interval: root.revealAfterSeconds * 1000
    repeat: false
    onTriggered: root.revealEvent("timeout")
  }

  // The vault locked itself while we were open. `reveal` refused rather than
  // prompt, because a pinentry would open behind this card. Get out of its way
  // and run the same unlock as on open. Nothing is revealed afterwards: the
  // row comes back masked, and Alt+v asks again.
  function unlockForReveal() {
    if (root.unlocking) return
    root.resumeAfterUnlock = true
    root.unlocking = true
    root.opened = false
    unlockProc.running = true
  }

  // Back from an unlock started by Alt+v: the card as it was, field mode,
  // filter and selection intact.
  function resume() {
    root.opened = true
    root.disarmPointer()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // The list can only grow so far, so a value that wraps onto many lines can
  // push the revealed row past the bottom of the view. Scroll it back into
  // view; a row taller than the whole list is shown from its first line, and
  // the rest scrolls with the wheel without moving the selection (the pointer
  // gate ignores rows passing under a still pointer), so nothing masks it.
  function keepRevealedInView() {
    if (root.revealState.value === "" || displayModel.count === 0) return
    resultList.forceLayout()
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  onRevealExtraHeightChanged: Qt.callLater(root.keepRevealedInView)
  onSelectedIndexChanged: root.revealEvent("select")
  onOpenedChanged: if (!root.opened) root.revealEvent("close")

  // "Suggest here": pin the highlighted entry to the focused window without
  // acting on it, for a site whose title matches nothing it stores.
  function pin(remember) {
    if (!root.contextKey || root.fieldMode) return
    if (remember) {
      var row = root.currentRow()
      if (!row) return
      Quickshell.execDetached([root.helper, "learn", root.contextKey, row.name])
    } else {
      Quickshell.execDetached([root.helper, "forget", root.contextKey])
    }
    Qt.callLater(function() { root.reload() })
  }

  function syncVault() {
    root.dismiss()
    Quickshell.execDetached([root.helper, "sync"])
  }

  ListModel { id: displayModel }

  // The card is drawn wherever the pointer already happens to be, and a row
  // arriving under a stationary pointer raises hover events as if the user had
  // moved onto it. Without this gate the picker opens with whatever row landed
  // under the mouse selected instead of the first one — and, worse, with the
  // suggestion for the focused window no longer the thing Enter would act on.
  PointerMoveGate {
    id: pointerGate
    referenceItem: card
  }

  // The one process whose output is a secret. Collected whole rather than by
  // line, so a value is never split or has its line breaks eaten.
  Process {
    id: revealProc
    property string ref: ""
    property int generation: 0
    property int code: -1
    property bool exitSeen: false
    property bool streamSeen: false
    property string value: ""
    stdout: StdioCollector {
      id: revealOut
      waitForEnd: true
      onStreamFinished: {
        revealProc.value = String(revealOut.text || "")
        revealProc.streamSeen = true
        root.finishReveal()
      }
    }
    onExited: function(exitCode, exitStatus) {
      revealProc.code = exitCode
      revealProc.exitSeen = true
      root.finishReveal()
    }
  }

  // The gate. `status` never prompts, so this cannot be what puts a dialog
  // behind us.
  Process {
    id: statusProc
    command: [root.helper, "status"]
    property string collected: ""
    stdout: SplitParser {
      onRead: function(data) { statusProc.collected += data + "\n" }
    }
    onExited: function(exitCode, exitStatus) {
      var status = Model.parseStatus(statusProc.collected)
      root.revealAllowed = status.reveal
      root.revealAfterSeconds = status.revealAfter
      if (status.state === "unlocked") {
        root.showCard()
      } else {
        // Unlock with nothing of ours on screen, then open on the way back.
        root.unlocking = true
        unlockProc.running = true
      }
    }
  }

  Process {
    id: unlockProc
    command: [root.helper, "unlock"]
    onExited: function(exitCode, exitStatus) {
      root.unlocking = false
      var resuming = root.resumeAfterUnlock
      root.resumeAfterUnlock = false
      if (exitCode === 0) {
        if (resuming) root.resume()
        else root.showCard()
      } else {
        // A cancelled or failed unlock leaves nothing open: omarchy-rbw has
        // already said why, and opening an empty picker would only be noise.
        // The summon still marked us open in the shell, so hand that back.
        root.dismiss()
      }
    }
  }

  // Labels and selectors for one entry. Values are withheld by the helper, so
  // what comes back over this pipe is safe to hold and to draw.
  Process {
    id: fieldsProc
    property string collected: ""
    stdout: SplitParser {
      onRead: function(data) { fieldsProc.collected += data }
    }
    onExited: function(exitCode, exitStatus) {
      root.loadFields(exitCode === 0 ? fieldsProc.collected : "")
    }
  }

  Process {
    id: listProc
    command: [root.helper, "list"]
    property string collected: ""
    stdout: SplitParser {
      onRead: function(data) { listProc.collected += data }
    }
    onExited: function(exitCode, exitStatus) {
      root.loadRows(listProc.collected)
    }
  }

  PanelWindow {
    id: panel
    visible: root.opened
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "andresatierf-rbw"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: root.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          var alt = (event.modifiers & Qt.AltModifier) !== 0

          if (event.key === Qt.Key_Escape) {
            // Escape unwinds one step at a time: the filter, then the field
            // list, then the picker.
            if (root.filterText) root.setFilter("")
            else if (root.fieldMode) root.closeFields()
            else root.dismiss()
            event.accepted = true
            return
          }

          // Field mode borrows only copy and type. Everything else on the
          // entry list would either be meaningless here or act on the wrong
          // thing, so it is left alone rather than silently reinterpreted.
          if (root.fieldMode) {
            var field = root.currentRow()
            if (alt) {
              switch (event.key) {
                case Qt.Key_C: root.act("copy-field", field && field.ref); event.accepted = true; return
                case Qt.Key_3:
                case Qt.Key_T: root.act("type-field", field && field.ref); event.accepted = true; return
                case Qt.Key_V: root.toggleReveal(); event.accepted = true; return
              }
            }
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
              root.act("copy-field", field && field.ref)
              event.accepted = true
              return
            }
          }

          // The old rofi-rbw bindings, kept intact.
          if (alt && !root.fieldMode) {
            switch (event.key) {
              case Qt.Key_1: root.act("autotype"); event.accepted = true; return
              case Qt.Key_2: root.act("type-username"); event.accepted = true; return
              case Qt.Key_3: root.act("type-password"); event.accepted = true; return
              case Qt.Key_4: root.act("type-totp"); event.accepted = true; return
              case Qt.Key_C: root.act("copy-password"); event.accepted = true; return
              case Qt.Key_U: root.act("copy-username"); event.accepted = true; return
              case Qt.Key_T: root.act("copy-totp"); event.accepted = true; return
              case Qt.Key_M: root.openFields(); event.accepted = true; return
              case Qt.Key_P: root.pin((event.modifiers & Qt.ShiftModifier) === 0); event.accepted = true; return
              case Qt.Key_S: root.syncVault(); event.accepted = true; return
              case Qt.Key_R: root.reload(); event.accepted = true; return
            }
          }

          if (Util.editsFilter(event, root.filterText)) {
            root.setFilter(Util.editedFilter(event, root.filterText))
            event.accepted = true
          } else if (event.key === Qt.Key_Up) {
            root.select(-1)
            event.accepted = true
          } else if (event.key === Qt.Key_Down) {
            root.select(1)
            event.accepted = true
          } else if (event.key === Qt.Key_PageUp) {
            root.selectPage(-1)
            event.accepted = true
          } else if (event.key === Qt.Key_PageDown) {
            root.selectPage(1)
            event.accepted = true
          } else if (event.key === Qt.Key_Home) {
            root.selectEdge(false)
            event.accepted = true
          } else if (event.key === Qt.Key_End) {
            root.selectEdge(true)
            event.accepted = true
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.act("autotype")
            event.accepted = true
          } else if (event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127) {
            root.setFilter(root.filterText + event.text)
            event.accepted = true
          }
        }
      }

      Column {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: root.contentSpacing

        Rectangle {
          width: parent.width
          height: root.headerHeight
          color: "transparent"

          Text {
            anchors.left: parent.left
            anchors.right: countText.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: root.filterText || (root.fieldMode
              ? (root.fieldEntry ? root.fieldEntry.name : "Fields")
              : (root.loading ? "Loading vault…" : "Search passwords…"))
            color: root.foreground
            opacity: root.filterText ? 1 : 0.58
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            elide: Text.ElideRight
          }

          Text {
            id: countText
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: displayModel.count > 0 ? String(displayModel.count) : ""
            color: root.foreground
            opacity: 0.4
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }

        // Why the top of the list looks the way it does. It is only drawn when
        // there is something to explain.
        Rectangle {
          width: parent.width
          height: root.bannerHeight
          visible: root.showSuggestions
          color: "transparent"

          Text {
            id: bannerGlyph
            text: root.suggested.length > 0 && root.suggested[0].learned
              ? root.learnedGlyph : root.suggestGlyph
            color: root.selectedText
            opacity: 0.9
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            anchors.left: bannerGlyph.right
            anchors.leftMargin: Style.space(7)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: "Suggested for " + root.contextLabel
            color: root.selectedText
            opacity: 0.9
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }
        }

        Item {
          width: parent.width
          height: root.listHeight

          ListView {
            id: resultList
            anchors.fill: parent
            model: displayModel
            clip: true
            spacing: root.rowSpacing
            boundsBehavior: Flickable.StopAtBounds
            cacheBuffer: root.rowHeight * 8

            delegate: Rectangle {
              required property int index
              required property string name
              required property string sub
              required property string glyph
              required property bool suggested
              required property bool learned
              required property string ref

              readonly property bool hasCursor: root.cursorActive && index === root.selectedIndex
              // Entry rows carry an empty ref, so they can never match.
              readonly property bool revealed: root.revealState.value !== "" && ref === root.revealState.ref
              readonly property bool noted: root.revealState.note !== "" && ref === root.revealState.ref

              width: resultList.width
              height: revealed
                ? Math.max(root.rowHeight, rowText.implicitHeight + Style.spacing.rowPaddingX * 2)
                : root.rowHeight

              Binding {
                target: root
                property: "revealExtraHeight"
                value: Math.max(0, height - root.rowHeight)
                when: revealed
                restoreMode: Binding.RestoreValue
              }
              radius: root.cornerRadius
              color: hasCursor ? root.selectedBackground : "transparent"

              Text {
                id: glyphText
                text: parent.glyph
                color: parent.hasCursor ? root.selectedText : root.foreground
                opacity: parent.hasCursor ? 1 : 0.75
                font.family: root.fontFamily
                font.pixelSize: Style.font.iconLarge
                width: Style.space(36)
                horizontalAlignment: Text.AlignHCenter
                anchors.left: parent.left
                anchors.leftMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                id: markerText
                text: parent.learned ? root.learnedGlyph : root.suggestGlyph
                visible: parent.suggested
                color: parent.hasCursor ? root.selectedText : root.foreground
                opacity: parent.hasCursor ? 0.9 : 0.6
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                anchors.right: parent.right
                anchors.rightMargin: Style.space(12)
                anchors.verticalCenter: parent.verticalCenter
              }

              Column {
                id: rowText
                anchors.left: glyphText.right
                anchors.leftMargin: Style.space(6)
                anchors.right: parent.suggested ? markerText.left : parent.right
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(3)

                Text {
                  width: parent.width
                  text: name
                  color: hasCursor ? root.selectedText : root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.heading
                  font.weight: Font.Medium
                  elide: Text.ElideRight
                }

                // The secondary line. A revealed value replaces the mask here:
                // in full, wrapping rather than cut off, at full opacity in the
                // accent colour, so a secret on screen is never mistaken for a
                // preview.
                Text {
                  width: parent.width
                  text: revealed ? root.revealState.value
                    : noted ? sub + "   " + root.revealState.note
                    : sub
                  visible: text.length > 0
                  textFormat: Text.PlainText
                  color: revealed ? Color.accent : root.foreground
                  opacity: revealed ? 1 : 0.52
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: revealed ? Text.WrapAnywhere : Text.NoWrap
                  elide: revealed ? Text.ElideNone : Text.ElideRight
                }
              }

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                id: rowPointer
                onPositionChanged: function(mouse) {
                  root.selectFromPointer(index, rowPointer, mouse)
                }
                onClicked: {
                  root.cursorActive = true
                  root.selectedIndex = index
                  root.act("autotype")
                }
              }
            }
          }

          Column {
            // An explicit width, because the children below size themselves
            // from it: a Column that took its width from them instead would
            // resolve the loop to zero and draw nothing at all.
            width: parent.width - Style.space(24)
            anchors.centerIn: parent
            spacing: Style.space(8)
            visible: displayModel.count === 0 && !root.loading

            Text {
              // Written as escapes: a literal private-use glyph does not
              // survive every editor and tool that touches this file.
              text: root.locked ? "\uf023"
                : root.rows.length === 0 ? "\uf071" : "\uf002"
              color: root.selectedText
              opacity: 0.8
              font.family: root.fontFamily
              font.pixelSize: Style.font.displayLarge
              horizontalAlignment: Text.AlignHCenter
              width: parent.width
            }

            Text {
              text: root.locked
                ? "Vault is locked"
                : root.rows.length === 0
                  ? "Vault unavailable — is rbw configured?"
                  : "No matches for “" + root.filterText + "”"
              color: root.foreground
              opacity: 0.7
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              horizontalAlignment: Text.AlignHCenter
              width: parent.width
            }
          }
        }

        Text {
          width: parent.width
          height: root.footerHeight
          text: root.hints
          color: root.foreground
          opacity: 0.42
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          verticalAlignment: Text.AlignVCenter
        }
      }
    }
  }
}
