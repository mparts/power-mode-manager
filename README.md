# Power Mode Manager

`pmm` switches a Linux laptop's power settings when you plug in or unplug the charger. On AC it can pick the performance power profile, the highest refresh rate and Bluetooth on. On battery it can pick power-saver, 60 Hz and Bluetooth off. You choose what each profile sets.

It runs as your user. It never uses `sudo` or changes anything that needs root.

Built and tested on an ASUS TUF A14 with Linux Mint (Cinnamon, X11). Nothing in it is specific to that laptop, but other machines and desktops are untested.

## What it can change

| Setting | Values | Through |
|---|---|---|
| `power_profile` | `power-saver`, `balanced`, `performance` | `powerprofilesctl` |
| `refresh_rate` | a rate in Hz, `min` or `max` | `xrandr` |
| `bluetooth` | `on`, `off` | `rfkill` |
| `kbd_backlight` | `0` to the keyboard's maximum | UPower over D-Bus |
| `backlight` | `1` to `100` %, or `last` on AC | Cinnamon over D-Bus, or `xrandr` |
| `volume` | `0` to `100` % | `wpctl` or `pactl` |
| `sound`, `mic` | `mute`, `unmute` | `wpctl` or `pactl` |
| `service.<unit>` | `running`, `stopped` | `systemctl --user` |

Every key and value is described in [docs/configuration.md](docs/configuration.md).

## How it keeps your machine safe

- **Only what you list.** A setting that is missing or commented out in a profile is never touched.
- **Saved before changed.** Before pmm changes a setting for the first time, it saves the value it found. `pmm restore` puts those values back.
- **Checked after.** pmm reads every setting again after changing it and reports an error if it did not take.
- **One failure stops nothing else.** A setting that fails or isn't available on this machine is skipped and logged. The others still apply.
- **Dry runs.** `apply --dry-run` and `restore --dry-run` print what would change and change nothing.

## Requirements

- Linux on X11, with a battery and a mains power supply in `/sys/class/power_supply`.
- Bash 5, `flock` and `timeout` (util-linux and coreutils, installed almost everywhere).
- The tool behind each setting you use, from the table above. A setting whose tool is missing is skipped.
- Optional: `udevadm` to react to plug events at once (without it pmm checks every 30 s), `notify-send` for a desktop notification.

On Ubuntu or Mint, the tools most likely missing are:

```bash
sudo apt install power-profiles-daemon libnotify-bin
```

## Install

From a clone of this repository:

```bash
bash install.sh
```

The installer lists what it will do and asks before it changes anything. It:

- copies the code to `~/.local/share/power-mode-manager/`
- links the command to `~/.local/bin/pmm`
- creates `~/.config/power-mode-manager/` with `ac.conf`, `battery.conf`, `login.conf` and `pmm.conf`, unless that folder already exists
- adds `~/.config/autostart/pmm.desktop`, which starts `pmm daemon` at login, and `pmm-login.desktop`, which applies `login.conf` once at login

`~/.local/bin` must be on your `PATH`. Then:

```bash
pmm config check        # are the profiles valid on this machine?
pmm apply --dry-run     # what would change now?
```

Log out and back in to start the daemon.

## Use

```
pmm status                  AC state, battery, and each setting's current, wanted and saved value
pmm apply [--dry-run]       apply the profile for the current AC state
pmm apply --profile ac      apply a named profile (ac or battery)
pmm restore [--dry-run]     put back every saved value
pmm restore bluetooth       put back one setting
pmm config check            check pmm.conf and the profiles, change nothing
pmm daemon                  apply now, then again on every plug or unplug
pmm log [-f]                show or follow the log
```

`pmm status` on battery, before the profile is applied:

```
AC:       unplugged (ADP0)
Battery:  88% Discharging (BAT0)
Profile:  battery

Settings:
  SETTING          CURRENT        WANTED         SAVED
  power_profile    power-saver    power-saver    -
  refresh_rate     60.00@DP-2     60             -
  bluetooth        on             off            -
  kbd_backlight    1              0              -
```

While discharging, the battery line ends with the power draw at that moment, such as `21.9 W now`, if the battery reports it. It can change by several watts within seconds, so compare a few readings.

`pmm apply --dry-run` for the same state:

```
Plan for profile battery (dry run, nothing changes):
power_profile: power-saver (unchanged)
refresh_rate: 60.00@DP-2 (unchanged)
bluetooth: on → off
kbd_backlight: 1 → 0
```

Exit codes: `0` all good, `1` one or more settings failed, `2` usage or config error (nothing changed).

## Files

| What | Where |
|---|---|
| Your config | `~/.config/power-mode-manager/{ac,battery,login,pmm}.conf` |
| Log | `~/.local/state/power-mode-manager/pmm.log` |
| Saved original values | `~/.local/state/power-mode-manager/saved.conf` |
| Last applied values | `~/.local/state/power-mode-manager/last-applied.conf` |
| Brightness from before unplugging | `~/.local/state/power-mode-manager/ac-values.conf` |
| Code | `~/.local/share/power-mode-manager/` |

All paths follow `XDG_CONFIG_HOME`, `XDG_STATE_HOME` and `XDG_DATA_HOME` when those are set.

## Uninstall

```bash
bash uninstall.sh
```

If pmm still holds saved original values, it offers to put them back first and stops if you say no. It then lists every path and asks before removing anything. It asks separately about your config and about the log and saved values.

## More

- [Configuration](docs/configuration.md): every key, value and option.
- [Troubleshooting](docs/troubleshooting.md): skipped settings, the daemon, getting back to where you started.
- [Architecture](docs/architecture.md): how pmm works inside, and how to add a setting.

## Development

```bash
make lint   # shellcheck, and a check that no code or install script calls sudo, pkexec, doas or su
make test   # bats tests, with every external command replaced by a stub
```

## License

See [LICENSE](LICENSE).
