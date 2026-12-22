#!/usr/bin/env bats
# pmm config check: reports every config problem, changes nothing.

load test_helper

setup() {
    pmm_test_setup
    install_profiles
    stub_set power_profile balanced
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

@test "config check: the shipped profiles are clean (exit 0)" {
    run pmm config check
    [ "$status" -eq 0 ]
    [[ "$output" == *"pmm.conf: ok"* ]]
    [[ "$output" == *$'ac.conf:\n  ok'* ]]
    [[ "$output" == *$'battery.conf:\n  ok'* ]]
    [[ "$output" == *"config check: 0 problem(s)"* ]]
}

@test "config check: a bad line, a bad value and an unknown key are all reported (exit 2), nothing changes" {
    write_profile battery 'power_profile = turbo' 'frobnicate = 1' 'no equals sign'
    run pmm config check
    [ "$status" -eq 2 ]
    [[ "$output" == *"battery.conf:3: expected 'key = value'"* ]]
    [[ "$output" == *"power_profile: invalid value 'turbo'"* ]]
    [[ "$output" == *"frobnicate: unknown setting"* ]]
    [[ "$output" == *"config check: 3 problem(s)"* ]]
    [ "$(stub_get power_profile)" = balanced ]
    [ ! -e "$(saved_file)" ]
    [ ! -e "$XDG_STATE_HOME/power-mode-manager/pmm.log" ]
}

@test "config check: a bad pmm.conf is reported and the profiles are still checked" {
    printf 'notify = maybe\n' > "$XDG_CONFIG_HOME/power-mode-manager/pmm.conf"
    rm "$XDG_CONFIG_HOME/power-mode-manager/ac.conf"
    run pmm config check
    [ "$status" -eq 2 ]
    [[ "$output" == *"notify must be yes or no"* ]]
    [[ "$output" == *"pmm.conf: invalid"* ]]
    [[ "$output" == *"ac.conf: not found"* ]]
    [[ "$output" == *$'battery.conf:\n  ok'* ]]
    [[ "$output" == *"config check: 2 problem(s)"* ]]
}

@test "config check: a poll_interval too large for read -t is refused (exit 2)" {
    write_profile pmm 'poll_interval = 9223372036854775808'
    run pmm config check
    [ "$status" -eq 2 ]
    [[ "$output" == *"poll_interval must be a positive integer of at most 6 digits"* ]]
}
