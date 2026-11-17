# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module bluetooth: on/off via rfkill (design §8). No root needed: /dev/rfkill
# is writable by the active session.

PMM_KEYS_bluetooth=(bluetooth)

# Prints one line per bluetooth rfkill device: "SOFT HARD" (yes/no each).
# Not wrapped in pmm_run: available uses it to decide on a skip, which isn't
# an error.
_bluetooth_devices() {
    rfkill list bluetooth 2>/dev/null | awk '
        /^[0-9]+:/ { if (seen) print soft, hard; seen = 1; soft = hard = "" }
        /^\tSoft blocked:/ { soft = $3 }
        /^\tHard blocked:/ { hard = $3 }
        END { if (seen) print soft, hard }'
}

mod_bluetooth_available() {
    local devs soft hard
    pmm_have rfkill || { echo "rfkill not found"; return 1; }
    rfkill list bluetooth >/dev/null 2>&1 || { echo "rfkill cannot read /dev/rfkill"; return 1; }
    devs="$(_bluetooth_devices)"
    [[ -n "$devs" ]] || { echo "no bluetooth rfkill device"; return 1; }
    # A hard block (hardware/airplane switch) can't be changed from here;
    # skip rather than fail every apply or mistake it for a soft "off".
    while read -r soft hard; do
        [[ "$hard" == no ]] && return 0
    done <<< "$devs"
    echo "bluetooth is hard-blocked (hardware or airplane switch)"
    return 1
}

mod_bluetooth_validate() {
    case "$2" in
        on|off) printf '%s\n' "$2" ;;
        *) echo "must be on or off"; return 1 ;;
    esac
}

# on if any device is neither soft- nor hard-blocked, else off.
mod_bluetooth_get() {
    local devs soft hard
    devs="$(_bluetooth_devices)" || return 1
    [[ -n "$devs" ]] || return 1
    while read -r soft hard; do
        [[ "$soft" == no && "$hard" == no ]] && { echo on; return 0; }
    done <<< "$devs"
    echo off
}

mod_bluetooth_set() {
    local i
    case "$2" in
        on)  pmm_run bluetooth rfkill unblock bluetooth || return 1 ;;
        off) pmm_run bluetooth rfkill block bluetooth || return 1 ;;
        *)   return 1 ;;
    esac
    # btusb drops and re-creates the hci rfkill entry on block/unblock; give
    # it up to 2 s to settle so core's verify reads the final state.
    for (( i = 0; i < 10; i++ )); do
        [[ "$(mod_bluetooth_get 2>/dev/null)" == "$2" ]] && return 0
        sleep 0.2
    done
}
