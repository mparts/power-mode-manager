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
    [ "$(stub_get volume.sink_a)" = 35 ]
    [ "$(stub_get mic_mute.source_a)" = no ]
    grep -qx 'volume@sink_a = 20@sink_a' "$(saved_file)"
    grep -qx 'mic@source_a = mute@source_a' "$(saved_file)"
    log | grep -q 'volume: 20@sink_a → 35@sink_a (verified)'
    log | grep -q 'mic: mute@source_a → unmute@source_a (verified)'

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 20 ]
    [ "$(stub_get mic_mute.source_a)" = yes ]
}

@test "audio: volume above 100 and an unknown mic value are errors" {
    write_profile battery 'volume = 101' 'mic = maybe'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    [ ! -e "$PMM_STUB_STATE/volume.sink_a" ]
    [ ! -e "$PMM_STUB_STATE/mic_mute.source_a" ]
    log | grep -q "volume: invalid value '101'"
    log | grep -q "mic: invalid value 'maybe': must be mute or unmute"
}

@test "audio: falls back to pactl when wpctl has no server" {
    export PMM_STUB_WPCTL_FAIL=1
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 35 ]
    [ "$(stub_get mic_mute.source_a)" = no ]

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 20 ]
    [ "$(stub_get mic_mute.source_a)" = yes ]
}

# A default-device change (a Bluetooth headset, say) between apply and
# restore must not send the old value to the new device.
restore_after_default_change() {
    write_profile battery 'volume = 35'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 35 ]
    stub_set default_sink sink_b
    stub_set volume.sink_b 60

    run pmm status
    [ "$status" -eq 0 ]
    [[ "$output" != *drifted* ]]

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 20 ]
    [ "$(stub_get volume.sink_b)" = 60 ]
    [ ! -s "$(saved_file)" ] || ! grep -q '^volume' "$(saved_file)"
}

@test "audio: restore goes to the original sink after the default changes (wpctl)" {
    restore_after_default_change
}

@test "audio: restore goes to the original sink after the default changes (pactl)" {
    export PMM_STUB_WPCTL_FAIL=1
    restore_after_default_change
}

# Each sink keeps its own original, also when a second apply after a default
# change hits another sink.
@test "audio: apply on two sinks, restore puts both back" {
    write_profile battery 'volume = 35'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    stub_set default_sink sink_b
    stub_set volume.sink_b 60
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 35 ]
    [ "$(stub_get volume.sink_b)" = 35 ]
    grep -qx 'volume@sink_a = 20@sink_a' "$(saved_file)"
    grep -qx 'volume@sink_b = 60@sink_b' "$(saved_file)"

    run pmm status
    [[ "$output" == *"20@sink_a 60@sink_b"* ]]

    # One device back first: its applied value goes with it (no false drift).
    run pmm restore volume@sink_b
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_b)" = 60 ]
    run pmm status
    [[ "$output" != *drifted* ]]

    run pmm restore
    [ "$status" -eq 0 ]
    [ "${lines[-1]}" = "restore: 1 restored, 0 unchanged, 0 failed" ]
    [ "$(stub_get volume.sink_a)" = 20 ]
    [ "$(stub_get volume.sink_b)" = 60 ]
    [ ! -s "$(saved_file)" ]
    run grep -q '^volume' "$(applied_file)"
    [ "$status" -eq 1 ]
}

@test "audio: restore to a sink that is gone fails and keeps the saved value" {
    write_profile battery 'volume = 35'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    sed -i 's/^volume@sink_a = .*/volume@sink_gone = 20@sink_gone/' "$(saved_file)"

    run pmm restore
    [ "$status" -eq 1 ]
    grep -qx 'volume@sink_gone = 20@sink_gone' "$(saved_file)"
    log | grep -q "volume: sink 'sink_gone' not found"
    [ "$(stub_get volume.sink_a)" = 35 ]
}

@test "audio: a plain saved value (no device) restores to the default" {
    write_profile battery 'volume = 35'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    sed -i 's/^volume@sink_a = .*/volume = 20/' "$(saved_file)"

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 20 ]
}

# No mic skips just mic, volume still applies, and a bad value is still
# reported, not hidden by the skip.
no_source_skips_mic() {
    export PMM_STUB_NO_SOURCE=1
    run pmm apply --dry-run --profile battery
    [ "$status" -eq 0 ]
    [[ "$output" == *"mic: skipped (no default source)"* ]]

    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get volume.sink_a)" = 35 ]
    log | grep -q 'mic: skipped, no default source'
    run grep -q '^mic' "$(saved_file)"
    [ "$status" -eq 1 ]

    write_profile battery 'mic = maybe'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    log | grep -q "mic: invalid value 'maybe'"
}

@test "audio: no default source skips mic, volume still applies (wpctl)" {
    no_source_skips_mic
}

@test "audio: no default source skips mic, volume still applies (pactl)" {
    export PMM_STUB_WPCTL_FAIL=1
    no_source_skips_mic
}

@test "audio: no audio server is skipped, not an error" {
    export PMM_STUB_WPCTL_FAIL=1 PMM_STUB_PACTL_FAIL=1
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ ! -e "$(saved_file)" ]
    log | grep -q 'no PipeWire (wpctl) or PulseAudio (pactl) server'
}
