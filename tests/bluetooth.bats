#!/usr/bin/env bats
# bluetooth module: rfkill via the rfkill stub.

load test_helper

setup() {
    pmm_test_setup
    write_profile battery 'bluetooth = off'
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

@test "bluetooth: apply and restore round-trip" {
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get bluetooth_soft)" = yes ]
    grep -qx 'bluetooth = on' "$(saved_file)"
    grep -q 'bluetooth: on → off (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get bluetooth_soft)" = no ]
}

@test "bluetooth: only on and off are valid" {
    write_profile battery 'bluetooth = maybe'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    [ "$(stub_get bluetooth_soft)" = no ]
    grep -q "bluetooth: invalid value 'maybe': must be on or off" \
        "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "bluetooth: no bluetooth device is skipped, not an error" {
    export PMM_STUB_RFKILL_NONE=1
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    grep -q 'no bluetooth rfkill device' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "bluetooth: a hard block is skipped, not an error or a soft off" {
    export PMM_STUB_RFKILL_HARD=1
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get bluetooth_soft)" = no ]
    [ ! -e "$(saved_file)" ]
    grep -q 'hard-blocked' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}
