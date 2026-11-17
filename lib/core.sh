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
}

# ---------------------------------------------------------------- helpers

pmm_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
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
        line="$(pmm_trim "${line%%#*}")"
        [[ -z "$line" ]] && continue
        if [[ "$line" != *=* ]]; then
            pmm_err "$file:$n: expected 'key = value', got '$line'"
            rc=1
            continue
        fi
        key="$(pmm_trim "${line%%=*}")"
        val="$(pmm_trim "${line#*=}")"
        if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_.@-]*$ ]]; then
            pmm_err "$file:$n: invalid key '$key'"
            rc=1
            continue
        fi
        _pmm_out["$key"]="$val"
    done < "$file"
    return "$rc"
}

# Global options with their defaults (design §7).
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
    printf -v line '%(%Y-%m-%d %H:%M:%S)T %-5s %-8s %s' -1 "$level" "$module" "$*"
    mkdir -p "$PMM_STATE_DIR" && printf '%s\n' "$line" >> "$PMM_LOG_FILE"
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
        k="$(pmm_trim "${line%%=*}")"
        [[ "$line" == *=* && "$k" == "$key" ]] || printf '%s\n' "$line"
    done < "$file" > "$tmp"
    mv -f "$tmp" "$file"
}

# pmm_state_set FILE KEY VALUE -> replaces any previous value.
pmm_state_set() {
    local file="$1" key="$2" val="$3"
    mkdir -p "${file%/*}" || return 1
    pmm_state_unset "$file" "$key" || return 1
    printf '%s = %s\n' "$key" "$val" >> "$file"
}

# pmm_save_original KEY VALUE -> first write wins, until restore unsets it.
pmm_save_original() {
    local key="$1" val="$2"
    pmm_state_get "$PMM_SAVED_FILE" "$key" >/dev/null && return 0
    pmm_state_set "$PMM_SAVED_FILE" "$key" "$val"
}
