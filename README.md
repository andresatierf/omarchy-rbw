# omarchy-rbw

An [Omarchy](https://omarchy.org) shell plugin: a Bitwarden vault picker built on
[`rbw`](https://github.com/doy/rbw), with single-key actions for autotype and copy.

## What it does

- Fuzzy-search your `rbw` vault from a fullscreen overlay.
- Suggests entries matching the focused window, and learns from your picks.
- Single-key actions, kept compatible with the old `rofi-rbw` bindings:

  | Key | Action |
  | --- | --- |
  | `Enter` | autotype user + password |
  | `Alt+2` / `Alt+3` / `Alt+4` | type username / password / TOTP |
  | `Alt+c` / `Alt+u` / `Alt+t` | copy password / username / TOTP |
  | `Alt+m` | list the entry's own fields |
  | `Alt+p` | pin entry |
  | `Alt+s` | sync vault |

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

That is the whole security design. The `omarchy-rbw` helper decides what may be
shown and masks the rest *before answering*, so a secret is never in the
long-lived shell process to be rendered, logged, or left behind, and the overlay
cannot ask for more than it was given. Acting on a field re-reads the value in a
second, short-lived run of the helper, which pipes it straight to `wl-copy
--sensitive` or `wtype` without it ever reaching `argv`.

Previews are folded to one line and capped at 120 characters. Set
`OMARCHY_RBW_PREVIEW_CLIP=0` to mask every value and see only field names.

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
│   └── fields.test.sh   what the helper may and may not show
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
  JSON contract (`list`, `fields`, `status`, `act`, `learn`, `forget`). Because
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
```

`fields.test.sh` lifts `emit_fields` out of the helper and runs it against
fixtures, so the rule that a password, a hidden field and a TOTP never leave
that process is checked without needing a vault.

Two things to know about the symlink:

- `omarchy plugin validate` refuses symlinks inside a plugin folder, so always
  point it at the repo itself rather than at the link in `plugins/`.
- The shell watches `~/.config/omarchy/plugins` with `inotifywait -r`, which does
  not follow symlinks. Edits here are not picked up live — restart the shell (or
  touch the symlink target) to reload.

## License

MIT. See [LICENSE](LICENSE).
