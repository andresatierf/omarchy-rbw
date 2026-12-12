# omarchy-rbw

An [Omarchy](https://omarchy.org) shell plugin: a Bitwarden vault picker built on
[`rbw`](https://github.com/doy/rbw), with single-key actions for autotype and copy.

## What it does

- Fuzzy-search your `rbw` vault from a fullscreen overlay.
- Suggests entries matching the focused window, and learns from your picks.
- Single-key actions, kept compatible with the old `rofi-rbw` bindings:

  | Key | Action |
  | --- | --- |
  | `Enter` / `Alt+1` | autotype user + password |
  | `Alt+2` / `Alt+3` / `Alt+4` | type username / password / TOTP |
  | `Alt+c` / `Alt+u` / `Alt+t` | copy password / username / TOTP |
  | `Alt+m` | list the entry's own fields |
  | `Alt+p` / `Alt+Shift+p` | pin entry / forget the pin |
  | `Alt+r` | reload the list |
  | `Alt+s` | sync vault |

  In the field list:

  | Key | Action |
  | --- | --- |
  | `Enter` / `Alt+c` | copy the field |
  | `Alt+t` / `Alt+3` | type the field |
  | `Alt+v` | reveal a masked field in place of its mask; again to hide it |
  | `Esc` | back to the entry list |

`Alt+m` descends into whatever the highlighted entry actually stores — its
username, password, TOTP, notes, URIs and any custom field. The same card,
search and cursor serve that list; `Enter` copies, `Alt+t` types, `Esc` comes
back to where you were, filter intact.

Each field is listed with a preview of its value, so you can tell which URI or
which account number you want before picking it. Three things are never
previewed:

| Field | Shown as |
| --- | --- |
| the password | `••••••••` |
| any custom field Bitwarden marks *hidden* | `••••••••` |
| the TOTP | `generated on demand` |

A masked field still works normally — `Enter` copies it, `Alt+t` types it.
Naming a field and reading it are separate steps.

To read a masked field without copying it anywhere, press `Alt+v` on its row.
The fields that can be revealed are exactly the masked ones:

- the password
- any custom field Bitwarden marks *hidden*
- the TOTP: the code current at the moment you press `Alt+v`. It does not count
  down or refresh; hide it and press `Alt+v` again for a fresh one.

`Alt+v` does nothing on any other row. The real value replaces the mask, in
full and in the theme's accent colour, and `Alt+v` again masks it. Anything else you do masks it too:
moving the selection, typing in the filter, leaving the field list, closing the
overlay, or copying or typing any field.

### Security

The rule: **the overlay receives one secret, only when you explicitly ask for
it, and drops it as soon as possible.**

That loosens the plugin's original rule, "the overlay never receives a secret",
on purpose, so that a password can be read without leaving it on the clipboard
or in another app. In detail:

- The `omarchy-rbw` helper decides what may be shown and masks the rest *before
  answering*. The field list the overlay holds never contains a secret.
- A secret reaches the overlay only through `Alt+v`, which runs
  `omarchy-rbw reveal` for that one row. The helper refuses any row it does not
  mask, so which values can reach the screen is still decided in the helper.
- The revealed value is held in one place, apart from the field list, and is
  dropped on the next thing you do. A reveal that finishes after that is thrown
  away.
- `reveal` prints the value to the overlay's pipe and nothing else: no `argv`,
  no notification, no clipboard, and it does not teach the window suggestions.
- `reveal` never asks for the master password. If the vault has locked itself
  while the overlay is open, the overlay steps aside and runs its usual unlock
  instead of leaving a pinentry hidden behind it. Once unlocked, the row is
  still masked: press `Alt+v` again to see it.
- Acting on a field re-reads the value in a second, short-lived run of the
  helper, which pipes it straight to `wl-copy --sensitive` or `wtype` without it
  ever reaching `argv`.

Previews are folded to one line and capped at 120 characters. Set
`OMARCHY_RBW_PREVIEW_CLIP=0` to mask every value and see only field names.

Two settings govern `Alt+v`, both read by the helper from its environment:

| Variable | Default | Effect |
| --- | --- | --- |
| `OMARCHY_RBW_REVEAL` | on | `0` turns reveal off: `Alt+v` leaves the footer and does nothing, and `omarchy-rbw reveal` refuses with exit 4 whatever the overlay asks |
| `OMARCHY_RBW_REVEAL_AFTER` | `15` | seconds a revealed value stays on screen before it masks itself; revealing again restarts the count |

The overlay learns both from `omarchy-rbw status` each time it opens.
`OMARCHY_RBW_PREVIEW_CLIP=0` does not turn reveal off; only
`OMARCHY_RBW_REVEAL=0` does.

## Requirements

- Omarchy shell (plugin schema v1)
- [`rbw`](https://github.com/doy/rbw), configured and able to unlock via pinentry
- `jq`, `wl-clipboard` and `wtype`

The `omarchy-rbw` helper ships with the plugin, so there is nothing else to
install by hand.

## Install

```bash
omarchy plugin add https://github.com/andresatierf/omarchy-rbw.git --enable
```

That clones the repo into `~/.config/omarchy/plugins/io.github.andresatierf.rbw/`,
validates it, and enables it. Summon it with:

```bash
omarchy-shell shell summon io.github.andresatierf.rbw '{}'
```

## Layout

The plugin follows the Omarchy [plugin development
guide](https://plugins.omarchy.org/develop.html): one `overlay` kind, whose entry
point is named for its kind.

```
io.github.andresatierf.rbw/
├── manifest.json
├── Overlay.qml          the view: lifecycle, keys, geometry, the card
├── Model.js             the display model: parsing, filtering, ranking
├── test/
│   ├── model.test.js    node --test
│   ├── fields.test.sh   what the helper may and may not show
│   └── reveal.test.sh   the reveal verb, run against a stub rbw
└── bin/
    ├── omarchy-rbw           the vault: rows, fields and every action
    └── omarchy-rbw-autotype  the autotype sequence
```

Three modules, split by what each is allowed to touch — the same division the
first-party `clipboard`, `menu` and `bar` plugins use:

- **`Model.js`** is pure. No `Process`, no `Quickshell`, no filesystem: it takes
  the helper's output and returns rows. Being pure is what lets it be `require`d
  from node, so the ranking rules are tested rather than eyeballed.
- **`Overlay.qml`** owns everything stateful — the surface, the keys, the
  `Process` calls — and defers every question of *what to show* to `Model.js`.
- **`bin/omarchy-rbw`** is the only thing that ever holds a secret, and it is
  also a CLI in its own right. The seam between it and the overlay is a small
  contract (`list`, `fields`, `status`, `act`, `reveal`, `learn`, `forget`). Because
  the seam only ever carries what the helper chose to send, the helper is also
  where the decision lives about which values may be shown at all.

`Overlay.qml` locates the helper through the `__sourceDir` the shell stamps onto
every manifest it loads, so `bin/` does not need to be on `PATH`. Running
`omarchy-rbw` with no arguments summons the overlay rather than drawing a picker
of its own, so it is safe to use as an `omarchy-menu` action. To get it in a
terminal or a menu extension, link it somewhere on `PATH`:

```bash
ln -s ~/.config/omarchy/plugins/io.github.andresatierf.rbw/bin/omarchy-rbw \
      ~/.config/omarchy/bin/omarchy-rbw
```

Keep that link outside the plugin folder — `omarchy plugin validate` refuses
symlinks inside one.

## Development

Clone the repo somewhere of your own and symlink it into the plugins directory:

```bash
git clone https://github.com/andresatierf/omarchy-rbw ~/dev/omarchy-rbw
ln -s ~/dev/omarchy-rbw ~/.config/omarchy/plugins/io.github.andresatierf.rbw
```

Validate the manifest, lint the QML against the shell's modules, and run the
model's tests:

```bash
omarchy plugin validate ~/dev/omarchy-rbw
qmllint -I "$OMARCHY_PATH/shell" ~/dev/omarchy-rbw/Overlay.qml
node --test                    # from the repo root; no dependencies
./test/fields.test.sh          # the helper's preview/mask policy
./test/reveal.test.sh          # the reveal verb, end to end
```

`fields.test.sh` lifts `emit_fields` out of the helper and runs it against
fixtures, so the rule that a password, a hidden field and a TOTP never leave
that process is checked without needing a vault. `reveal.test.sh` runs the
whole helper with a stub `rbw` first on `PATH` and `XDG_STATE_HOME` in a
temporary directory, and checks what `reveal` prints, how it exits, and that it
leaves the associations file alone.

Two things to know about the symlink:

- `omarchy plugin validate` refuses symlinks inside a plugin folder, so always
  point it at the repo itself rather than at the link in `plugins/`.
- The shell watches `~/.config/omarchy/plugins` with `inotifywait -r`, which does
  not follow symlinks. Edits here are not picked up live — restart the shell (or
  touch the symlink target) to reload.

## License

MIT. See [LICENSE](LICENSE).
