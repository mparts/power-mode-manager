#!/usr/bin/env bats

load test_helper

setup() {
    pmm_test_setup
}

@test "AC: first type=Mains supply decides, whatever its name" {
    fake_supply AAA_usb type=USB online=0
    fake_supply ACAD type=Mains online=1
    load_core
    pmm_detect_ac
    [ "$PMM_AC_STATE" = ac ]
    [ "$PMM_AC_SUPPLY" = ACAD ]
}

@test "AC: online=0 means battery" {
    fake_supply ADP1 type=Mains online=0
    load_core
    pmm_detect_ac
    [ "$PMM_AC_STATE" = battery ]
}

@test "AC: no Mains supply means no profile" {
    fake_supply BAT0 type=Battery capacity=50 status=Discharging
    load_core
    pmm_detect_ac
    [ "$PMM_AC_STATE" = none ]
    [ -z "$PMM_AC_SUPPLY" ]
}

@test "config: comments, blanks and spacing are handled" {
    printf '# comment\n\n  bluetooth   =  off   # trailing\nservice.foo@1.service=stopped\nempty =\n' \
        > "$BATS_TEST_TMPDIR/p.conf"
    load_core
    declare -A c=()
    pmm_conf_parse "$BATS_TEST_TMPDIR/p.conf" c
    [ "${c[bluetooth]}" = off ]
    [ "${c[service.foo@1.service]}" = stopped ]
    [ -n "${c[empty]+set}" ] && [ -z "${c[empty]}" ]
    [ "${#c[@]}" -eq 3 ]
}

@test "config: a bad line is reported with file and line number" {
    printf 'a = 1\nnot a pair\n' > "$BATS_TEST_TMPDIR/p.conf"
    load_core
    declare -A c=()
    run pmm_conf_parse "$BATS_TEST_TMPDIR/p.conf" c
    [ "$status" -eq 1 ]
    [[ "$output" == *"p.conf:2:"* ]]
}

@test "config: invalid pmm.conf value exits 2" {
    fake_supply ACAD type=Mains online=1
    mkdir -p "$XDG_CONFIG_HOME/power-mode-manager"
    printf 'debounce = soon\n' > "$XDG_CONFIG_HOME/power-mode-manager/pmm.conf"
    run pmm status
    [ "$status" -eq 2 ]
    [[ "$output" == *"debounce must be a positive integer"* ]]
}

@test "config: unknown pmm.conf key only warns" {
    fake_supply ACAD type=Mains online=1
    mkdir -p "$XDG_CONFIG_HOME/power-mode-manager"
    printf 'notfy = yes\n' > "$XDG_CONFIG_HOME/power-mode-manager/pmm.conf"
    run pmm status
    [ "$status" -eq 0 ]
    [[ "$output" == *"unknown key 'notfy'"* ]]
}

@test "log rotation: older half to pmm.log.1, newest half kept" {
    load_core
    PMM_CFG[log_max_kb]=1
    mkdir -p "$PMM_STATE_DIR"
    seq 1 400 > "$PMM_LOG_FILE"   # ~1.5 KB
    pmm_log_rotate
    [ "$(head -n1 "$PMM_LOG_FILE.1")" = 1 ]
    [ "$(tail -n1 "$PMM_LOG_FILE.1")" = 200 ]
    [ "$(head -n1 "$PMM_LOG_FILE")" = 201 ]
    [ "$(tail -n1 "$PMM_LOG_FILE")" = 400 ]
}

@test "lock: waits while another process holds it" {
    load_core
    local take='source "$PMM_REPO/lib/core.sh"; pmm_init_paths; pmm_lock'
    exec 9>>"$PMM_LOCK_FILE"
    flock 9
    run timeout 0.5 bash -c "$take"
    exec 9>&-
    [ "$status" -eq 124 ]
    run timeout 5 bash -c "$take"
    [ "$status" -eq 0 ]
}

@test "saved originals: first write wins until unset" {
    load_core
    pmm_save_original refresh_rate 165
    pmm_save_original refresh_rate 60
    [ "$(pmm_state_get "$PMM_SAVED_FILE" refresh_rate)" = 165 ]
    pmm_state_unset "$PMM_SAVED_FILE" refresh_rate
    run pmm_state_get "$PMM_SAVED_FILE" refresh_rate
    [ "$status" -eq 1 ]
}

@test "status: shows AC, battery and profile" {
    fake_supply ACAD type=Mains online=0
    fake_supply BAT1 type=Battery capacity=87 status=Discharging
    run pmm status
    [ "$status" -eq 0 ]
    [[ "$output" == *"AC:       unplugged (ACAD)"* ]]
    [[ "$output" == *"Battery:  87% Discharging (BAT1)"* ]]
    [[ "$output" == *"Profile:  battery"* ]]
}

@test "status: an extra argument is a usage error" {
    run pmm status --bogus
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage: pmm status"* ]]
}

@test "status: shows the power draw only while discharging" {
    fake_supply ACAD type=Mains online=0
    fake_supply BAT1 type=Battery capacity=87 status=Discharging power_now=12320000
    run pmm status
    [[ "$output" == *"Battery:  87% Discharging (BAT1), 12.3 W now"* ]]

    fake_supply BAT1 status=Charging
    run pmm status
    [[ "$output" == *$'Battery:  87% Charging (BAT1)\n'* ]]
}

@test "status: works out the power draw from current and voltage" {
    fake_supply BAT1 type=Battery capacity=87 status=Discharging current_now=-1000000 voltage_now=15960000
    run pmm status
    [[ "$output" == *"(BAT1), 16.0 W now"* ]]
}

@test "status: no power draw when the battery reports none or nonsense" {
    fake_supply BAT1 type=Battery capacity=87 status=Discharging power_now=0
    run pmm status
    [[ "$output" == *$'(BAT1)\n'* ]]
    fake_supply BAT1 power_now=abc
    run pmm status
    [[ "$output" == *$'(BAT1)\n'* ]]
}
