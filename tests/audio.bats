#!/usr/bin/env bats
# audio module: wpctl first, pactl fallback, via the stubs.

load test_helper

setup() {
    pmm_test_setup
    write_profile battery 'volume = 35' 'mic = unmute'
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

log() { cat "$XDG_STATE_HOME/power-mode-manager/pmm.log"; }

@test "audio: apply and restore round-trip with wpctl" {
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get volume)" = 35 ]
    [ "$(stub_get mic_mute)" = no ]
    grep -qx 'volume = 20' "$(saved_file)"
    grep -qx 'mic = mute' "$(saved_file)"
    log | grep -q 'volume: 20 → 35 (verified)'
    log | grep -q 'mic: mute → unmute (verified)'

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get volume)" = 20 ]
    [ "$(stub_get mic_mute)" = yes ]
}

@test "audio: volume above 100 and an unknown mic value are errors" {
    write_profile battery 'volume = 101' 'mic = maybe'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    [ ! -e "$PMM_STUB_STATE/volume" ] || [ "$(stub_get volume)" = 20 ]
    [ ! -e "$PMM_STUB_STATE/mic_mute" ] || [ "$(stub_get mic_mute)" = yes ]
    log | grep -q "volume: invalid value '101'"
    log | grep -q "mic: invalid value 'maybe': must be mute or unmute"
}

@test "audio: falls back to pactl when wpctl has no server" {
    export PMM_STUB_WPCTL_FAIL=1
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get volume)" = 35 ]
    [ "$(stub_get mic_mute)" = no ]

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get volume)" = 20 ]
    [ "$(stub_get mic_mute)" = yes ]
}

@test "audio: no audio server is skipped, not an error" {
    export PMM_STUB_WPCTL_FAIL=1 PMM_STUB_PACTL_FAIL=1
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ ! -e "$(saved_file)" ]
    log | grep -q 'no PipeWire (wpctl) or PulseAudio (pactl) server'
}
