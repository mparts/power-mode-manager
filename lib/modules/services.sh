# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module services: service.<unit> = running|stopped via systemctl --user
# (design §8). User units only: a unit the user manager doesn't know (a system
# unit) is rejected by validate, so nothing here ever needs root.

PMM_KEYS_services=('service.*')

# Longest a start/stop may block apply (and the pmm lock). systemctl's own
# wait would be the unit's TimeoutStartSec (90 s by default); on timeout the
# job keeps running in systemd and core's verify reports the state it sees.
PMM_SERVICES_TIMEOUT=20
# Longest a read (show) may take, so a stuck user bus can't hold the lock.
PMM_SERVICES_READ_TIMEOUT=5

# The unit named by KEY (service.<unit>).
_services_unit() { printf '%s\n' "${1#service.}"; }

# _services_props UNIT PROP... -> "PROP=value" lines.
_services_props() {
    local unit="$1" args=() p
    shift
    for p in "$@"; do args+=(-p "$p"); done
    timeout "$PMM_SERVICES_READ_TIMEOUT" systemctl --user show "${args[@]}" -- "$unit" 2>/dev/null
}

# _services_prop LINES PROP -> the value of PROP in _services_props output.
_services_prop() { sed -n "s/^$2=//p" <<< "$1" | head -n 1; }

mod_services_available() {
    pmm_have systemctl || { echo "systemctl not found"; return 1; }
    timeout "$PMM_SERVICES_READ_TIMEOUT" systemctl --user show -p Version --value >/dev/null 2>&1 \
        || { echo "no systemd user manager"; return 1; }
}

mod_services_validate() {
    local unit props load
    unit="$(_services_unit "$1")"
    # A type suffix is required so service.foo and service.foo.service can't
    # name one unit twice. Only types that are safe to stop: no targets or
    # slices (stopping app.slice would kill the desktop's apps). '@' is out:
    # core reads KEY@DEVICE in saved.conf, so a template instance
    # (foo@bar.service) would be restored under the wrong key.
    if [[ ! "$unit" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*\.(service|socket|timer|path)$ ]]; then
        echo "'$unit' is not a supported unit name (needs .service, .socket, .timer or .path; letters, digits, _ . -; no template instances)"
        return 1
    fi
    case "$2" in
        running|stopped) ;;
        *) echo "must be running or stopped"; return 1 ;;
    esac
    props="$(_services_props "$unit" LoadState Type RemainAfterExit CanStart CanStop)"
    load="$(_services_prop "$props" LoadState)"
    case "$load" in
        loaded) ;;
        not-found) echo "$unit is not a user unit (systemctl --user does not know it)"; return 1 ;;
        masked)    echo "$unit is masked"; return 1 ;;
        '')        echo "systemctl --user gave no answer for $unit"; return 1 ;;
        *)         echo "$unit cannot be used: systemctl --user reports LoadState=$load"; return 1 ;;
    esac
    if [[ "$(_services_prop "$props" CanStart)" != yes || "$(_services_prop "$props" CanStop)" != yes ]]; then
        echo "$unit refuses a manual start or stop"
        return 1
    fi
    # A oneshot unit without RemainAfterExit is inactive again as soon as it
    # has run, so 'running' could never verify.
    if [[ "$2" == running && "$(_services_prop "$props" Type)" == oneshot \
          && "$(_services_prop "$props" RemainAfterExit)" != yes ]]; then
        echo "$unit is a oneshot unit and can't stay running"
        return 1
    fi
    printf '%s\n' "$2"
}

# running while active; starting while it is still coming up and restarting
# while it waits to restart after a crash. Neither of those equals running or
# stopped, so verify doesn't pass early and a stop still runs.
mod_services_get() {
    local props state sub
    props="$(_services_props "$(_services_unit "$1")" ActiveState SubState)"
    state="$(_services_prop "$props" ActiveState)"
    sub="$(_services_prop "$props" SubState)"
    [[ -n "$state" ]] || return 1
    case "$state" in
        activating) [[ "$sub" == auto-restart* ]] && echo restarting || echo starting ;;
        active|reloading|refreshing) echo running ;;
        *) echo stopped ;;
    esac
}

mod_services_set() {
    local unit verb
    unit="$(_services_unit "$1")"
    case "$2" in
        running) verb=start ;;
        stopped) verb=stop ;;
        *)       return 1 ;;
    esac
    pmm_run services timeout "$PMM_SERVICES_TIMEOUT" systemctl --user "$verb" -- "$unit"
}
