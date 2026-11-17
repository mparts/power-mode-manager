# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module kbd_backlight: keyboard backlight level 0..max (design §8).
# Prefers UPower over D-Bus (no file permissions needed); falls back to
# /sys/class/leds/*kbd_backlight only when its brightness file is writable
# by this user. Never needs root.

PMM_KEYS_kbd_backlight=(kbd_backlight)

_KBD_DEST=org.freedesktop.UPower
_KBD_PATH=/org/freedesktop/UPower/KbdBacklight
_KBD_IFACE=org.freedesktop.UPower.KbdBacklight

# _kbd_dbus METHOD [SIG ARGS...] -> busctl call on UPower's KbdBacklight.
_kbd_dbus() {
    busctl --system --timeout=3 call "$_KBD_DEST" "$_KBD_PATH" "$_KBD_IFACE" "$@"
}

# _kbd_int REPLY -> prints N from a busctl "i N" reply; 1 if malformed.
_kbd_int() {
    [[ "$1" =~ ^i\ ([0-9]+)$ ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
}

# _kbd_dbus_int METHOD -> prints the integer reply, quietly (for probing).
_kbd_dbus_int() {
    local out
    out="$(_kbd_dbus "$1" 2>/dev/null)" || return 1
    _kbd_int "$out"
}

# _kbd_sysfs_write DIR VAL -> writes the level; errors go to stderr.
_kbd_sysfs_write() { printf '%s\n' "$2" > "$1/brightness"; }

# Prints the first writable sysfs kbd_backlight LED directory; 1 if none.
_kbd_sysfs_dir() {
    local d
    for d in "$PMM_SYSFS"/class/leds/*kbd_backlight; do
        [[ -r "$d/max_brightness" && -w "$d/brightness" ]] && { printf '%s\n' "$d"; return 0; }
    done
    return 1
}

# Prints the backend to use: dbus or sysfs; 1 (with a reason) if neither.
_kbd_backend() {
    if pmm_have busctl && _kbd_dbus_int GetMaxBrightness >/dev/null; then
        echo dbus
    elif _kbd_sysfs_dir >/dev/null; then
        echo sysfs
    else
        echo "no UPower keyboard backlight on D-Bus and no writable sysfs kbd_backlight"
        return 1
    fi
}

# Prints the maximum level for BACKEND.
_kbd_max() {
    local dir max
    if [[ "$1" == dbus ]]; then
        _kbd_dbus_int GetMaxBrightness
    else
        dir="$(_kbd_sysfs_dir)" || return 1
        max="$(< "$dir/max_brightness")"
        [[ "$max" =~ ^[0-9]+$ ]] || return 1
        printf '%s\n' "$max"
    fi
}

mod_kbd_backlight_available() {
    local msg
    msg="$(_kbd_backend)" || { printf '%s\n' "$msg"; return 1; }
}

mod_kbd_backlight_validate() {
    local val="$2" backend max
    backend="$(_kbd_backend)" || { printf '%s\n' "$backend"; return 1; }
    max="$(_kbd_max "$backend")" || { echo "cannot read the maximum level"; return 1; }
    if [[ ! "$val" =~ ^[0-9]{1,3}$ ]] || (( 10#$val > max )); then
        printf 'must be a whole number from 0 to %s\n' "$max"
        return 1
    fi
    echo $(( 10#$val ))
}

mod_kbd_backlight_get() {
    local backend dir val
    backend="$(_kbd_backend)" || return 1
    if [[ "$backend" == dbus ]]; then
        val="$(pmm_run kbd_backlight _kbd_dbus GetBrightness)" || return 1
        _kbd_int "$val"
    else
        dir="$(_kbd_sysfs_dir)" || return 1
        val="$(< "$dir/brightness")"
        [[ "$val" =~ ^[0-9]+$ ]] || return 1
        printf '%s\n' "$val"
    fi
}

mod_kbd_backlight_set() {
    local val="$2" backend dir
    backend="$(_kbd_backend)" || return 1
    if [[ "$backend" == dbus ]]; then
        pmm_run kbd_backlight _kbd_dbus SetBrightness i "$val" >/dev/null
    else
        dir="$(_kbd_sysfs_dir)" || return 1
        pmm_run kbd_backlight _kbd_sysfs_write "$dir" "$val"
    fi
}
