# Troubleshooting

Start with these two. Both only read:

```bash
pmm status    # what applies now, and each setting's current, wanted and saved value
pmm log       # what pmm did, oldest first
```

## Reading the log

The log is `~/.local/state/power-mode-manager/pmm.log`. `pmm log -f` follows it. Each line has the time, a level (`INFO`, `WARN` or `ERROR`), the part of pmm that wrote it, and the message:

```
2026-12-16 21:13:05 INFO  bluetooth     bluetooth: on → off (verified)
```

- `INFO`: a change made and checked, or a setting already right (`unchanged`).
- `WARN`: something skipped or missing, such as a tool or a device. Nothing failed.
- `ERROR`: a setting pmm tried and failed to change, or a wrong value.

When the log grows past `log_max_kb`, its older half moves to `pmm.log.1`. `pmm log` shows both.

## Nothing happens when I plug in or unplug

1. Is the daemon running?

   ```bash
   pgrep -af 'bin/pmm daemon'
   ```

   It starts at login from `~/.config/autostart/pmm.desktop`. Right after installing, log out and back in. To start it now without logging out:

   ```bash
   setsid pmm daemon >/dev/null 2>&1 &
   ```

   Only one daemon runs at a time. A second one writes `already running` to the log and exits.

2. Does pmm see the charger? `pmm status` should say `AC: plugged in` or `AC: unplugged`. If it says `unknown (no Mains power supply found)`, there is no charger in `/sys/class/power_supply`, as on a desktop PC. pmm then changes nothing, on purpose.

3. Look at the log around the time you plugged in. Each switch starts with `AC state ...` and `applying profile ...`.

The daemon applies a profile once per AC change. If an apply fails, it does not retry every 30 s. It tries again at the next plug or unplug, or when you run `pmm apply`.

## A setting is skipped

A skipped setting is not an error. The log line gives the reason:

```
WARN  bluetooth     bluetooth: skipped, bluetooth is hard-blocked (hardware or airplane switch)
```

| Reason in the log | What to do |
|---|---|
| `powerprofilesctl not found` | Install `power-profiles-daemon`. |
| `xrandr not found`, `xrandr cannot reach the X display` | pmm needs an X11 session. Wayland is not supported. |
| `rfkill not found`, `no bluetooth rfkill device` | No Bluetooth hardware pmm can switch, or `rfkill` is missing. |
| `bluetooth is hard-blocked` | Turn off the hardware or airplane switch. |
| `no UPower keyboard backlight on D-Bus ...` | UPower doesn't see a keyboard backlight. Check with `busctl --system call org.freedesktop.UPower /org/freedesktop/UPower/KbdBacklight org.freedesktop.UPower.KbdBacklight GetMaxBrightness`. |
| `no Cinnamon screen brightness on D-Bus and no xrandr Backlight property` | Neither way to set the backlight works on this desktop or driver. Comment out `backlight`. |
| `no PipeWire (wpctl) or PulseAudio (pactl) server`, `no default sink`, `no default source` | No sound server, or no output or input device right now. |
| `systemctl not found`, `no systemd user manager` | `service.*` settings need a systemd user session. |

## The brightness keys stopped working

On Cinnamon this can happen when the refresh rate changes while the screen is at 0 % brightness. Cinnamon then takes the screen for one without a backlight, and the keys do nothing. Press `Ctrl+Alt+Esc` to restart Cinnamon. Your windows stay open. If the screen is too dim to work with, first set a level without Cinnamon, with your output's name from `xrandr`:

```bash
xrandr --output DP-2 --set Backlight 40
```

pmm never sets `backlight` to 0 in a profile, and it sets the level before the refresh rate. If a profile doesn't set `backlight`, avoid 0 % when you plug in or unplug.

## A setting failed

`apply` exits `1` and the log has an `ERROR` line for it.

- **`invalid value`**: the value doesn't suit this machine. `pmm config check` explains each one. See [configuration.md](configuration.md).
- **`not verified (now '...')`**: pmm set the value, read it again, and found something else. Another program may have changed it straight back: TLP, the desktop's own power settings, or a second power tool. Run only one tool for each setting.
- **`'...' failed`**: the command itself failed, and its error message follows in the same line.
- **`cannot read current value`**: pmm could not read the setting, so it did not change it.

When a change fails and the setting was left as it was, pmm forgets the original it saved just before. A later `restore` won't undo a change you make by hand in the meantime.

## pmm status shows `drifted`

The setting differs from what pmm last set. You or another program changed it afterwards. pmm leaves it alone until the next apply. If the SAVED column has a value, `pmm restore <setting>` puts it back.

## A command waits or hangs

`apply` and `restore` wait for each other: only one runs at a time. A `service.*` start or stop can take up to 20 s, and a notification up to 5 s. If `apply` waits much longer, look at the log for the last setting it started.

## No notification

It comes only after a switch that changed something. If `notify = yes` in `pmm.conf` and it's still missing, the log says why: `notify-send not found` or `notification failed`.

## Getting back to where you started

1. Stop the daemon, so the next plug event doesn't apply a profile again:

   ```bash
   pkill -f 'bin/pmm daemon'
   ```

   If an apply is running, the daemon finishes it first, then stops.

2. See what would be put back, then do it:

   ```bash
   pmm restore --dry-run
   pmm restore
   ```

   Each value pmm saved before its first change goes back, and is checked. A value that fails stays in `saved.conf`, so you can run `restore` again.

3. `pmm status` should now show `-` in the SAVED column for every setting.

To stop pmm from starting at login, run `bash uninstall.sh` from the repository, or remove `pmm.desktop` and `pmm-login.desktop` from `~/.config/autostart/`.

If `saved.conf` is gone, set things back by hand, for example:

```bash
powerprofilesctl set balanced
xrandr --output DP-2 --rate 165
rfkill unblock bluetooth
```

`DP-2` is the internal screen on the TUF A14. `xrandr --query` lists your outputs and their rates.
