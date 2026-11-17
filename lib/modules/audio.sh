# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module audio (opt-in): output volume 0-100 % and mic mute on the default
# sink/source (design §8). Prefers wpctl (PipeWire); falls back to pactl
# (PulseAudio, or pipewire-pulse). Never boosts above 100 %.
# Values are VALUE@NODE_NAME (e.g. 35@alsa_output.pci-0000_65_00.6.analog-stereo),
# like display's RATE@OUTPUT, so restore goes back to the device the value
# came from even if the default device changed in between. A plain VALUE
# (saved before names were added) means the default device.

PMM_KEYS_audio=(volume mic)

# Both tools translate their output (pactl prints "Stumm: ja" in German);
# run them in the C locale so the parsers below see English.
_audio_wpctl() { LC_ALL=C wpctl "$@"; }
_audio_pactl() { LC_ALL=C pactl "$@"; }

# Prints the backend to use: wpctl or pactl; 1 (with a reason) if neither.
# Probes the server, not a device, so a missing sink doesn't hide the mic
# (and vice versa); quietly and in a fixed order, so every call picks the
# same one.
_audio_backend() {
    if pmm_have wpctl && _audio_wpctl status >/dev/null 2>&1; then
        echo wpctl
    elif pmm_have pactl && _audio_pactl info >/dev/null 2>&1; then
        echo pactl
    else
        echo "no PipeWire (wpctl) or PulseAudio (pactl) server"
        return 1
    fi
}

mod_audio_available() {
    local msg
    msg="$(_audio_backend)" || { printf '%s\n' "$msg"; return 1; }
}

# _audio_kind KEY -> sink or source
_audio_kind() { [[ "$1" == volume ]] && echo sink || echo source; }

# _audio_default_name BACKEND KIND -> node name of the default sink/source.
# Quiet: a missing device is reported by the caller, not as a tool error.
# pactl reads it from `pactl info`, which older PulseAudio (< 15, no
# get-default-sink) also prints.
_audio_default_name() {
    local out line label
    if [[ "$1" == wpctl ]]; then
        [[ "$2" == sink ]] && label=@DEFAULT_AUDIO_SINK@ || label=@DEFAULT_AUDIO_SOURCE@
        out="$(_audio_wpctl inspect "$label" 2>/dev/null)" || return 1
        _audio_inspect_name <<< "$out"
        return
    fi
    [[ "$2" == sink ]] && label="Default Sink: " || label="Default Source: "
    out="$(_audio_pactl info 2>/dev/null)" || return 1
    while IFS= read -r line; do
        [[ "$line" == "$label"?* ]] && { printf '%s\n' "${line#"$label"}"; return 0; }
    done <<< "$out"
    return 1
}

# Reads `wpctl inspect` output on stdin, prints node.name.
_audio_inspect_name() {
    local line
    while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]*]*node\.name\ =\ \"(.*)\"$ ]] && { printf '%s\n' "${BASH_REMATCH[1]}"; return 0; }
    done
    return 1
}

# _audio_wpctl_id KIND NAME -> wpctl's numeric id of that node. wpctl 0.4
# takes ids only, and they change across restarts, so look the name up:
# the default device first (the usual case), then every sink/source that
# `wpctl status` lists in its Audio section.
_audio_wpctl_id() {
    local kind="$1" name="$2" def out line id ids=() section=""
    [[ "$kind" == sink ]] && def=@DEFAULT_AUDIO_SINK@ || def=@DEFAULT_AUDIO_SOURCE@
    out="$(_audio_wpctl inspect "$def" 2>/dev/null)" &&
        [[ "$(_audio_inspect_name <<< "$out")" == "$name" && "$out" =~ ^id\ ([0-9]+), ]] &&
        { printf '%s\n' "${BASH_REMATCH[1]}"; return 0; }
    out="$(_audio_wpctl status 2>/dev/null)" || return 1
    while IFS= read -r line; do
        case "$line" in
            Audio*) section=audio; continue ;;
            [A-Za-z]*) section=""; continue ;;
        esac
        [[ -n "$section" ]] || continue
        if [[ "$line" =~ ─\ (.*):$ ]]; then
            section=audio
            [[ "${BASH_REMATCH[1]}" == Sinks && "$kind" == sink ]] && section=list
            [[ "${BASH_REMATCH[1]}" == Sources && "$kind" == source ]] && section=list
            continue
        fi
        [[ "$section" == list && "$line" =~ ^[^0-9]*\ ([0-9]+)\.\  ]] && ids+=("${BASH_REMATCH[1]}")
    done <<< "$out"
    for id in "${ids[@]}"; do
        out="$(_audio_wpctl inspect "$id" 2>/dev/null)" || continue
        [[ "$(_audio_inspect_name <<< "$out")" == "$name" ]] && { printf '%s\n' "$id"; return 0; }
    done
    return 1
}

# _audio_dev BACKEND KIND NAME -> the device argument for that backend: a
# wpctl id or a pactl name; the default device when NAME is empty.
_audio_dev() {
    local be="$1" kind="$2" name="$3"
    if [[ -z "$name" ]]; then
        case "$be:$kind" in
            wpctl:sink)   echo @DEFAULT_AUDIO_SINK@ ;;
            wpctl:source) echo @DEFAULT_AUDIO_SOURCE@ ;;
            pactl:sink)   echo @DEFAULT_SINK@ ;;
            pactl:source) echo @DEFAULT_SOURCE@ ;;
        esac
    elif [[ "$be" == wpctl ]]; then
        _audio_wpctl_id "$kind" "$name"
    else
        printf '%s\n' "$name"
    fi
}

# key_available KEY -> 0 if the key's default device (sink for volume, source
# for mic) exists, else 1 with a reason, so core skips just that key.
mod_audio_key_available() {
    local be kind name
    kind="$(_audio_kind "$1")"
    be="$(_audio_backend)" || { printf '%s\n' "$be"; return 1; }
    name="$(_audio_default_name "$be" "$kind")" || name=""
    [[ -n "$name" ]] || { echo "no default $kind"; return 1; }
}

# validate volume N -> prints N@SINK; validate mic mute|unmute -> VALUE@SOURCE
# (the current default device). Only the value is checked, not the device.
mod_audio_validate() {
    local val="$2" be kind name
    case "$1" in
        volume)
            [[ "$val" =~ ^[0-9]{1,3}$ ]] || { echo "must be a whole number 0-100"; return 1; }
            val=$((10#$val))
            (( val <= 100 )) || { echo "must be 0-100 (no boost above 100 %)"; return 1; } ;;
        mic)
            case "$val" in
                mute|unmute) ;;
                *) echo "must be mute or unmute"; return 1 ;;
            esac ;;
        *) return 1 ;;
    esac
    # Without a default device the plain value is returned; key_available
    # (run next) then skips the key.
    kind="$(_audio_kind "$1")"
    be="$(_audio_backend)" || { printf '%s\n' "$be"; return 1; }
    name="$(_audio_default_name "$be" "$kind")" || name=""
    if [[ -n "$name" ]]; then
        printf '%s@%s\n' "$val" "$name"
    else
        printf '%s\n' "$val"
    fi
}

# get KEY [VALUE@NAME]: the hint names the device (apply/restore); without
# one, the default device (status). A plain hint (old saved value) reads the
# default device and prints a plain value, so it compares equal.
mod_audio_get() {
    local hint="${2:-}" be kind name="" named=1 dev out val
    be="$(_audio_backend)" || return 1
    kind="$(_audio_kind "$1")"
    if [[ "$hint" == *@* ]]; then
        name="${hint#*@}"
    elif [[ -z "$hint" ]]; then
        name="$(_audio_default_name "$be" "$kind")" || return 1
    else
        named=0
    fi
    dev="$(_audio_dev "$be" "$kind" "$name")" || return 1
    case "$1:$be" in
        volume:wpctl)
            # "Volume: 0.20" or "Volume: 1.00 [MUTED]" -> 20 / 100. wpctl
            # always prints two decimals with a dot; parsed in bash because
            # awk would read the dot by the user's locale.
            out="$(pmm_run audio _audio_wpctl get-volume "$dev")" || return 1
            [[ "$out" =~ ^Volume:\ ([0-9]+)\.([0-9]{2}) ]] || return 1
            val=$(( 10#${BASH_REMATCH[1]} * 100 + 10#${BASH_REMATCH[2]} )) ;;
        volume:pactl)
            # "Volume: front-left: 13104 /  20% / -41.94 dB, ..." -> first N%
            out="$(pmm_run audio _audio_pactl get-sink-volume "$dev")" || return 1
            [[ "$out" =~ ([0-9]+)% ]] || return 1
            val="${BASH_REMATCH[1]}" ;;
        mic:wpctl)
            out="$(pmm_run audio _audio_wpctl get-volume "$dev")" || return 1
            [[ "$out" == Volume:* ]] || return 1
            [[ "$out" == *"[MUTED]"* ]] && val=mute || val=unmute ;;
        mic:pactl)
            out="$(pmm_run audio _audio_pactl get-source-mute "$dev")" || return 1
            case "$out" in
                "Mute: yes"*) val=mute ;;
                "Mute: no"*)  val=unmute ;;
                *) return 1 ;;
            esac ;;
        *) return 1 ;;
    esac
    if (( named )); then
        printf '%s@%s\n' "$val" "$name"
    else
        printf '%s\n' "$val"
    fi
}

# set KEY VALUE[@NAME]: writes to the named device, never to another one.
mod_audio_set() {
    local val="${2%%@*}" name="" be kind dev flag=0
    [[ "$2" == *@* ]] && name="${2#*@}"
    be="$(_audio_backend)" || return 1
    kind="$(_audio_kind "$1")"
    dev="$(_audio_dev "$be" "$kind" "$name")" || {
        pmm_log ERROR audio "$1: $kind '$name' not found"
        return 1
    }
    [[ "$1" == mic && "$val" == mute ]] && flag=1
    case "$1:$be" in
        volume:wpctl) pmm_run audio _audio_wpctl set-volume "$dev" "$val%" ;;
        volume:pactl) pmm_run audio _audio_pactl set-sink-volume "$dev" "$val%" ;;
        mic:wpctl)    pmm_run audio _audio_wpctl set-mute "$dev" "$flag" ;;
        mic:pactl)    pmm_run audio _audio_pactl set-source-mute "$dev" "$flag" ;;
        *) return 1 ;;
    esac
}
