# Configuration

pmm reads four files in `~/.config/power-mode-manager/` (or `$XDG_CONFIG_HOME/power-mode-manager/`):

- `ac.conf`: the settings applied while the charger is plugged in.
- `battery.conf`: the settings applied on battery.
- `login.conf`: the settings applied once at each login. Optional.
- `pmm.conf`: options for pmm itself.

The installer creates them from the files in `profiles/` and never writes over them later.

## Format

```
# A comment
power_profile = power-saver     # a comment after a value
refresh_rate  = 60
```

- One `key = value` per line. Spaces around the key and value are ignored. No quotes needed.
- A `#` starts a comment, also in the middle of a line. A value can't contain `#`.
- The files are read as text, never run as shell code.

**A key that is missing or commented out is never touched.** A profile with only `bluetooth = off` changes Bluetooth and nothing else.

## Mistakes

| Mistake | What happens |
|---|---|
| A line without `=`, or a key with odd characters | The whole profile is refused: `apply` changes nothing and exits `2`. |
| An unknown key (a typo) | A warning. The key is ignored, the rest applies. |
| A wrong value | That setting is skipped with an error in the log. The rest applies, and `apply` exits `1`. |
| A setting this machine can't do (no tool, no device) | That setting is skipped with a warning. Not an error. |
| A wrong value in `pmm.conf` | Every command except `log` and `config check` stops with exit `2`. |

`pmm config check` finds all of these at once, checks each value against the machine as it is now, and changes nothing. A setting whose tool or device is missing is reported as "not checked" rather than as a problem. A real run with four mistakes:

```
pmm.conf: ok
ac.conf:
  ok
battery.conf:
  bluetoth: unknown setting
  power_profile: invalid value 'turbo' (must be one of: performance balanced power-saver)
  refresh_rate: invalid value '100' (DP-2 mode 2560x1600 offers 60.00 165.00 Hz)
  service.foo.service: invalid value 'stopped' (foo.service is not a user unit (systemctl --user does not know it))
config check: 4 problem(s)
```

It exits `0` when there are no problems and `2` otherwise.

## Settings in `ac.conf` and `battery.conf`

pmm applies them in this order: `power_profile`, `backlight`, `refresh_rate`, `bluetooth`, `kbd_backlight`, `service.*`, `mic`, `sound` and `volume`.

The shipped profiles set `power_profile`, `refresh_rate`, `display`, `bluetooth` and `kbd_backlight`, and keep `backlight`, `volume`, `sound`, `mic` and `service.*` commented out. Remove the `#` to use them.

### `power_profile`

`power-saver`, `balanced` or `performance`: whatever `powerprofilesctl list` offers on this machine. Needs power-profiles-daemon.

### `refresh_rate` and `display`

`refresh_rate` is a rate in Hz, `min` or `max`.

- pmm keeps the screen's current resolution and picks from the rates that resolution offers in `xrandr`.
- A number picks the closest offered rate, if it is within 1 Hz. `60` picks `60.00`, and `59.95` would too. `100` fails if only 60 and 165 are offered.
- `min` and `max` pick the lowest and highest offered rate.

`display` picks the screen. It is an option read by `refresh_rate`, not a setting of its own, and is never saved or restored.

- `internal` (the default): the connected output that `xrandr --prop` calls `ConnectorType: Panel`. If none has that, the first connected `eDP*` or `LVDS*` output.
- `primary`: the connected output marked primary.
- An output name, such as `DP-2` or `HDMI-1`, which must be connected.

Other screens are never touched. If `display` is wrong, `refresh_rate` is not applied.

pmm records the rate with its output, as `xrandr` prints it: `165.00@DP-2`. That is what `status` shows and what is saved, so `restore` goes back to the same screen.

### `bluetooth`

`on` or `off`, through `rfkill`, for every Bluetooth device at once. A hard block (a hardware or airplane switch) can't be changed from software, so if every device is hard-blocked the setting is skipped. With several adapters, `on` means at least one of them is on.

### `kbd_backlight`

The keyboard backlight level, from `0` (off) to the keyboard's maximum. `config check` tells you the maximum if you go over it. pmm asks UPower over D-Bus. If UPower has no keyboard backlight, it writes `/sys/class/leds/*kbd_backlight` directly, but only if your user may write that file.

### `backlight` (opt-in)

The screen's backlight in percent, from `1` to `100`. pmm refuses `0`: if the refresh rate changes while the level is 0, Cinnamon can lose track of the backlight and the brightness keys stop working (see [troubleshooting.md](troubleshooting.md)).

In `ac.conf` it can also be `last`: the level the screen had on AC. For example, for a dim screen on battery and your own level back when you plug in:

```
# battery.conf
backlight = 1

# ac.conf
backlight = last
```

- Before the battery profile changes the level, pmm remembers it in `~/.local/state/power-mode-manager/ac-values.conf`. Applying the battery profile again doesn't replace it.
- Plugging in sets that level and forgets it, even if setting it failed. With no level remembered, pmm leaves the brightness alone.
- pmm reads the level when it applies the battery profile, about 2 seconds after you unplug (`debounce`). A change you make in that time counts as the AC level.
- A level of 0 is remembered as 1.
- If Cinnamon has dimmed the idle screen at the moment you plug in or unplug, the level can come out wrong. Set it by hand once, or turn off dimming when idle in the power settings.
- If you change the level by hand on battery, pmm leaves it until the battery profile is applied again.
- `pmm restore` goes back to the level from before pmm first changed it, and forgets the remembered one.

pmm asks Cinnamon's power daemon over D-Bus, the same path the brightness keys use, so the on-screen slider stays in step. Without it, pmm sets the `Backlight` property in `xrandr` of the first connected output that has one, rounding to the nearest step that property allows. This setting never changes colour gamma.

### `volume`, `sound` and `mic` (opt-in)

- `volume`: output volume, `0` to `100` %. Never above 100.
- `sound`: `mute` or `unmute` the output. The volume level stays as it is.
- `mic`: `mute` or `unmute`.

They act on the default output and input device at the time of the apply. pmm uses `wpctl` (PipeWire) and falls back to `pactl` (PulseAudio or pipewire-pulse). Without a default output, `volume` and `sound` are skipped, and without a default input, `mic` is.

Like `refresh_rate`, the value is recorded with its device, for example `35@alsa_output.pci-0000_65_00.6.analog-stereo`. `restore` puts the volume back on that device, even if the default changed in between.

### `service.<unit>`

`running` or `stopped`: starts or stops one of your user units with `systemctl --user`. For example:

```
service.syncthing.service = stopped
```

- Only user units (`systemctl --user list-units`). System units are refused, as they would need root.
- The name must end in `.service`, `.socket`, `.timer` or `.path`. Targets and slices are refused, because stopping one can take down the desktop. Template instances (`foo@bar.service`) are not supported yet.
- The unit must be loaded and not masked, and must allow a manual start and stop.
- A `oneshot` unit without `RemainAfterExit=yes` can't be `running`: it is inactive again as soon as it has run.
- pmm waits up to 20 s for a start or stop. Past that it reports the setting as failed, and systemd may still finish the job in the background.

## Settings at login: `login.conf`

`login.conf` takes the same settings as `ac.conf`, except `last`. pmm applies them once at each login, on AC and on battery. For example, to start every session silent:

```
sound = mute
mic = mute
```

- Restarting the daemon, plugging in and waking from suspend don't apply it again. So you can unmute for the rest of the session.
- pmm waits up to 15 seconds for the sound devices to appear.
- Only the default output and microphone at login are muted. Headphones you connect later keep their own setting.
- Don't put the same setting in `login.conf` and in `ac.conf` or `battery.conf`. At login both are applied, in no fixed order.
- If you installed pmm before `login.conf` existed, copy it from `profiles/` or write your own.
- To test it now, run `pmm apply --profile login`.

## Options in `pmm.conf`

The values shown are the defaults. A missing key keeps its default.

| Option | Values | Default | Meaning |
|---|---|---|---|
| `notify` | `yes`, `no` | `yes` | Desktop notification after a switch that changed something. Needs `notify-send`. |
| `debounce` | whole seconds, 1 to 999999 | `2` | The daemon's wait after a plug event, so that a burst of events causes one apply. |
| `poll_interval` | whole seconds, 1 to 999999 | `30` | How often the daemon checks the AC state without an event. Also covers suspend and resume. |
| `log_max_kb` | whole KB, 1 to 999999 | `256` | Above this size, the older half of the log moves to `pmm.log.1`. |

## When changes take effect

- `pmm apply` and `pmm status` read the profiles each time they run.
- The daemon applies only when the AC state changes. After editing a profile, run `pmm apply` to use it now.
- The daemon reads `pmm.conf` at start and before each apply. A change takes effect at the next plug or unplug. If the file has a wrong value by then, the daemon logs a warning, keeps the options it had and still applies the profile.

## Saved values and drift

The first time pmm changes a setting, it saves the value it found in `~/.local/state/power-mode-manager/saved.conf`. Later applies, on AC or on battery, keep that first value. So `restore` goes back to how the machine was before pmm first changed it, not to the other profile.

```
bluetooth = on
refresh_rate@DP-2 = 165.00@DP-2
```

A setting tied to a device (`refresh_rate`, `volume`, `sound`, `mic`) gets one line per device, as above. `pmm restore` sets each saved value, checks it took, and then removes its line. A value that can't be restored stays saved, so you can try again.

`last-applied.conf`, in the same folder, holds the value pmm set last. If you change a setting by hand afterwards, `pmm status` marks it `drifted`. pmm does not fight hand changes: the next apply happens at the next plug or unplug, or when you run it.
