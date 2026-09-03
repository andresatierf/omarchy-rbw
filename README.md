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
- The `omarchy-rbw` and `omarchy-rbw-autotype` helper scripts on `PATH`
  (currently shipped from my dotfiles under `~/.config/omarchy/bin/`)

## Install

```bash
git clone https://github.com/<you>/omarchy-rbw ~/dev/omarchy-rbw
ln -s ~/dev/omarchy-rbw ~/.config/omarchy/plugins/andre.rbw
omarchy plugin validate ~/dev/omarchy-rbw   # validate the real folder, not the symlink
omarchy plugin enable andre.rbw
```

## Development

The plugin is a single QML overlay, `Rbw.qml`, declared by `manifest.json`.

```bash
omarchy plugin validate .   # check the manifest against the schema
```

Note that the shell watches `~/.config/omarchy/plugins` with `inotifywait -r`,
which does not follow symlinks — edits made here are not picked up live, so
restart the shell (or touch the symlink target) to reload.

`omarchy plugin validate` rejects symlinked plugin folders, so always point it at
the repo itself rather than at `~/.config/omarchy/plugins/andre.rbw`.
