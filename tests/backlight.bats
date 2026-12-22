#!/usr/bin/env bats
# backlight module: Cinnamon D-Bus via the busctl stub, xrandr fallback.

load test_helper

setup() {
    pmm_test_setup
    write_profile ac 'backlight = 70'
}

# xrandr_backlight OUTPUT -> the Backlight property in the xrandr stub's state.
xrandr_backlight() {
    xrandr --query --prop | awk -v out="$1" '
        /^[^ \t]/ { inblk = ($1 == out) }
        inblk && /^\tBacklight:/ { print $2 }'
}

@test "backlight: dry run plans the change and changes nothing" {
    run pmm apply --dry-run --profile ac
    [ "$status" -eq 0 ]
    [[ "$output" == *"backlight: 31 → 70"* ]]
    [ "$(stub_get backlight)" = 31 ]
}

@test "backlight: apply and restore round-trip over D-Bus" {
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(stub_get backlight)" = 70 ]
    grep -qx 'backlight = 31' "$(saved_file)"
    grep -q 'backlight: 31 → 70 (verified)' "$(log_file)"
    [ "$(xrandr_backlight DP-2)" = 31 ]   # D-Bus is preferred; xrandr untouched

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get backlight)" = 31 ]
}

@test "backlight: values outside 1-100 or not whole numbers are invalid" {
    local v
    for v in 0 101 50.5 abc 18446744073709551666; do
        write_profile ac "backlight = $v"
        run pmm apply --profile ac
        [ "$status" -eq 1 ]
        [ "$(stub_get backlight)" = 31 ]
    done
    grep -q "backlight: invalid value '0': must be a whole percent from 1 to 100" \
        "$(log_file)"
}

@test "backlight: falls back to the xrandr Backlight property without D-Bus" {
    export PMM_STUB_BUSCTL_NO_SCREEN=1
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(xrandr_backlight DP-2)" = 70 ]

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(xrandr_backlight DP-2)" = 31 ]
}

@test "backlight: a coarse xrandr range never rounds to 0" {
    export PMM_STUB_BUSCTL_NO_SCREEN=1
    sed -e 's/Backlight: 31/Backlight: 3/' -e 's/range: (0, 100)/range: (0, 7)/' \
        "$PMM_STUB_XRANDR_FIXTURE" > "$BATS_TEST_TMPDIR/coarse.txt"
    export PMM_STUB_XRANDR_FIXTURE="$BATS_TEST_TMPDIR/coarse.txt"
    write_profile ac 'backlight = 5'
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(xrandr_backlight DP-2)" = 1 ]
    grep -q 'backlight: 43 → 14 (verified)' "$(log_file)"

    run pmm restore
    [ "$(xrandr_backlight DP-2)" = 3 ]
}

@test "backlight: skipped when neither D-Bus nor an xrandr Backlight exists" {
    export PMM_STUB_BUSCTL_NO_SCREEN=1
    export PMM_STUB_XRANDR_FIXTURE="$PMM_REPO/tests/fixtures/xrandr/laptop-external.txt"
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "${lines[-1]}" = "ac: 0 changed, 0 unchanged, 0 failed, 1 skipped" ]
}

ac_values_file() { printf '%s\n' "$XDG_STATE_HOME/power-mode-manager/ac-values.conf"; }

@test "backlight: last on AC puts back the level from before unplugging" {
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 5'
    run pmm config check
    [ "$status" -eq 0 ]

    # Nothing remembered yet: left alone.
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(stub_get backlight)" = 31 ]

    stub_set backlight 40
    pmm apply --profile battery
    [ "$(stub_get backlight)" = 5 ]
    # A hand change and a second battery apply don't replace the 40.
    stub_set backlight 20
    pmm apply --profile battery
    [ "$(stub_get backlight)" = 5 ]

    run pmm apply --dry-run --profile ac
    [[ "$output" == *"backlight: 5 → 40"* ]]
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 40 ]

    # Forgotten once used, so a later hand change on AC stays.
    stub_set backlight 55
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 55 ]
    pmm apply --profile battery
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 55 ]
}

@test "backlight: a level of 0 on AC comes back as 1" {
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 5'
    stub_set backlight 0
    pmm apply --profile battery
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 1 ]
}

@test "backlight: restore goes to the first original and forgets the AC level" {
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 5'
    pmm apply --profile battery
    pmm apply --profile ac
    stub_set backlight 60
    pmm apply --profile battery
    pmm restore
    [ "$(stub_get backlight)" = 31 ]
    run grep -q backlight "$(ac_values_file)"
    [ "$status" -ne 0 ]
}

@test "backlight: last is refused in battery.conf" {
    write_profile battery 'backlight = last'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    [ "$(stub_get backlight)" = 31 ]
    write_profile ac 'backlight = last'
    run pmm config check
    [ "$status" -eq 2 ]
    [[ "$output" == *"backlight: invalid value 'last'"* ]]
}

@test "backlight: a level pmm set on battery is not remembered as the AC level" {
    write_profile ac 'backlight = 100'
    write_profile battery 'backlight = 5'
    pmm apply --profile battery
    write_profile ac 'backlight = last'
    pmm apply --profile battery
    stub_set backlight 50
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 50 ]
}

@test "backlight: every AC apply uses up the remembered level, also a fixed or failed one" {
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 5'
    pmm apply --profile battery
    write_profile ac 'backlight = 80'
    pmm apply --profile ac
    [ ! -e "$(ac_values_file)" ]

    write_profile ac 'backlight = last'
    pmm apply --profile battery
    printf 'backlight = broken\n' > "$(ac_values_file)"
    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    stub_set backlight 70
    pmm apply --profile battery
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 70 ]
}

@test "backlight: restore forgets the AC level with nothing saved" {
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 5'
    stub_set backlight 5
    pmm apply --profile battery
    grep -qx 'backlight = 5' "$(ac_values_file)"
    run pmm restore
    [[ "$output" == *"Nothing saved"* ]]
    [ ! -e "$(ac_values_file)" ]
}

@test "backlight: set before the refresh rate" {
    write_profile battery 'refresh_rate = 60' 'backlight = 1'
    run pmm apply --dry-run --profile battery
    [ "$status" -eq 0 ]
    [[ "$output" == *backlight:*refresh_rate:* ]]
}

@test "backlight: the AC level is remembered right after last is added to ac.conf" {
    write_profile ac 'power_profile = balanced'
    write_profile battery 'backlight = 5'
    pmm apply --profile battery
    pmm apply --profile ac
    stub_set backlight 60
    write_profile ac 'backlight = last'
    pmm apply --profile battery
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 60 ]
}

@test "backlight: a new battery value applied on battery is not taken for the AC level" {
    write_profile ac 'backlight = 100'
    write_profile battery 'backlight = 5'
    pmm apply --profile battery
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 10'
    pmm apply --profile battery
    [ ! -e "$(ac_values_file)" ]
}

@test "backlight: a skipped AC apply keeps the AC level for the next one" {
    write_profile ac 'backlight = last'
    write_profile battery 'backlight = 5'
    pmm apply --profile battery
    PMM_STUB_BUSCTL_NO_SCREEN=1 \
        PMM_STUB_XRANDR_FIXTURE="$PMM_REPO/tests/fixtures/xrandr/laptop-external.txt" \
        pmm apply --profile ac
    [ "$(stub_get backlight)" = 5 ]
    pmm apply --profile ac
    [ "$(stub_get backlight)" = 31 ]
}

@test "backlight: restore puts the refresh rate back first" {
    write_profile battery 'refresh_rate = 165' 'backlight = 5'
    stub_set backlight 0
    pmm apply --profile battery
    run pmm restore --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *refresh_rate:*backlight:* ]]
}
