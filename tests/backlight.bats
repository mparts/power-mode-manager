#!/usr/bin/env bats
# backlight module: Cinnamon D-Bus via the busctl stub, xrandr fallback.

load test_helper

setup() {
    pmm_test_setup
    write_profile ac 'backlight = 70'
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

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
    grep -q 'backlight: 31 → 70 (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
    [ "$(xrandr_backlight DP-2)" = 31 ]   # D-Bus is preferred; xrandr untouched

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get backlight)" = 31 ]
}

@test "backlight: values outside 5-100 or not whole numbers are invalid" {
    local v
    for v in 4 101 50.5 abc 18446744073709551666; do
        write_profile ac "backlight = $v"
        run pmm apply --profile ac
        [ "$status" -eq 1 ]
        [ "$(stub_get backlight)" = 31 ]
    done
    grep -q "backlight: invalid value '4': must be a whole percent from 5 to 100" \
        "$XDG_STATE_HOME/power-mode-manager/pmm.log"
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

@test "backlight: a coarse xrandr range never rounds below the 5 % floor" {
    export PMM_STUB_BUSCTL_NO_SCREEN=1
    sed -e 's/Backlight: 31/Backlight: 3/' -e 's/range: (0, 100)/range: (0, 7)/' \
        "$PMM_STUB_XRANDR_FIXTURE" > "$BATS_TEST_TMPDIR/coarse.txt"
    export PMM_STUB_XRANDR_FIXTURE="$BATS_TEST_TMPDIR/coarse.txt"
    write_profile ac 'backlight = 5'
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(xrandr_backlight DP-2)" = 1 ]
    grep -q 'backlight: 43 → 14 (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"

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
