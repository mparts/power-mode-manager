# shellcheck shell=bash
# Library: globals set here are read by bin/pmm and the modules.
# shellcheck disable=SC2034
# Power Mode Manager core: paths, config, logging, AC/battery detection,
# locking and saved state. Sourced by bin/pmm; sets no shell options itself.

PMM_VERSION="2.0.0-dev"
PMM_NAME="power-mode-manager"

# ---------------------------------------------------------------- paths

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

# ---------------------------------------------------------------- helpers

# pmm_trim VAR STRING -> sets VAR to STRING without leading or trailing
# whitespace. Writes a variable, so callers need no $(...) fork.
pmm_trim() {
    local -n _pmm_trim_out="$1"
    local s="$2"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    _pmm_trim_out="$s"
}

pmm_warn() { printf 'pmm: warning: %s\n' "$*" >&2; }
pmm_err()  { printf 'pmm: error: %s\n' "$*" >&2; }

# ---------------------------------------------------------------- config

# pmm_conf_parse FILE ARRAY_NAME
# Parses `key = value` lines into the named associative array. Never sources.
# Returns 1 (after reporting every bad line as file:line) if any line is invalid.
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
declare -gA PMM_CFG=(
    [notify]=yes
    [sound]=/usr/share/sounds/freedesktop/stereo/complete.oga
    [debounce]=2
    [poll_interval]=30
    [log_max_kb]=256
)

# pmm_config_validate_global KEY VALUE -> 0 if valid, else 1 with a message
pmm_config_validate_global() {
    local key="$1" val="$2"
    case "$key" in
        notify)
            [[ "$val" == yes || "$val" == no ]] && return 0
            pmm_err "pmm.conf: notify must be yes or no, got '$val'" ;;
        sound)
            return 0 ;;
        debounce|poll_interval|log_max_kb)
            [[ "$val" =~ ^[1-9][0-9]*$ ]] && return 0
            pmm_err "pmm.conf: $key must be a positive integer, got '$val'" ;;
    esac
    return 1
}

# Loads pmm.conf over the defaults. Unknown keys warn; invalid values fail.
# Returns 1 on any error (caller exits 2: nothing changed).
pmm_config_load() {
    local file="$PMM_CONFIG_DIR/pmm.conf" key rc=0
    [[ -f "$file" ]] || return 0
    local -A user_cfg=()
    pmm_conf_parse "$file" user_cfg || rc=1
    for key in "${!user_cfg[@]}"; do
        if [[ -z "${PMM_CFG[$key]+set}" ]]; then
            pmm_warn "pmm.conf: unknown key '$key' (ignored)"
            continue
        fi
        if pmm_config_validate_global "$key" "${user_cfg[$key]}"; then
            PMM_CFG["$key"]="${user_cfg[$key]}"
        else
            rc=1
        fi
    done
    return "$rc"
}

# ---------------------------------------------------------------- logging

# pmm_log LEVEL MODULE MESSAGE...
# One line per call in the log; echoed to stdout only when it's a terminal.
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

# Over log_max_kb: the older half moves to pmm.log.1 (replacing it),
# the newer half stays in pmm.log. Called at the start of each apply.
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

# ---------------------------------------------------------------- power supply

# Sets PMM_AC_STATE (ac|battery|none) and PMM_AC_SUPPLY (name or empty).
# Uses the first supply with type=Mains; no Mains or unreadable -> none.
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

# Sets PMM_BAT_NAME, PMM_BAT_CAPACITY, PMM_BAT_STATUS (empty if no battery).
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

# ---------------------------------------------------------------- locking

# pmm_lock [wait|nowait] -> 0 when the lock is held, 1 otherwise.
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

# pmm_daemon_lock -> 0 when this process is the only daemon, 1 otherwise.
# Its own file: the daemon runs applies, which take PMM_LOCK_FILE.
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

# ---------------------------------------------------------------- state files

# pmm_state_get FILE KEY -> prints the value; 1 if absent.
pmm_state_get() {
    local file="$1" key="$2"
    [[ -f "$file" ]] || return 1
    local -A st=()
    pmm_conf_parse "$file" st 2>/dev/null
    [[ -n "${st[$key]+set}" ]] || return 1
    printf '%s\n' "${st[$key]}"
}

# pmm_state_unset FILE KEY -> removes KEY's line, keeps the rest in order.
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

# pmm_state_set FILE KEY VALUE -> replaces any previous value.
pmm_state_set() {
    local file="$1" key="$2" val="$3"
    [[ -d "${file%/*}" ]] || mkdir -p "${file%/*}" || return 1
    pmm_state_unset "$file" "$key" || return 1
    printf '%s = %s\n' "$key" "$val" >> "$file"
}

# pmm_saved_slot KEY VALUE -> the saved.conf key for VALUE: KEY@DEVICE when
# the value names a device (VALUE@DEVICE, e.g. display and audio), else KEY.
# So each device keeps its own original. Characters a key can't hold become _
# (the value keeps the real name).
pmm_saved_slot() {
    local dev
    if [[ "$2" == *@* ]]; then
        dev="${2#*@}"
        printf '%s@%s\n' "$1" "${dev//[^A-Za-z0-9_.@-]/_}"
    else
        printf '%s\n' "$1"
    fi
}

# pmm_slot_key SLOT -> the setting a saved.conf key belongs to.
pmm_slot_key() { printf '%s\n' "${1%%@*}"; }

# pmm_saved_slots KEY -> the saved.conf keys holding originals of KEY (KEY and
# KEY@DEVICE), in file order. KEY may itself be one slot.
pmm_saved_slots() {
    local k
    while IFS= read -r k; do
        [[ "$k" == "$1" || "$k" == "$1"@* ]] && printf '%s\n' "$k"
    done < <(pmm_state_keys "$PMM_SAVED_FILE")
    return 0
}

# pmm_save_original KEY VALUE -> first write wins per device, until restore
# unsets it. An original saved under the plain key with the same device
# (older pmm) counts as that device's. Prints the slot when it saved a new
# original, nothing when one was already there.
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

# ---------------------------------------------------------------- commands

# pmm_have CMD -> 0 if CMD is on PATH.
pmm_have() { command -v "$1" >/dev/null 2>&1; }

# pmm_run MODULE CMD ARGS... -> runs CMD; on failure logs it with its stderr.
# stdout passes through (fd 3) so callers can capture it; stderr is captured
# in a variable, not a temp file.
pmm_run() {
    local module="$1" err rc
    shift
    { err="$("$@" 2>&1 1>&3 3>&-)"; rc=$?; } 3>&1
    if (( rc != 0 )); then
        pmm_log ERROR "$module" "'$*' failed ($rc): ${err//$'\n'/ }"
    fi
    return "$rc"
}

# ---------------------------------------------------------------- modules

# Application order. Modules not listed here run afterwards
# in name order.
PMM_MODULE_ORDER=(power_profile display backlight bluetooth kbd_backlight services audio)
PMM_MODULES=()

# Sources lib/modules/*.sh and fills PMM_MODULES in application order.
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

# pmm_key_module KEY -> prints the module that owns KEY; 1 if none.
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

# pmm_option_module KEY -> prints the module that declares KEY in
# PMM_OPTS_<module> (a config-only option it reads itself, never applied,
# saved or restored); 1 if none.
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

# pmm_key_is_option KEY -> 0 if KEY is a module option.
pmm_key_is_option() { pmm_option_module "$1" >/dev/null; }

# pmm_keys_ordered KEY... -> prints the settings to apply, in application
# order (module order, then name); skips options, warns about unknown keys.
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

# ---------------------------------------------------------------- profiles

declare -gA PMM_PROFILE=()

# pmm_profile_load NAME -> fills PMM_PROFILE from <config>/<NAME>.conf.
# Returns 1 (config error: nothing should change) if missing or malformed.
pmm_profile_load() {
    local name="$1" file="$PMM_CONFIG_DIR/$1.conf"
    PMM_PROFILE=()
    PMM_PROFILE_FILE="$file"
    if [[ ! -f "$file" ]]; then
        pmm_err "$file: not found (run install.sh, or copy profiles/$name.conf there)"
        return 1
    fi
    pmm_conf_parse "$file" PMM_PROFILE
}

# pmm_state_keys FILE -> prints the keys of a state file in file order.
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

# ---------------------------------------------------------------- apply / restore

# Outcome codes of pmm_apply_key / pmm_restore_key.
PMM_RC_CHANGED=0 PMM_RC_FAILED=1 PMM_RC_UNCHANGED=3 PMM_RC_SKIPPED=4

# pmm_count_rc RC ARRAY_NAME -> adds one to changed/unchanged/failed/skipped;
# any code other than the PMM_RC_* ones (a signal, 127, ...) counts as failed.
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

# pmm_summary LABEL CHANGED_WORD ARRAY_NAME -> one summary line on stdout,
# e.g. `ac: 1 changed, 0 unchanged, 1 failed` (`, N skipped` only if N > 0).
pmm_summary() {
    local label="$1" word="$2"
    local -n _pmm_sum="$3"
    printf '%s: %d %s, %d unchanged, %d failed' "$label" \
        "${_pmm_sum[changed]:-0}" "$word" "${_pmm_sum[unchanged]:-0}" "${_pmm_sum[failed]:-0}"
    (( ${_pmm_sum[skipped]:-0} )) && printf ', %d skipped' "${_pmm_sum[skipped]}"
    printf '\n'
}

# pmm_announce PROFILE SUMMARY -> desktop notification and sound after a
# switch, per pmm.conf `notify` and `sound`. Never fails: each
# problem is a WARN in the log. Bounded by `timeout 5`, so a stuck D-Bus or
# sound server can't stall apply.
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

# pmm_check_options MODULE DRY_RUN -> validates each option of MODULE that
# the profile sets, with the module's validate; errors name the option.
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

# Per-apply cache, filled by pmm_resolve_keys in the parent shell so the
# per-key subshells inherit it: key to module, and module to availability
# ("yes" or "no:<reason>").
declare -gA PMM_KEY_MOD=() PMM_MOD_AVAIL=()

# pmm_resolve_keys KEY... -> fills PMM_KEY_MOD and PMM_MOD_AVAIL, running each
# module's available check once.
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

# pmm_mod_available MOD -> 0 if MOD is available, else 1 with the reason on
# stdout. Reads PMM_MOD_AVAIL, or asks the module when it isn't cached.
pmm_mod_available() {
    case "${PMM_MOD_AVAIL[$1]:-}" in
        yes) return 0 ;;
        no:*) printf '%s\n' "${PMM_MOD_AVAIL[$1]#no:}"; return 1 ;;
    esac
    "mod_${1}_available"
}

# pmm_key_mod KEY -> prints KEY's module from PMM_KEY_MOD, or looks it up.
pmm_key_mod() {
    if [[ -n "${PMM_KEY_MOD[$1]:-}" ]]; then
        printf '%s\n' "${PMM_KEY_MOD[$1]}"
    else
        pmm_key_module "$1"
    fi
}

# pmm_options_verdicts DRY_RUN ARRAY_NAME KEY... -> checks the options of
# each module owning one of KEYs once, and sets ARRAY_NAME[KEY] to ok or bad.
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

# pmm_key_available MOD KEY -> 0 unless the module's optional
# mod_<m>_key_available hook says this key's device is missing (reason on
# stdout).
pmm_key_available() {
    declare -F "mod_${1}_key_available" >/dev/null || return 0
    "mod_${1}_key_available" "$2"
}

# pmm_skip_key KEY MOD DRY MSG -> reports a skipped key (dry run: printed).
pmm_skip_key() {
    if [[ "$3" == 1 ]]; then
        printf '%s: skipped (%s)\n' "$1" "$4"
    else
        pmm_log WARN "$2" "$1: skipped, ${4:-not available}"
    fi
}

# pmm_mod_set MOD KEY VALUE -> runs the module's set in its own subshell, so a
# module that calls exit (even with an outcome code such as 3) only fails this
# call; returns set's status.
pmm_mod_set() { ( "mod_${1}_set" "$2" "$3" ); }

# pmm_forget_unchanged MOD KEY SLOT CUR NOW -> after a failed apply, forgets
# the original saved just now (SLOT, empty if one was already there) when the
# device still reads CUR: pmm changed nothing, so a later restore must not
# overwrite a hand change. If the device did change, the original stays.
pmm_forget_unchanged() {
    [[ -n "$3" && "$5" == "$4" ]] || return 0
    pmm_state_unset "$PMM_SAVED_FILE" "$3" ||
        pmm_log WARN "$1" "$2: cannot drop the original saved for an unchanged setting"
}

# pmm_apply_key KEY VALUE DRY_RUN [OPTS] -> runs the flow for one key, as in
# docs/architecture.md ("Applying one setting").
# OPTS is the module's options verdict: check (default: check them here), ok
# (already checked) or bad (already reported: the key is not applied).
# Run it in a subshell: a failing module can't affect the others. That subshell
# exits with the outcome code, so module calls must not exit it: get, validate
# and available run in $(...), set via pmm_mod_set.
# Returns a PMM_RC_* code: changed (or would change), unchanged, skipped
# (module, or this key's device, unavailable) or failed.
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
    # Optional per-key check, after validate so a bad value is still reported:
    # the module is there but this key's device isn't (e.g. no mic).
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

# pmm_restore_key SLOT DRY_RUN -> puts back the saved original of one
# saved.conf key (KEY or KEY@DEVICE, see pmm_saved_slot), then forgets it.
# Failures keep the saved value so restore can be retried. Returns a PMM_RC_*
# code: changed (restored), unchanged (already the saved value), skipped
# (nothing saved) or failed.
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
