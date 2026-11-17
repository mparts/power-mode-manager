# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_*/PMM_OPTS_* are read by core
# Module display: refresh rate of one output via xrandr (design §8).
# Values are RATE@OUTPUT with RATE exactly as xrandr prints it, e.g. 165.00@DP-2.
# Option `display` (internal, primary or an output name) picks the output.

PMM_KEYS_display=(refresh_rate)
PMM_OPTS_display=(display)

# Prints one tab-separated record per output:
# name, connected (1/0), primary (1/0), connector type, current mode,
# current rate, rates offered by the current mode (space-separated).
# Missing fields are "-".
_display_records() {
    pmm_run display xrandr --query --prop | awk '
        function flush() {
            if (name != "")
                printf "%s\t%d\t%d\t%s\t%s\t%s\t%s\n", name, conn, prim,
                    (type == "" ? "-" : type), (mode == "" ? "-" : mode),
                    (cur == "" ? "-" : cur), (rates == "" ? "-" : rates)
        }
        /^[^ \t]/ {
            if ($2 == "connected" || $2 == "disconnected") {
                flush()
                name = $1; conn = ($2 == "connected"); prim = ($3 == "primary")
                type = ""; mode = ""; cur = ""; rates = ""
            }
            next
        }
        /^\tConnectorType:/ { type = $2; next }
        /^   [^ ]/ && /\*/ {
            mode = $1
            for (i = 2; i <= NF; i++) {
                t = $i; star = (t ~ /\*/); gsub(/[*+]/, "", t)
                if (t !~ /^[0-9]+(\.[0-9]+)?$/) continue
                rates = rates (rates == "" ? "" : " ") t
                if (star) cur = t
            }
        }
        END { flush() }'
}

# _display_resolve SELECTOR RECORDS -> prints the output name, or a reason
# on stdout and returns 1. Only connected outputs ever count.
_display_resolve() {
    local sel="$1" records="$2" name conn prim type rest
    case "$sel" in
        internal)
            while IFS=$'\t' read -r name conn prim type rest; do
                [[ "$conn" == 1 && "$type" == Panel ]] && { printf '%s\n' "$name"; return 0; }
            done <<< "$records"
            while IFS=$'\t' read -r name conn rest; do
                [[ "$conn" == 1 && "$name" =~ ^(eDP|LVDS) ]] && { printf '%s\n' "$name"; return 0; }
            done <<< "$records"
            echo "no internal display connected" ;;
        primary)
            while IFS=$'\t' read -r name conn prim rest; do
                [[ "$conn" == 1 && "$prim" == 1 ]] && { printf '%s\n' "$name"; return 0; }
            done <<< "$records"
            echo "no primary display connected" ;;
        *)
            while IFS=$'\t' read -r name conn rest; do
                [[ "$name" == "$sel" && "$conn" == 1 ]] && { printf '%s\n' "$name"; return 0; }
            done <<< "$records"
            echo "not connected" ;;
    esac
    return 1
}

# _display_record OUTPUT RECORDS -> sets _D_MODE, _D_CUR, _D_RATES for an
# active output; prints a reason and returns 1 otherwise.
_display_record() {
    local out="$1" records="$2" name conn prim type mode cur rates
    while IFS=$'\t' read -r name conn prim type mode cur rates; do
        [[ "$name" == "$out" ]] || continue
        [[ "$conn" == 1 ]] || { echo "display '$out' is not connected"; return 1; }
        [[ "$mode" != - && "$cur" != - ]] || { echo "display '$out' is off"; return 1; }
        _D_MODE="$mode" _D_CUR="$cur" _D_RATES="$rates"
        return 0
    done <<< "$records"
    echo "display '$out' not found"
    return 1
}

# Output the profile points at (option `display`, default internal).
# A failure message names the display, since it's read under another key.
_display_target() {
    local sel="${PMM_PROFILE[display]:-internal}" out
    out="$(_display_resolve "$sel" "$1")" && { printf '%s\n' "$out"; return 0; }
    case "$sel" in
        internal|primary) printf '%s\n' "$out" ;;
        *) printf "display '%s' %s\n" "$sel" "$out" ;;
    esac
    return 1
}

mod_display_available() {
    pmm_have xrandr || { echo "xrandr not found"; return 1; }
    xrandr --query >/dev/null 2>&1 || { echo "xrandr cannot reach the X display"; return 1; }
}

# validate display SELECTOR -> prints the output it resolves to.
# validate refresh_rate VALUE -> prints RATE@OUTPUT.
mod_display_validate() {
    local key="$1" val="$2" records out rate
    records="$(_display_records)" || { echo "xrandr query failed"; return 1; }
    if [[ "$key" == display ]]; then
        _display_resolve "$val" "$records"
        return
    fi
    out="$(_display_target "$records")" || { printf '%s\n' "$out"; return 1; }
    _display_record "$out" "$records" || return 1
    case "$val" in
        min) rate="$(tr ' ' '\n' <<< "$_D_RATES" | sort -g | head -n1)" ;;
        max) rate="$(tr ' ' '\n' <<< "$_D_RATES" | sort -g | tail -n1)" ;;
        *)
            if [[ ! "$val" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
                echo "must be a rate in Hz, min or max"
                return 1
            fi
            # Closest offered rate, and only if within 1 Hz.
            rate="$(tr ' ' '\n' <<< "$_D_RATES" | awk -v n="$val" '
                { d = $1 - n; if (d < 0) d = -d; if (best == "" || d < bd) { best = $1; bd = d } }
                END { if (best != "" && bd <= 1) print best }')"
            if [[ -z "$rate" ]]; then
                echo "$out mode $_D_MODE offers $_D_RATES Hz"
                return 1
            fi ;;
    esac
    printf '%s@%s\n' "$rate" "$out"
}

# get refresh_rate [RATE@OUTPUT]: the hint names the output (apply/restore);
# without one, the profile's display is used (status).
mod_display_get() {
    local hint="${2:-}" records out
    records="$(_display_records)" || return 1
    if [[ "$hint" == *@* ]]; then
        out="${hint#*@}"
    else
        out="$(_display_target "$records")" || return 1
    fi
    _display_record "$out" "$records" >/dev/null || return 1
    printf '%s@%s\n' "$_D_CUR" "$out"
}

mod_display_set() {
    local val="$2" rate out records r
    rate="${val%@*}" out="${val#*@}"
    records="$(_display_records)" || return 1
    _display_record "$out" "$records" >/dev/null || return 1
    for r in $_D_RATES; do
        if [[ "$r" == "$rate" ]]; then
            pmm_run display xrandr --output "$out" --mode "$_D_MODE" --rate "$rate"
            return
        fi
    done
    pmm_log ERROR display "$out mode $_D_MODE does not offer $rate Hz"
    return 1
}
