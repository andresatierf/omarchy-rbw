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
  | `Alt+m` | pick an individual field |
  | `Alt+p` | pin entry |
  | `Alt+s` | sync vault |

Secrets never enter the shell process. The overlay only ever holds entry names,
usernames and folders; the `omarchy-rbw` helper handles every secret in a
short-lived process of its own.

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
├── Overlay.qml          the picker
└── bin/
    ├── omarchy-rbw           every action, and the row list
    └── omarchy-rbw-autotype  the autotype sequence
```

`Overlay.qml` locates the helper through the `__sourceDir` the shell stamps onto
every manifest it loads, so `bin/` does not need to be on `PATH`. If you want
`omarchy-rbw` in a terminal or in an `omarchy-menu` extension as well, link it
somewhere on `PATH`:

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

Validate the manifest and lint the QML against the shell's modules:

```bash
omarchy plugin validate ~/dev/omarchy-rbw
qmllint -I "$OMARCHY_PATH/shell" ~/dev/omarchy-rbw/Overlay.qml
```

Two things to know about the symlink:

- `omarchy plugin validate` refuses symlinks inside a plugin folder, so always
  point it at the repo itself rather than at the link in `plugins/`.
- The shell watches `~/.config/omarchy/plugins` with `inotifywait -r`, which does
  not follow symlinks. Edits here are not picked up live — restart the shell (or
  touch the symlink target) to reload.

## License

MIT. See [LICENSE](LICENSE).
