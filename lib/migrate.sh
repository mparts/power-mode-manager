# shellcheck shell=bash
# Migration of v1 configs (design §12): turns ~/.config/{plugged,battery}_mode.conf
# into ac.conf, battery.conf and pmm.conf. Sourced by install.sh.
# The old files are read by matching KEY=value lines, never sourced or eval'd.

# Old keys that map to something; every other KEY= is listed as dropped.
_PMM_MIGRATE_MAPPED='^(POWER_PROFILE|REFRESH_RATE|BLUETOOTH_ON|BLUETOOTH_OFF|KBD_BACKLIGHT_LEVEL|SERVICES_TO_STOP|SERVICES_TO_START|SCREEN_BRIGHTNESS|SINK_VOLUME|MIC_MUTE|SOUND|NOTIFY_[A-Z0-9_]*)$'

# _pmm_v1_get FILE KEY -> the value of the last KEY= line, unquoted, without an
# inline comment. A leading $HOME or ${HOME} is expanded (v1 files used it);
# nothing else is. Prints nothing (status 1) when KEY isn't set.
_pmm_v1_get() {
    local line val
    line=$(grep -E "^[[:space:]]*$2=" "$1" | tail -n 1)
    [[ -n "$line" ]] || return 1
    val="${line#*=}"
    case "$val" in
        \"*) val="${val#\"}"; val="${val%%\"*}" ;;
        \'*) val="${val#\'}"; val="${val%%\'*}" ;;
        *)   val="${val%%[[:space:]#]*}" ;;
    esac
    # shellcheck disable=SC2016  # matches a literal $HOME in the v1 text
    case "$val" in
        '$HOME'*)   val="$HOME${val#'$HOME'}" ;;
        '${HOME}'*) val="$HOME${val#'${HOME}'}" ;;
    esac
    printf '%s\n' "$val"
}

# _pmm_v1_array FILE KEY -> the words of KEY=( ... ), one per line, quotes
# removed. The array may span several lines.
_pmm_v1_array() {
    awk -v key="$2" '
        !open && $0 ~ "^[[:space:]]*" key "=\\(" { open = 1; sub("^[[:space:]]*" key "=\\(", ""); body = "" }
        open {
            line = $0; sub(/#.*/, "", line)
            if (index(line, ")")) { body = body " " substr(line, 1, index(line, ")") - 1); open = 0; last = body }
            else body = body " " line
        }
        END { n = split(last, w, /[[:space:]]+/); for (i = 1; i <= n; i++) { gsub(/["\047]/, "", w[i]); if (w[i] != "") print w[i] } }
    ' "$1"
}

# _pmm_v1_dropped FILE -> old keys with no new equivalent, space separated.
_pmm_v1_dropped() {
    local k keys=()
    while read -r k; do
        [[ "$k" =~ $_PMM_MIGRATE_MAPPED ]] || keys+=("$k")
    done < <(sed -nE 's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=.*/\1/p' "$1" | awk '!seen[$0]++')
    printf '%s\n' "${keys[*]}"
}

# _pmm_set_line FILE KEY VALUE ACTIVE: rewrites the template line for KEY
# ("key = v  # hint" or "# key = v  # hint") to VALUE, active (1) or commented
# out (0), keeping the hint at its column.
_pmm_set_line() {
    local tmp="$1.tmp"
    # Values go in through ENVIRON: awk -v would interpret backslashes.
    PMM_MIG_VAL="$3" awk -v key="$2" -v active="$4" '
        BEGIN { val = ENVIRON["PMM_MIG_VAL"] }
        {
            rest = $0; sub(/^# /, "", rest)
            if (index(rest, key " = ") == 1) {
                hint = ""; col = 0
                if (match(rest, /[ \t]+#/)) { hint = substr(rest, RSTART + RLENGTH - 1); col = length($0) - length(hint) }
                body = (active ? "" : "# ") key " = " val
                if (hint != "") { if (length(body) >= col) col = length(body) + 1; printf "%-" col "s%s\n", body, hint }
                else print body
                next
            }
            print
        }
    ' "$1" > "$tmp" && mv "$tmp" "$1"
}

# _pmm_migrate_profile OLD TEMPLATE OUT: writes OUT from TEMPLATE with OLD's values.
_pmm_migrate_profile() {
    local old="$1" out="$3" v on off svc lines=()
    cp "$2" "$out" || return 1

    # Mapped keys missing from OLD are commented out: v1 didn't touch them either.
    if v=$(_pmm_v1_get "$old" POWER_PROFILE) && [[ -n "$v" ]]; then _pmm_set_line "$out" power_profile "$v" 1 || return 1
    else _pmm_set_line "$out" power_profile "$(_pmm_tpl_value "$out" power_profile)" 0 || return 1; fi
    if v=$(_pmm_v1_get "$old" REFRESH_RATE) && [[ -n "$v" ]]; then _pmm_set_line "$out" refresh_rate "$v" 1 || return 1
    else _pmm_set_line "$out" refresh_rate "$(_pmm_tpl_value "$out" refresh_rate)" 0 || return 1; fi
    if v=$(_pmm_v1_get "$old" KBD_BACKLIGHT_LEVEL) && [[ -n "$v" ]]; then _pmm_set_line "$out" kbd_backlight "$v" 1 || return 1
    else _pmm_set_line "$out" kbd_backlight "$(_pmm_tpl_value "$out" kbd_backlight)" 0 || return 1; fi

    # v1 checks BLUETOOTH_ON first.
    on=$(_pmm_v1_get "$old" BLUETOOTH_ON) || on=""
    off=$(_pmm_v1_get "$old" BLUETOOTH_OFF) || off=""
    if [[ "$on" == 1 ]]; then _pmm_set_line "$out" bluetooth on 1 || return 1
    elif [[ "$off" == 1 ]]; then _pmm_set_line "$out" bluetooth off 1 || return 1
    else _pmm_set_line "$out" bluetooth "$(_pmm_tpl_value "$out" bluetooth)" 0 || return 1; fi

    # Opt-in keys: carried over, commented out.
    if v=$(_pmm_v1_get "$old" SCREEN_BRIGHTNESS) && [[ -n "$v" ]]; then _pmm_set_line "$out" backlight "${v%\%}" 0 || return 1; fi
    if v=$(_pmm_v1_get "$old" SINK_VOLUME) && [[ -n "$v" ]]; then _pmm_set_line "$out" volume "${v%\%}" 0 || return 1; fi
    v=$(_pmm_v1_get "$old" MIC_MUTE) || v=""
    case "$v" in
        1) _pmm_set_line "$out" mic mute 0 || return 1 ;;
        0) _pmm_set_line "$out" mic unmute 0 || return 1 ;;
    esac

    # Services replace the example line; bare v1 names are .service units.
    while read -r svc; do
        [[ "$svc" == *.* ]] || svc="$svc.service"
        lines+=("service.$svc = stopped")
    done < <(_pmm_v1_array "$old" SERVICES_TO_STOP)
    while read -r svc; do
        [[ "$svc" == *.* ]] || svc="$svc.service"
        lines+=("service.$svc = running")
    done < <(_pmm_v1_array "$old" SERVICES_TO_START)
    if (( ${#lines[@]} )); then
        PMM_MIG_VAL="$(printf '%s\n' "${lines[@]}")" awk '
            BEGIN { repl = ENVIRON["PMM_MIG_VAL"] }
            /^# service\.example\.service = / { printf "%s\n", repl; next } { print }
        ' "$out" > "$out.tmp" && mv "$out.tmp" "$out" || return 1
    fi
}

# _pmm_tpl_value FILE KEY -> KEY's value in a template line (active or commented).
_pmm_tpl_value() {
    sed -nE "s/^(# )?$2 = ([^[:space:]#]+).*/\2/p" "$1" | head -n 1
}

# pmm_migrate OLD_DIR TEMPLATE_DIR TARGET_DIR
# Writes TARGET_DIR/{ac,battery,pmm}.conf from OLD_DIR/{plugged,battery}_mode.conf,
# with the shipped profiles in TEMPLATE_DIR as the base. Prints what it did and
# the dropped keys.
# Returns 0 when migrated, 1 when TARGET_DIR exists (nothing written), 2 when
# there is no v1 config to migrate (nothing written), 3 on a write error.
pmm_migrate() {
    local old_dir="$1" tpl_dir="$2" target="$3" tmp name new old sound s
    local -A map=([plugged_mode.conf]=ac.conf [battery_mode.conf]=battery.conf)

    if [[ -e "$target" ]]; then
        printf '%s exists, not migrating v1 configs\n' "$target"
        return 1
    fi
    if [[ ! -f "$old_dir/plugged_mode.conf" && ! -f "$old_dir/battery_mode.conf" ]]; then
        printf 'No v1 configs in %s\n' "$old_dir"
        return 2
    fi

    mkdir -p "$(dirname "$target")" || return 3
    tmp=$(mktemp -d "$(dirname "$target")/.pmm-migrate.XXXXXX") || return 3

    for name in plugged_mode.conf battery_mode.conf; do
        new="${map[$name]}"
        old="$old_dir/$name"
        if [[ -f "$old" ]]; then
            _pmm_migrate_profile "$old" "$tpl_dir/$new" "$tmp/$new" || { rm -rf "$tmp"; return 3; }
            printf 'Migrated %s -> %s\n' "$old" "$target/$new"
            s=$(_pmm_v1_dropped "$old")
            [[ -n "$s" ]] && printf '  dropped (no equivalent): %s\n' "$s"
        else
            cp "$tpl_dir/$new" "$tmp/$new" || { rm -rf "$tmp"; return 3; }
            printf 'No %s: %s is the shipped default\n' "$old" "$target/$new"
        fi
    done

    # pmm.conf: sound from plugged first, then battery; notify stays yes (v1 always notified).
    cp "$tpl_dir/pmm.conf" "$tmp/pmm.conf" || { rm -rf "$tmp"; return 3; }
    sound=""
    for name in plugged_mode.conf battery_mode.conf; do
        [[ -f "$old_dir/$name" ]] || continue
        s=$(_pmm_v1_get "$old_dir/$name" SOUND) || continue
        if [[ -z "$sound" ]]; then sound="$s"
        elif [[ "$s" != "$sound" ]]; then
            printf '  note: %s had SOUND=%s; pmm.conf has one sound, kept %s\n' "$name" "$s" "$sound"
        fi
    done
    # v1 played nothing without SOUND, so an unset SOUND gives an empty sound.
    _pmm_set_line "$tmp/pmm.conf" sound "$sound" 1 || { rm -rf "$tmp"; return 3; }
    printf 'Wrote %s\n' "$target/pmm.conf"

    # -T: fail rather than move into a dir that appeared meanwhile.
    if ! mv -T "$tmp" "$target" 2>/dev/null; then
        rm -rf "$tmp"
        if [[ -e "$target" ]]; then
            printf '%s appeared meanwhile, not migrating\n' "$target"
            return 1
        fi
        printf 'Could not write %s\n' "$target"
        return 3
    fi
}
