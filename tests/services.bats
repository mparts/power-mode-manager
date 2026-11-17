#!/usr/bin/env bats
# services module: systemctl --user via the systemctl stub.

load test_helper

setup() {
    pmm_test_setup
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

@test "services: start a stopped unit, restore stops it" {
    write_profile battery 'service.a.service = running'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get unit_a.service)" = active ]
    grep -qx 'service.a.service = stopped' "$(saved_file)"
    grep -q 'service.a.service: stopped → running (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get unit_a.service)" = inactive ]
    [ ! -s "$(saved_file)" ]
}

@test "services: stop a running unit, restore starts it" {
    stub_set unit_b.service active
    write_profile battery 'service.b.service = stopped'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get unit_b.service)" = inactive ]
    grep -qx 'service.b.service = running' "$(saved_file)"

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get unit_b.service)" = active ]
}

@test "services: a unit the user manager doesn't know is rejected" {
    write_profile battery 'service.bluetooth.service = stopped' 'service.a.service = running'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    grep -q "service.bluetooth.service: invalid value 'stopped': bluetooth.service is not a user unit" \
        "$XDG_STATE_HOME/power-mode-manager/pmm.log"
    [ ! -e "$PMM_STUB_STATE/unit_bluetooth.service" ]
    [ "$(stub_get unit_a.service)" = active ]
}

@test "services: masked, oneshot and suffix-less units are rejected" {
    write_profile battery 'service.masked.service = running' \
        'service.once.service = running' 'service.a = running'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    local log="$XDG_STATE_HOME/power-mode-manager/pmm.log"
    grep -q 'masked.service is masked' "$log"
    grep -q "once.service is a oneshot unit and can't stay running" "$log"
    grep -q "'a' is not a supported unit name" "$log"
    [ ! -e "$PMM_STUB_STATE/unit_a.service" ]
}

@test "services: a unit stuck restarting after a crash does not verify as running" {
    export PMM_STUB_SYSTEMCTL_CRASHLOOP=1
    write_profile battery 'service.a.service = running'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    grep -q 'service.a.service.*not verified' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "services: a unit stuck restarting is stopped when the profile says stopped" {
    stub_set unit_b.service crashloop
    write_profile battery 'service.b.service = stopped'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get unit_b.service)" = inactive ]
    grep -q 'service.b.service: restarting → stopped (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}
