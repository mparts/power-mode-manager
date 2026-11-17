# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module backlight (opt-in): real panel backlight in percent, 5-100 (design §8).
# Prefers Cinnamon's power daemon over D-Bus (what the brightness keys use, so
# the OSD and slider stay in sync); falls back to the xrandr `Backlight`
# output property. Never touches colour gamma.

PMM_KEYS_backlight=(backlight)

_BL_DEST=org.cinnamon.SettingsDaemon.Power.Screen
_BL_PATH=/org/cinnamon/SettingsDaemon/Power

# _backlight_dbus METHOD [SIG ARGS...] -> busctl call on Cinnamon's Screen.
_backlight_dbus() {
    busctl --user --timeout=3 call "$_BL_DEST" "$_BL_PATH" "$_BL_DEST" "$@"
}

# Sets _BL_OUT, _BL_RAW, _BL_MIN, _BL_MAX from the first connected output
# with a Backlight property; 1 if there is none.
_backlight_xrandr_read() {
    local rec
    rec="$(xrandr --query --prop 2>/dev/null | awk '
        /^[^ \t]/ { out = ($2 == "connected") ? $1 : ""; want = 0; next }
        out != "" && /^\tBacklight:/ { val = $2; want = 1; next }
        want && /range:/ {
            gsub(/[(),]/, " ")
            print out, val, $2, $3
            exit
        }
        { want = 0 }')"
    [[ -n "$rec" ]] || return 1
    read -r _BL_OUT _BL_RAW _BL_MIN _BL_MAX <<< "$rec"
    (( _BL_MAX > _BL_MIN ))
}

# Prints the backend to use: dbus or xrandr; 1 (with a reason) if neither.
_backlight_backend() {
    if pmm_have busctl && _backlight_dbus GetPercentage >/dev/null 2>&1; then
        echo dbus
    elif pmm_have xrandr && _backlight_xrandr_read; then
        echo xrandr
    else
        echo "no Cinnamon screen brightness on D-Bus and no xrandr Backlight property"
        return 1
    fi
}

# Percent <-> raw property value, rounded to nearest.
_backlight_to_raw() { echo $(( _BL_MIN + ($1 * (_BL_MAX - _BL_MIN) + 50) / 100 )); }
_backlight_to_pct() {
    local span=$(( _BL_MAX - _BL_MIN ))
    echo $(( (($1 - _BL_MIN) * 100 + span / 2) / span ))
}

mod_backlight_available() {
    local msg
    msg="$(_backlight_backend)" || { printf '%s\n' "$msg"; return 1; }
}

mod_backlight_validate() {
    local val="$2" backend
    if [[ ! "$val" =~ ^[0-9]{1,3}$ ]] || (( 10#$val < 5 || 10#$val > 100 )); then
        echo "must be a whole percent from 5 to 100"
        return 1
    fi
    val=$(( 10#$val ))
    backend="$(_backlight_backend)" || { printf '%s\n' "$backend"; return 1; }
    if [[ "$backend" == xrandr ]]; then
        # Snap to what the property's range can hold, so verify can match,
        # never below the 5 % floor (a coarse range could round to black).
        local raw
        _backlight_xrandr_read || { echo "xrandr query failed"; return 1; }
        raw="$(_backlight_to_raw "$val")"
        while (( $(_backlight_to_pct "$raw") < 5 && raw < _BL_MAX )); do
            raw=$(( raw + 1 ))
        done
        val="$(_backlight_to_pct "$raw")"
    fi
    printf '%s\n' "$val"
}

mod_backlight_get() {
    local backend out
    backend="$(_backlight_backend)" || return 1
    if [[ "$backend" == dbus ]]; then
        out="$(pmm_run backlight _backlight_dbus GetPercentage)" || return 1
        [[ "$out" =~ ^u\ ([0-9]+)$ ]] || return 1
        printf '%s\n' "${BASH_REMATCH[1]}"
    else
        _backlight_xrandr_read || return 1
        _backlight_to_pct "$_BL_RAW"
    fi
}

mod_backlight_set() {
    local val="$2" backend
    backend="$(_backlight_backend)" || return 1
    if [[ "$backend" == dbus ]]; then
        pmm_run backlight _backlight_dbus SetPercentage u "$val" >/dev/null
    else
        _backlight_xrandr_read || return 1
        pmm_run backlight xrandr --output "$_BL_OUT" --set Backlight "$(_backlight_to_raw "$val")"
    fi
}
