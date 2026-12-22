#!/usr/bin/env bats
# The login profile: applied once by its own autostart entry.

load test_helper

setup() {
    pmm_test_setup
    export PMM_LOGIN_WAIT=2
    write_profile login 'sound = mute' 'mic = unmute'
}

login_round_trip() {
    run pmm apply --profile login
    [ "$status" -eq 0 ]
    [ "$(stub_get sink_mute.sink_a)" = yes ]
    [ "$(stub_get mic_mute.source_a)" = no ]
    [ ! -e "$PMM_STUB_STATE/volume.sink_a" ]
    [ ! -e "$PMM_STUB_STATE/notify-send.calls" ]
    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get sink_mute.sink_a)" = no ]
    [ "$(stub_get mic_mute.source_a)" = yes ]
}

@test "login: mutes and restores with wpctl, no notification, volume untouched" {
    login_round_trip
}

@test "login: mutes and restores with pactl" {
    export PMM_STUB_WPCTL_FAIL=1
    login_round_trip
}

@test "login: a missing or empty login.conf changes nothing (exit 0)" {
    write_profile login '# nothing'
    run pmm apply --profile login
    [ "$status" -eq 0 ]
    rm "$XDG_CONFIG_HOME/power-mode-manager/login.conf"
    run pmm apply --profile login
    [ "$status" -eq 0 ]
    [ ! -e "$(saved_file)" ]
}

@test "login: waits for the real output, not the placeholder" {
    write_profile login 'sound = mute'
    PMM_STUB_AUDIO_LATE=2 PMM_LOGIN_WAIT=5 run pmm apply --profile login
    [ "$status" -eq 0 ]
    [ "$(stub_get sink_mute.sink_a)" = yes ]
    run grep -q auto_null "$(saved_file)"
    [ "$status" -eq 1 ]
}

@test "login: a device that never appears is skipped, the rest applies" {
    PMM_STUB_NO_SOURCE=1 PMM_LOGIN_WAIT=1 run pmm apply --profile login
    [ "$status" -eq 0 ]
    [ "$(stub_get sink_mute.sink_a)" = yes ]
    grep -q 'mic still not available after 1 s' "$(log_file)"
}

@test "login: a run between two battery applies doesn't change the remembered AC level" {
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 5'
    pmm apply --profile battery
    pmm apply --profile login
    stub_set backlight 20
    pmm apply --profile battery
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 31 ]
}

@test "login: config check reports a bad login.conf" {
    write_profile ac 'mic = mute'
    write_profile battery 'mic = mute'
    write_profile login 'sound = off'
    run pmm config check
    [ "$status" -eq 2 ]
    [[ "$output" == *"sound: invalid value 'off' (must be mute or unmute)"* ]]
}

@test "login: install adds both autostart entries, uninstall removes them" {
    bash "$PMM_REPO/install.sh" <<< y
    grep -qx "Exec=$HOME/.local/bin/pmm apply --profile login" "$XDG_CONFIG_HOME/autostart/pmm-login.desktop"
    grep -qx "Exec=$HOME/.local/bin/pmm daemon" "$XDG_CONFIG_HOME/autostart/pmm.desktop"
    bash "$PMM_REPO/uninstall.sh" <<< y
    [ -z "$(ls "$XDG_CONFIG_HOME/autostart")" ]
}

@test "login: a login.conf with a bad line is logged" {
    write_profile login 'sound = mute' 'mic mute'
    run pmm apply --profile login
    [ "$status" -eq 2 ]
    [ ! -e "$PMM_STUB_STATE/sink_mute.sink_a" ]
    grep -q 'ERROR core .*login.conf has invalid lines' "$(log_file)"
}
