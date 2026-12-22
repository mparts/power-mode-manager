# shellcheck shell=bash
# Shared state for the wpctl and pactl stubs, under $PMM_STUB_STATE:
#   default_sink   sink_a or sink_b (default sink_a)
#   volume.NAME    0-100 per sink (default 20)
#   mic_mute.NAME  yes/no per source (default yes)
#   sink_mute.NAME yes/no per sink (default no)
# Nodes (wpctl id → name): 61 sink_a, 98 sink_b, 62 source_a (the only
# source, always the default).
# PMM_STUB_NO_SOURCE=1: there is no source (no mic, or mic disabled).
st="${PMM_STUB_STATE:?}"
# shellcheck disable=SC2034  # used by the stubs that source this
declare -A id_name=([61]=sink_a [98]=sink_b [62]=source_a)
# shellcheck disable=SC2034
declare -A name_id=([sink_a]=61 [sink_b]=98 [source_a]=62)
default_sink() { cat "$st/default_sink" 2>/dev/null || echo sink_a; }
is_sink() { [[ "$1" == sink_a || "$1" == sink_b ]]; }
vol_get() { cat "$st/volume.$1" 2>/dev/null || echo 20; }
vol_set() { echo "$2" > "$st/volume.$1"; }
mute_get() {
    if is_sink "$1"; then cat "$st/sink_mute.$1" 2>/dev/null || echo no
    else cat "$st/mic_mute.$1" 2>/dev/null || echo yes; fi
}
mute_set() { if is_sink "$1"; then echo "$2" > "$st/sink_mute.$1"; else echo "$2" > "$st/mic_mute.$1"; fi; }
no_source() { [[ "${PMM_STUB_NO_SOURCE:-0}" == 1 ]]; }
