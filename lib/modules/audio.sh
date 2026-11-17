# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module audio (opt-in): output volume 0-100 % and mic mute on the default
# sink/source (design §8). Prefers wpctl (PipeWire); falls back to pactl
# (PulseAudio, or pipewire-pulse). Never boosts above 100 %.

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

mod_audio_validate() {
    local val="$2"
    case "$1" in
        volume)
            [[ "$val" =~ ^[0-9]{1,3}$ ]] || { echo "must be a whole number 0-100"; return 1; }
            val=$((10#$val))
            (( val <= 100 )) || { echo "must be 0-100 (no boost above 100 %)"; return 1; }
            printf '%s\n' "$val" ;;
        mic)
            case "$val" in
                mute|unmute) printf '%s\n' "$val" ;;
                *) echo "must be mute or unmute"; return 1 ;;
            esac ;;
        *) return 1 ;;
    esac
}

mod_audio_get() {
    local be out
    be="$(_audio_backend)" || return 1
    case "$1:$be" in
        volume:wpctl)
            # "Volume: 0.20" or "Volume: 1.00 [MUTED]" -> 20 / 100. wpctl
            # always prints two decimals with a dot; parsed in bash because
            # awk would read the dot by the user's locale.
            out="$(pmm_run audio _audio_wpctl get-volume @DEFAULT_AUDIO_SINK@)" || return 1
            [[ "$out" =~ ^Volume:\ ([0-9]+)\.([0-9]{2}) ]] || return 1
            printf '%s\n' $(( 10#${BASH_REMATCH[1]} * 100 + 10#${BASH_REMATCH[2]} )) ;;
        volume:pactl)
            # "Volume: front-left: 13104 /  20% / -41.94 dB, ..." -> first N%
            out="$(pmm_run audio _audio_pactl get-sink-volume @DEFAULT_SINK@)" || return 1
            [[ "$out" =~ ([0-9]+)% ]] || return 1
            printf '%s\n' "${BASH_REMATCH[1]}" ;;
        mic:wpctl)
            out="$(pmm_run audio _audio_wpctl get-volume @DEFAULT_AUDIO_SOURCE@)" || return 1
            [[ "$out" == Volume:* ]] || return 1
            [[ "$out" == *"[MUTED]"* ]] && echo mute || echo unmute ;;
        mic:pactl)
            out="$(pmm_run audio _audio_pactl get-source-mute @DEFAULT_SOURCE@)" || return 1
            case "$out" in
                "Mute: yes"*) echo mute ;;
                "Mute: no"*)  echo unmute ;;
                *) return 1 ;;
            esac ;;
        *) return 1 ;;
    esac
}

mod_audio_set() {
    local be flag=0
    be="$(_audio_backend)" || return 1
    [[ "$1" == mic && "$2" == mute ]] && flag=1
    case "$1:$be" in
        volume:wpctl) pmm_run audio _audio_wpctl set-volume @DEFAULT_AUDIO_SINK@ "$2%" ;;
        volume:pactl) pmm_run audio _audio_pactl set-sink-volume @DEFAULT_SINK@ "$2%" ;;
        mic:wpctl)    pmm_run audio _audio_wpctl set-mute @DEFAULT_AUDIO_SOURCE@ "$flag" ;;
        mic:pactl)    pmm_run audio _audio_pactl set-source-mute @DEFAULT_SOURCE@ "$flag" ;;
        *) return 1 ;;
    esac
}
