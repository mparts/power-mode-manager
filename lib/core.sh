# shellcheck shell=bash
# shellcheck disable=SC2034  # globals set here are read by bin/pmm and the modules
# Power Mode Manager core. Sourced by bin/pmm, sets no shell options itself.

PMM_VERSION="2.0.0-dev"
PMM_NAME="power-mode-manager"

pmm_init_paths() {
    PMM_SYSFS="${PMM_SYSFS:-/sys}"
    PMM_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/$PMM_NAME"
    PMM_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/$PMM_NAME"
    PMM_LOG_FILE="$PMM_STATE_DIR/pmm.log"
    PMM_SAVED_FILE="$PMM_STATE_DIR/saved.conf"
    PMM_APPLIED_FILE="$PMM_STATE_DIR/last-applied.conf"
    if [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
        PMM_LOCK_FILE="$XDG_RUNTIME_DIR/pmm.lock"
    else
        PMM_LOCK_FILE="/tmp/pmm-$UID.lock"
    fi
    PMM_DAEMON_LOCK_FILE="${PMM_LOCK_FILE%.lock}-daemon.lock"
}

# Writes to the named variable, so callers need no $(...) fork.
pmm_trim() {
    local -n _pmm_trim_out="$1"
    local s="$2"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    _pmm_trim_out="$s"
}

pmm_warn() { printf 'pmm: warning: %s\n' "$*" >&2; }
pmm_err()  { printf 'pmm: error: %s\n' "$*" >&2; }

# Reads `key = value` lines. Never sources the file.
pmm_conf_parse() {
    local file="$1" line key val n=0 rc=0
    local -n _pmm_out="$2"
    [[ -r "$file" ]] || { pmm_err "$file: cannot read"; return 1; }
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        pmm_trim line "${line%%#*}"
        [[ -z "$line" ]] && continue
        if [[ "$line" != *=* ]]; then
            pmm_err "$file:$n: expected 'key = value', got '$line'"
            rc=1
            continue
        fi
        pmm_trim key "${line%%=*}"
        pmm_trim val "${line#*=}"
        if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_.@-]*$ ]]; then
            pmm_err "$file:$n: invalid key '$key'"
            rc=1
            continue
        fi
        _pmm_out["$key"]="$val"
    done < "$file"
    return "$rc"
}

# Global options with their defaults, see docs/configuration.md.
declare -gA PMM_CFG=()
declare -grA PMM_CFG_DEFAULTS=(
    [notify]=yes
    [sound]=/usr/share/sounds/freedesktop/stereo/complete.oga
    [debounce]=2
    [poll_interval]=30
    [log_max_kb]=256
)

pmm_config_validate_global() {
    local key="$1" val="$2"
    case "$key" in
        notify)
            [[ "$val" == yes || "$val" == no ]] && return 0
            pmm_err "pmm.conf: notify must be yes or no, got '$val'" ;;
        sound)
            return 0 ;;
        debounce|poll_interval|log_max_kb)
            [[ "$val" =~ ^[1-9][0-9]{0,5}$ ]] && return 0
            pmm_err "pmm.conf: $key must be a positive integer of at most 6 digits, got '$val'" ;;
    esac
    return 1
}

# Sets PMM_CFG to the defaults plus pmm.conf. On any error it returns 1 and
# leaves PMM_CFG alone, so the daemon can keep its last valid options.
pmm_config_load() {
    local file="$PMM_CONFIG_DIR/pmm.conf" key rc=0
    local -A user_cfg=() cfg=()
    for key in "${!PMM_CFG_DEFAULTS[@]}"; do
        cfg["$key"]="${PMM_CFG_DEFAULTS[$key]}"
    done
    if [[ -f "$file" ]]; then
        pmm_conf_parse "$file" user_cfg || rc=1
    fi
    for key in "${!user_cfg[@]}"; do
        if [[ -z "${PMM_CFG_DEFAULTS[$key]+set}" ]]; then
            pmm_warn "pmm.conf: unknown key '$key' (ignored)"
            continue
        fi
        if pmm_config_validate_global "$key" "${user_cfg[$key]}"; then
            cfg["$key"]="${user_cfg[$key]}"
        else
            rc=1
        fi
    done
    (( rc == 0 )) || return 1
    for key in "${!cfg[@]}"; do
        PMM_CFG["$key"]="${cfg[$key]}"
    done
}

pmm_log() {
    local level="$1" module="$2" line
    shift 2
    printf -v line '%(%Y-%m-%d %H:%M:%S)T %-5s %-13s %s' -1 "$level" "$module" "$*"
    { [[ -d "$PMM_STATE_DIR" ]] || mkdir -p "$PMM_STATE_DIR"; } &&
        printf '%s\n' "$line" >> "$PMM_LOG_FILE"
    if [[ -t 1 ]]; then
        printf '%s\n' "$line"
    fi
    return 0
}

pmm_log_rotate() {
    local f="$PMM_LOG_FILE" size total half
    [[ -f "$f" ]] || return 0
    size="$(stat -c %s "$f")" || return 0
    (( size > PMM_CFG[log_max_kb] * 1024 )) || return 0
    total="$(wc -l < "$f")"
    half=$((total / 2))
    if (( half == 0 )); then
        mv -f "$f" "$f.1"
        return
    fi
    head -n "$half" "$f" > "$f.1" &&
        tail -n "+$((half + 1))" "$f" > "$f.tmp" &&
        mv -f "$f.tmp" "$f"
}

pmm_detect_ac() {
    local d type online
    PMM_AC_STATE=none
    PMM_AC_SUPPLY=""
    for d in "$PMM_SYSFS"/class/power_supply/*; do
        [[ -r "$d/type" ]] || continue
        read -r type < "$d/type" || continue
        [[ "$type" == Mains ]] || continue
        PMM_AC_SUPPLY="${d##*/}"
        online=""
        read -r online < "$d/online" 2>/dev/null
        case "$online" in
            1) PMM_AC_STATE=ac ;;
            0) PMM_AC_STATE=battery ;;
        esac
        return 0
    done
    return 0
}

pmm_detect_battery() {
    local d type
    PMM_BAT_NAME=""
    PMM_BAT_CAPACITY=""
    PMM_BAT_STATUS=""
    for d in "$PMM_SYSFS"/class/power_supply/*; do
        [[ -r "$d/type" ]] || continue
        read -r type < "$d/type" || continue
        [[ "$type" == Battery ]] || continue
        PMM_BAT_NAME="${d##*/}"
        read -r PMM_BAT_CAPACITY < "$d/capacity" 2>/dev/null
        read -r PMM_BAT_STATUS < "$d/status" 2>/dev/null
        return 0
    done
    return 0
}

pmm_lock() {
    local mode="${1:-wait}"
    mkdir -p "${PMM_LOCK_FILE%/*}" || return 1
    exec {PMM_LOCK_FD}>>"$PMM_LOCK_FILE" || return 1
    if [[ "$mode" == nowait ]]; then
        flock -n "$PMM_LOCK_FD"
    else
        flock "$PMM_LOCK_FD"
    fi
}

# Its own file, because the daemon's applies take PMM_LOCK_FILE.
pmm_daemon_lock() {
    mkdir -p "${PMM_DAEMON_LOCK_FILE%/*}" || return 1
    exec {PMM_DAEMON_LOCK_FD}>>"$PMM_DAEMON_LOCK_FILE" || return 1
    flock -n "$PMM_DAEMON_LOCK_FD"
}

pmm_unlock() {
    if [[ -n "${PMM_LOCK_FD:-}" ]]; then
        exec {PMM_LOCK_FD}>&-
        PMM_LOCK_FD=""
    fi
    return 0
}

pmm_state_get() {
    local file="$1" key="$2"
    [[ -f "$file" ]] || return 1
    local -A st=()
    pmm_conf_parse "$file" st 2>/dev/null
    [[ -n "${st[$key]+set}" ]] || return 1
    printf '%s\n' "${st[$key]}"
}

pmm_state_unset() {
    local file="$1" key="$2" line k tmp
    [[ -f "$file" ]] || return 0
    tmp="$(mktemp "$file.XXXXXX")" || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        pmm_trim k "${line%%=*}"
        [[ "$line" == *=* && "$k" == "$key" ]] || printf '%s\n' "$line"
    done < "$file" > "$tmp"
    mv -f "$tmp" "$file"
}

pmm_state_set() {
    local file="$1" key="$2" val="$3"
    [[ -d "${file%/*}" ]] || mkdir -p "${file%/*}" || return 1
    pmm_state_unset "$file" "$key" || return 1
    printf '%s = %s\n' "$key" "$val" >> "$file"
}

# A value that names a device (VALUE@DEVICE) is saved as KEY@DEVICE, so each
# device keeps its own original.
pmm_saved_slot() {
    local dev
    if [[ "$2" == *@* ]]; then
        dev="${2#*@}"
        printf '%s@%s\n' "$1" "${dev//[^A-Za-z0-9_.@-]/_}"
    else
        printf '%s\n' "$1"
    fi
}

pmm_slot_key() { printf '%s\n' "${1%%@*}"; }

pmm_saved_slots() {
    local k
    while IFS= read -r k; do
        [[ "$k" == "$1" || "$k" == "$1"@* ]] && printf '%s\n' "$k"
    done < <(pmm_state_keys "$PMM_SAVED_FILE")
    return 0
}

# First write wins per device, until restore unsets it. An original an older
# pmm saved under the plain key counts for its device. Prints the slot only
# when it saved a new original.
pmm_save_original() {
    local slot k
    slot="$(pmm_saved_slot "$1" "$2")"
    while IFS= read -r k; do
        [[ "$(pmm_saved_slot "$1" "$(pmm_state_get "$PMM_SAVED_FILE" "$k")")" == "$slot" ]] &&
            return 0
    done < <(pmm_saved_slots "$1")
    pmm_state_set "$PMM_SAVED_FILE" "$slot" "$2" || return 1
    printf '%s\n' "$slot"
}

pmm_have() { command -v "$1" >/dev/null 2>&1; }

# Logs a failure with its stderr. stdout passes through, so callers can capture it.
pmm_run() {
    local module="$1" err rc
    shift
    { err="$("$@" 2>&1 1>&3 3>&-)"; rc=$?; } 3>&1
    if (( rc != 0 )); then
        pmm_log ERROR "$module" "'$*' failed ($rc): ${err//$'\n'/ }"
    fi
    return "$rc"
}

# Modules not listed here run afterwards, in name order.
PMM_MODULE_ORDER=(power_profile display backlight bluetooth kbd_backlight services audio)
PMM_MODULES=()

# Each module declares PMM_KEYS_<name>=(key or glob pattern...).
pmm_modules_load() {
    local dir="${PMM_MODULES_DIR:-$PMM_ROOT/lib/modules}" f name
    local -A found=()
    PMM_MODULES=()
    for f in "$dir"/*.sh; do
        [[ -f "$f" ]] || continue
        # shellcheck source=/dev/null
        source "$f"
        name="${f##*/}"
        found["${name%.sh}"]=1
    done
    for name in "${PMM_MODULE_ORDER[@]}"; do
        [[ -n "${found[$name]+set}" ]] && PMM_MODULES+=("$name") && unset 'found[$name]'
    done
    while IFS= read -r name; do
        [[ -n "$name" ]] && PMM_MODULES+=("$name")
    done < <(printf '%s\n' "${!found[@]}" | sort)
}

pmm_key_module() {
    local key="$1" mod pat keys
    for mod in "${PMM_MODULES[@]}"; do
        keys="PMM_KEYS_${mod}[@]"
        for pat in "${!keys}"; do
            # shellcheck disable=SC2053  # pattern match is intended
            if [[ "$key" == $pat ]]; then
                printf '%s\n' "$mod"
                return 0
            fi
        done
    done
    return 1
}

# Options (PMM_OPTS_<module>) are config only: the module reads them itself,
# pmm never applies, saves or restores them.
pmm_option_module() {
    local key="$1" mod opts o
    for mod in "${PMM_MODULES[@]}"; do
        opts="PMM_OPTS_${mod}[@]"
        for o in "${!opts}"; do
            [[ "$key" == "$o" ]] && printf '%s\n' "$mod" && return 0
        done
    done
    return 1
}

pmm_key_is_option() { pmm_option_module "$1" >/dev/null; }

pmm_keys_ordered() {
    local key mod
    local -A by_mod=()
    for key in "$@"; do
        pmm_key_is_option "$key" && continue
        if mod="$(pmm_key_module "$key")"; then
            by_mod["$mod"]+="$key"$'\n'
        else
            pmm_warn "unknown setting '$key' (ignored)"
        fi
    done
    for mod in "${PMM_MODULES[@]}"; do
        [[ -n "${by_mod[$mod]:-}" ]] && printf '%s' "${by_mod[$mod]}" | sort
    done
    return 0
}

declare -gA PMM_PROFILE=()

pmm_profile_load() {
    local name="$1" file="$PMM_CONFIG_DIR/$1.conf"
    PMM_PROFILE=()
    if [[ ! -f "$file" ]]; then
        pmm_err "$file: not found (run install.sh, or copy profiles/$name.conf there)"
        return 1
    fi
    pmm_conf_parse "$file" PMM_PROFILE
}

pmm_state_keys() {
    local file="$1" line k
    [[ -f "$file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" == *=* ]] || continue
        pmm_trim k "${line%%=*}"
        printf '%s\n' "$k"
    done < "$file"
    return 0
}

# Outcome codes of pmm_apply_key and pmm_restore_key. Failed is 1.
PMM_RC_CHANGED=0 PMM_RC_UNCHANGED=3 PMM_RC_SKIPPED=4

pmm_count_rc() {
    local -n _pmm_cnt="$2"
    local k
    case "$1" in
        "$PMM_RC_CHANGED")   k=changed ;;
        "$PMM_RC_UNCHANGED") k=unchanged ;;
        "$PMM_RC_SKIPPED")   k=skipped ;;
        *)                   k=failed ;;
    esac
    _pmm_cnt["$k"]=$(( ${_pmm_cnt["$k"]:-0} + 1 ))
}

pmm_summary() {
    local label="$1" word="$2"
    local -n _pmm_sum="$3"
    printf '%s: %d %s, %d unchanged, %d failed' "$label" \
        "${_pmm_sum[changed]:-0}" "$word" "${_pmm_sum[unchanged]:-0}" "${_pmm_sum[failed]:-0}"
    (( ${_pmm_sum[skipped]:-0} )) && printf ', %d skipped' "${_pmm_sum[skipped]}"
    printf '\n'
}

# Never fails, problems are WARNs in the log. `timeout 5` keeps a stuck D-Bus
# or sound server from stalling apply.
pmm_announce() {
    local profile="$1" summary="$2" icon=battery snd="${PMM_CFG[sound]}"
    [[ "$profile" == ac ]] && icon=ac-adapter
    if [[ "${PMM_CFG[notify]}" == yes ]]; then
        if ! command -v notify-send >/dev/null; then
            pmm_log WARN core "notify-send not found: no notification"
        elif ! timeout 5 notify-send --app-name="Power Mode Manager" --icon="$icon" \
                -- "Power mode: $profile" "$summary" >/dev/null 2>&1; then
            pmm_log WARN core "notification failed"
        fi
    fi
    [[ -n "$snd" ]] || return 0
    if [[ ! -f "$snd" ]]; then
        pmm_log WARN core "sound file not found: $snd"
    elif ! command -v paplay >/dev/null; then
        pmm_log WARN core "paplay not found: no sound"
    elif ! timeout 5 paplay -- "$snd" >/dev/null 2>&1; then
        pmm_log WARN core "playing $snd failed"
    fi
    return 0
}

pmm_check_options() {
    local mod="$1" dry="$2" opts o msg rc=0
    opts="PMM_OPTS_${mod}[@]"
    for o in "${!opts}"; do
        [[ -n "${PMM_PROFILE[$o]+set}" ]] || continue
        msg="$("mod_${mod}_validate" "$o" "${PMM_PROFILE[$o]}")" && continue
        rc=1
        if [[ "$dry" == 1 ]]; then
            printf '%s: invalid value %s (%s)\n' "$o" "'${PMM_PROFILE[$o]}'" "$msg"
        else
            pmm_log ERROR "$mod" "$o: invalid value '${PMM_PROFILE[$o]}': $msg"
        fi
    done
    return "$rc"
}

# Per-apply cache, filled in the parent shell so the per-key subshells inherit it.
declare -gA PMM_KEY_MOD=() PMM_MOD_AVAIL=()

pmm_resolve_keys() {
    local key mod msg
    PMM_KEY_MOD=() PMM_MOD_AVAIL=()
    for key in "$@"; do
        mod="$(pmm_key_module "$key")" || continue
        PMM_KEY_MOD["$key"]="$mod"
        [[ -n "${PMM_MOD_AVAIL[$mod]:-}" ]] && continue
        if msg="$("mod_${mod}_available")"; then
            PMM_MOD_AVAIL["$mod"]=yes
        else
            PMM_MOD_AVAIL["$mod"]="no:$msg"
        fi
    done
    return 0
}

pmm_mod_available() {
    case "${PMM_MOD_AVAIL[$1]:-}" in
        yes) return 0 ;;
        no:*) printf '%s\n' "${PMM_MOD_AVAIL[$1]#no:}"; return 1 ;;
    esac
    "mod_${1}_available"
}

pmm_key_mod() {
    if [[ -n "${PMM_KEY_MOD[$1]:-}" ]]; then
        printf '%s\n' "${PMM_KEY_MOD[$1]}"
    else
        pmm_key_module "$1"
    fi
}

# Unavailable modules get no verdict: their keys are skipped later anyway.
pmm_options_verdicts() {
    local dry="$1" key mod
    local -n _pmm_verdict="$2"
    local -A by_mod=()
    shift 2
    for key in "$@"; do
        mod="$(pmm_key_mod "$key")" || continue
        if [[ -z "${by_mod[$mod]+set}" ]]; then
            if ! ( pmm_mod_available "$mod" >/dev/null ); then
                by_mod[$mod]=""
            elif ( pmm_check_options "$mod" "$dry" ); then
                by_mod[$mod]=ok
            else
                by_mod[$mod]=bad
            fi
        fi
        [[ -n "${by_mod[$mod]}" ]] && _pmm_verdict["$key"]="${by_mod[$mod]}"
    done
    return 0
}

# Optional module hook: is this key's device there (a mic, say)?
pmm_key_available() {
    declare -F "mod_${1}_key_available" >/dev/null || return 0
    "mod_${1}_key_available" "$2"
}

pmm_skip_key() {
    if [[ "$3" == 1 ]]; then
        printf '%s: skipped (%s)\n' "$1" "$4"
    else
        pmm_log WARN "$2" "$1: skipped, ${4:-not available}"
    fi
}

# Own subshell: a module that calls exit only fails this call.
pmm_mod_set() { ( "mod_${1}_set" "$2" "$3" ); }

# After a failed apply that left the device as it was, forget the original
# saved just now: a later restore must not overwrite a hand change.
pmm_forget_unchanged() {
    [[ -n "$3" && "$5" == "$4" ]] || return 0
    pmm_state_unset "$PMM_SAVED_FILE" "$3" ||
        pmm_log WARN "$1" "$2: cannot drop the original saved for an unchanged setting"
}

# Flow: docs/architecture.md ("Applying one setting"). Run it in a subshell,
# which exits with the outcome code. So module calls must not exit it: get,
# validate and available run in $(...), set through pmm_mod_set.
pmm_apply_key() {
    local key="$1" val="$2" dry="$3" opts="${4:-check}" mod msg want cur after new_slot
    mod="$(pmm_key_mod "$key")" || return 1

    if ! msg="$(pmm_mod_available "$mod")"; then
        pmm_skip_key "$key" "$mod" "$dry" "$msg"
        return "$PMM_RC_SKIPPED"
    fi
    case "$opts" in
        check) pmm_check_options "$mod" "$dry" || return 1 ;;
        bad)
            [[ "$dry" == 1 ]] && printf '%s: not planned (invalid %s option)\n' "$key" "$mod" && return 1
            pmm_log WARN "$mod" "$key: not applied, invalid $mod option"
            return 1 ;;
    esac
    if ! want="$("mod_${mod}_validate" "$key" "$val")"; then
        [[ "$dry" == 1 ]] && printf '%s: invalid value %s (%s)\n' "$key" "'$val'" "$want" && return 1
        pmm_log ERROR "$mod" "$key: invalid value '$val': $want"
        return 1
    fi
    # After validate, so a bad value is still reported.
    if ! msg="$(pmm_key_available "$mod" "$key")"; then
        pmm_skip_key "$key" "$mod" "$dry" "$msg"
        return "$PMM_RC_SKIPPED"
    fi
    if ! cur="$("mod_${mod}_get" "$key" "$want")"; then
        [[ "$dry" == 1 ]] && printf '%s: cannot read current value\n' "$key" && return 1
        pmm_log ERROR "$mod" "$key: cannot read current value"
        return 1
    fi
    if [[ "$cur" == "$want" ]]; then
        if [[ "$dry" == 1 ]]; then
            printf '%s: %s (unchanged)\n' "$key" "$cur"
        else
            pmm_log INFO "$mod" "$key: $cur (unchanged)"
            pmm_state_set "$PMM_APPLIED_FILE" "$key" "$want"
        fi
        return "$PMM_RC_UNCHANGED"
    fi
    if [[ "$dry" == 1 ]]; then
        printf '%s: %s → %s\n' "$key" "$cur" "$want"
        return "$PMM_RC_CHANGED"
    fi

    new_slot="$(pmm_save_original "$key" "$cur")" || {
        pmm_log ERROR "$mod" "$key: cannot save original value, not changing it"
        return 1
    }
    pmm_mod_set "$mod" "$key" "$want" || {
        pmm_log ERROR "$mod" "$key: setting $cur → $want failed (status $?)"
        after="$("mod_${mod}_get" "$key" "$want")" || after="?"
        pmm_forget_unchanged "$mod" "$key" "$new_slot" "$cur" "$after"
        return 1
    }
    after="$("mod_${mod}_get" "$key" "$want")"
    if [[ "$after" != "$want" ]]; then
        pmm_log ERROR "$mod" "$key: $cur → $want not verified (now '$after')"
        pmm_forget_unchanged "$mod" "$key" "$new_slot" "$cur" "$after"
        return 1
    fi
    pmm_state_set "$PMM_APPLIED_FILE" "$key" "$want"
    pmm_log INFO "$mod" "$key: $cur → $want (verified)"
    return 0
}

# Failures keep the saved value, so restore can be retried.
pmm_restore_key() {
    local slot="$1" dry="$2" key mod msg saved cur after applied
    key="$(pmm_slot_key "$slot")"
    if ! saved="$(pmm_state_get "$PMM_SAVED_FILE" "$slot")"; then
        pmm_warn "$key: nothing saved"
        return "$PMM_RC_SKIPPED"
    fi
    if ! mod="$(pmm_key_module "$key")"; then
        pmm_err "$key: no module handles this setting"
        return 1
    fi
    if ! msg="$("mod_${mod}_available")"; then
        [[ "$dry" == 1 ]] && printf '%s: cannot restore (%s)\n' "$slot" "$msg" && return 1
        pmm_log ERROR "$mod" "$slot: cannot restore, ${msg:-not available}"
        return 1
    fi
    cur="$("mod_${mod}_get" "$key" "$saved")" || cur="?"
    if [[ "$dry" == 1 ]]; then
        if [[ "$cur" == "$saved" ]]; then
            printf '%s: %s (already the saved value)\n' "$key" "$cur"
            return "$PMM_RC_UNCHANGED"
        fi
        printf '%s: %s → %s\n' "$key" "$cur" "$saved"
        return "$PMM_RC_CHANGED"
    fi
    local rc="$PMM_RC_CHANGED"
    if [[ "$cur" != "$saved" ]]; then
        pmm_mod_set "$mod" "$key" "$saved" || {
            pmm_log ERROR "$mod" "$key: restoring $cur → $saved failed (status $?)"
            return 1
        }
        after="$("mod_${mod}_get" "$key" "$saved")"
        if [[ "$after" != "$saved" ]]; then
            pmm_log ERROR "$mod" "$key: restore $cur → $saved not verified (now '$after')"
            return 1
        fi
        pmm_log INFO "$mod" "$key: $cur → $saved (restored, verified)"
    else
        pmm_log INFO "$mod" "$key: $cur (already the saved value)"
        rc="$PMM_RC_UNCHANGED"
    fi
    pmm_state_unset "$PMM_SAVED_FILE" "$slot"
    # The applied value is one per key: forget it with the key's last original,
    # or when it names the device just restored.
    applied="$(pmm_state_get "$PMM_APPLIED_FILE" "$key")" || applied=""
    if [[ -z "$(pmm_saved_slots "$key")" || "$(pmm_saved_slot "$key" "$applied")" == "$slot" ]]; then
        pmm_state_unset "$PMM_APPLIED_FILE" "$key"
    fi
    return "$rc"
}
