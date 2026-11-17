#!/usr/bin/env bats
# kbd_backlight module: UPower via the busctl stub, sysfs fallback.

load test_helper

setup() {
    pmm_test_setup
    write_profile battery 'kbd_backlight = 0'
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

# fake_kbd LEVEL MAX -> a sysfs kbd_backlight LED in the fake sysfs root.
fake_kbd() {
    local d="$PMM_SYSFS/class/leds/asus::kbd_backlight"
    mkdir -p "$d"
    echo "$1" > "$d/brightness"
    echo "$2" > "$d/max_brightness"
}
kbd_sysfs() { cat "$PMM_SYSFS/class/leds/asus::kbd_backlight/brightness"; }

@test "kbd_backlight: apply and restore round-trip over UPower" {
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get kbd_backlight)" = 0 ]
    grep -qx 'kbd_backlight = 1' "$(saved_file)"
    grep -q 'kbd_backlight: 1 → 0 (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get kbd_backlight)" = 1 ]
}

@test "kbd_backlight: values above the max or not whole numbers are invalid" {
    local v
    for v in 4 -1 1.5 abc; do
        write_profile battery "kbd_backlight = $v"
        run pmm apply --profile battery
        [ "$status" -eq 1 ]
        [ "$(stub_get kbd_backlight)" = 1 ]
    done
    grep -q "kbd_backlight: invalid value '4': must be a whole number from 0 to 3" \
        "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "kbd_backlight: falls back to a writable sysfs LED without UPower" {
    export PMM_STUB_BUSCTL_NO_UPOWER=1
    fake_kbd 2 3
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(kbd_sysfs)" = 0 ]

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(kbd_sysfs)" = 2 ]
}

@test "kbd_backlight: a read-only sysfs LED is skipped" {
    [ "$(id -u)" -ne 0 ] || skip "root can write read-only files"
    export PMM_STUB_BUSCTL_NO_UPOWER=1
    fake_kbd 2 3
    chmod a-w "$PMM_SYSFS/class/leds/asus::kbd_backlight/brightness"
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(kbd_sysfs)" = 2 ]
    grep -q 'no writable sysfs kbd_backlight' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}
