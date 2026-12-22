# Architecture

How pmm works inside, and how to add a setting. For what each setting does, see [configuration.md](configuration.md).

## Layout

```
bin/pmm                  the command: parses arguments, runs status, apply, restore, config, daemon, log
lib/core.sh              paths, config parsing, logging, AC detection, locks, saved state, the per-key flow
lib/modules/<name>.sh    one file per group of settings
profiles/                the shipped ac.conf, battery.conf, login.conf and pmm.conf
autostart/pmm.desktop    the login entry that starts `pmm daemon`
autostart/pmm-login.desktop  the login entry that applies login.conf once
install.sh uninstall.sh
tests/                   bats tests, stub commands, fixtures
```

The installer copies `bin/` and `lib/` only. `bin/pmm` finds `lib/` relative to its own real path.

## The rule behind the design

Modules know how to read and change one thing. Core does everything else: deciding what to change, saving the original, checking the result, restoring, logging. So the safety rules live in one place, and a new module gets them for free.

pmm is user-level only. `make lint` fails if `sudo`, `pkexec`, `doas` or `su` appears in `bin/`, `lib/`, `install.sh` or `uninstall.sh`.

## A command's path

`bin/pmm` sources `lib/core.sh`, then:

1. Sets the paths from the `XDG_*` variables.
2. Loads `pmm.conf` over the defaults. A wrong value stops every command except `log` and `config check` with exit `2`.
3. Sources every `lib/modules/*.sh` and sorts the modules into application order: `PMM_MODULE_ORDER` in core, then any other module by name.
4. Runs the command.

Config files are parsed line by line into associative arrays. They are never sourced.

## Applying one setting

`apply` loads the profile, sorts its keys into module order, and asks each module once whether it is available and whether its options (such as `display`) are valid. Then for each key, in its own subshell:

1. **Available?** If the module isn't, skip.
2. **Options valid?** If one of the module's options is wrong, fail.
3. **Validate** the value. The module prints it in normal form (`60` becomes `60.00@DP-2`). Wrong value: fail.
4. **Device there?** If the module's optional `key_available` says this key's device is missing, skip.
5. **Get** the current value. Equal to the wanted one: `unchanged`, stop here.
6. **Save** the current value in `saved.conf`, unless an original is already saved for this key and device. The first save wins until `restore`.
7. **Set** the wanted value.
8. **Get** it again. It must equal the wanted value exactly, or the key fails.
9. **Record** the value in `last-applied.conf`, used for `drifted` in `status`.

If step 7 or 8 fails and the setting still reads as before, core removes the original it saved in step 6, since nothing changed.

Each key ends with one outcome: changed, unchanged, skipped or failed. One key's failure, or a module that calls `exit`, never stops the others. `apply` exits `1` if any key failed.

`apply --dry-run` runs steps 1 to 5 and prints the plan. It takes no lock and writes nothing.

`restore` does the reverse for each line of `saved.conf`, last saved first: set the saved value, get it again to check, then remove the line. A line that fails stays, so `restore` can be run again.

`apply` and `restore` take a lock (`$XDG_RUNTIME_DIR/pmm.lock`), so they never run at the same time.

## The login profile

`pmm apply --profile login` runs once from its own autostart entry and exits. The daemon knows nothing about it, so restarting the daemon doesn't apply it again. Before it takes the lock, it waits up to 15 s until every key in `login.conf` is available, because the sound server can start later than pmm. It sends no notification, and does nothing if `login.conf` is missing or empty.

## Values tied to a device

Some values only make sense with the device they belong to. A module can return `VALUE@DEVICE` from `validate` and `get`, like `165.00@DP-2` or `35@alsa_output...`. Core then saves the original under `KEY@DEVICE` in `saved.conf`, one line per device. The module's `get` receives the wanted or saved value as a hint, so it reads that device and not whatever is the default now.

## The daemon

`pmm daemon` runs for the length of the login session:

1. It takes its own lock (`pmm-daemon.lock`). If another daemon holds it, it exits `0`.
2. It starts `udevadm monitor --udev --subsystem-match=power_supply` as a coprocess.
3. Before the first apply it waits up to 10 s for `xrandr --query` to work, since the desktop may still be starting.
4. It applies the profile for the current AC state.
5. Then it loops. It waits for a udev event, or `poll_interval` seconds with none. After an event it waits `debounce` seconds and drops the events that came in meanwhile. Either way it reads the AC state again. If the state differs from the profile it last applied, it reads `pmm.conf` again, runs `apply` in the foreground, and checks again afterwards in case the state changed during the apply.

Without `udevadm`, or if the monitor stops, it keeps going on polling alone. A failed apply counts as applied: it is retried at the next AC change, not on every poll. `TERM`, `INT` and `HUP` stop it, after any apply in progress.

The AC state comes from the first `/sys/class/power_supply/*` with `type` `Mains`: `online` `1` is `ac`, `0` is `battery`. No Mains supply means no profile, and nothing changes.

## Adding a setting

A module is one file, `lib/modules/<name>.sh`, that declares its keys and four functions. Here is a sketch for a Wi-Fi switch through NetworkManager. It is an example, not a shipped module.

```bash
# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module wifi: Wi-Fi radio on or off through nmcli.

PMM_KEYS_wifi=(wifi)

# 0 if the tool is there, else 1 with the reason on stdout.
mod_wifi_available() {
    pmm_have nmcli || { echo "nmcli not found"; return 1; }
}

# validate KEY VALUE -> the value in normal form, or 1 with the reason.
mod_wifi_validate() {
    case "$2" in
        on|off) printf '%s\n' "$2" ;;
        *) echo "must be on or off"; return 1 ;;
    esac
}

# get KEY [HINT] -> the current value, in the same form validate prints.
mod_wifi_get() {
    local out
    out="$(pmm_run wifi nmcli radio wifi)" || return 1
    case "$out" in
        enabled)  echo on ;;
        disabled) echo off ;;
        *) return 1 ;;
    esac
}

# set KEY VALUE -> non-zero on failure. Core checks the result with get.
mod_wifi_set() {
    pmm_run wifi nmcli radio wifi "$2"
}
```

The contract:

| Part | Must |
|---|---|
| `PMM_KEYS_<name>` | List the keys, or glob patterns such as `'service.*'`. A key belongs to one module only. |
| `mod_<name>_available` | Return `0` or print a reason and return `1`. Called once per `apply`, for each saved value in `restore`, and also by `status` and `config check`. A missing tool or device is a skip in `apply`. In `restore` it is a failure, and the saved value stays. |
| `mod_<name>_validate KEY VALUE` | Print the value in the exact form `get` will print, so the compare in step 8 can match. |
| `mod_<name>_get KEY [HINT]` | Print the current value. `HINT` is the wanted or saved value. `status` passes the last applied value, or no hint if there is none, so `get` must work without one. The hint names the device for `VALUE@DEVICE` values and may be ignored otherwise. |
| `mod_<name>_set KEY VALUE` | Change it. No need to check the result. |
| `mod_<name>_key_available KEY` | Optional. Return `1` with a reason when this key's device is missing (no microphone, say), so only that key is skipped. |
| `PMM_LAST_<name>` | Optional. Keys that accept `last` in `ac.conf`. Core remembers the AC value in `ac-values.conf` before the battery profile changes it, and puts it back at the next AC apply, which clears it unless the key was skipped. `validate` never sees `last`. Not for `VALUE@DEVICE` keys. |
| `PMM_OPTS_<name>` | Optional. Config keys the module reads from `PMM_PROFILE` itself, such as `display`. Core checks them with `validate` but never gets, sets, saves or restores them. |

Conventions:

- Run external commands through `pmm_run <module> <command>...`. It passes stdout through and logs the command and its error output when it fails.
- Use `local` for every variable, and start helper function names with `_` and the module's name, or a short form of it (`_kbd_`).
- Check whole numbers of up to 3 digits with `pmm_whole_number VAR VALUE MIN MAX`. It stores the number in `VAR` without leading zeros, or returns `1` and leaves the message to the module.
- Don't `exit`, and don't print to stdout except the value or reason asked for.
- Run tools that translate their output in the C locale (`LC_ALL=C`), so the parsing works in every language.
- Give long waits a limit with `timeout`, since apply holds the lock.

Then:

1. Add the module to `PMM_MODULE_ORDER` in `lib/core.sh` if it must run before or after others. Otherwise it runs last, sorted by name.
2. Add a commented line for the key to `profiles/ac.conf` and `profiles/battery.conf`. Existing users' configs are never changed, so new keys are opt-in.
3. Describe the key in [configuration.md](configuration.md).
4. Add a stub and a test (below).

## Tests

`make test` runs the bats tests in `tests/`, 8 at a time if GNU parallel is installed. Nothing in them touches the real machine:

- `pmm_test_setup` in `tests/test_helper.bash` points `HOME` and every `XDG_*` folder pmm uses at a temp folder, and `PMM_SYSFS` at a fake `/sys`. `fake_supply ACAD type=Mains online=1` adds a power supply to it.
- `tests/stubs/` comes first on `PATH`. Each stub stands in for a real command (`xrandr`, `powerprofilesctl`, `rfkill`, `busctl`, `systemctl`, `wpctl`, `pactl`, `udevadm`, `notify-send`) and keeps its state in a file under `$PMM_STUB_STATE`. `stub_set` and `stub_get` read and write that state.
- `PMM_MODULES_DIR` can point core at a folder of fake modules. `fake_module` writes one there.

For a new module, write a stub that answers the calls the module makes and keeps the value in `$PMM_STUB_STATE/<name>`. `tests/stubs/powerprofilesctl` is a short one to copy. Then a test file in the style of `tests/bluetooth.bats`: write a profile with `write_profile`, run `pmm apply --profile battery`, check the stub's state, `saved.conf` and the log, then `pmm restore` and check the state is back. Also test a wrong value and the case where the tool or device is missing.

`make lint` runs `shellcheck` on `bin/`, `lib/`, the install scripts, `tests/test_helper.bash` and `tests/stubs/`, plus the root-free check.
