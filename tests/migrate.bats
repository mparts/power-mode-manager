#!/usr/bin/env bats
# v1 config migration (design §12): lib/migrate.sh, used by install.sh.

load test_helper

setup() {
    pmm_test_setup
    # shellcheck source=../lib/migrate.sh
    source "$PMM_REPO/lib/migrate.sh"
    OLD="$BATS_TEST_TMPDIR/old"
    TARGET="$XDG_CONFIG_HOME/power-mode-manager"
    mkdir -p "$OLD"
}

migrate() { pmm_migrate "$OLD" "$PMM_REPO/profiles" "$TARGET"; }

# Active "key = value" in FILE, without the hint.
val() { sed -nE "s/^$2 = ([^#]*[^ #]).*/\1/p" "$1"; }
commented() { grep -qE "^# $2 = $3( |$)" "$1"; }

@test "migrate: every §12 row of the real v1 configs" {
    cp "$PMM_REPO"/tests/fixtures/v1/real/*.conf "$OLD/"
    run migrate
    [ "$status" -eq 0 ]

    [ "$(val "$TARGET/ac.conf" power_profile)" = performance ]
    [ "$(val "$TARGET/ac.conf" refresh_rate)" = 165 ]
    [ "$(val "$TARGET/ac.conf" display)" = internal ]
    [ "$(val "$TARGET/ac.conf" bluetooth)" = on ]
    [ "$(val "$TARGET/ac.conf" kbd_backlight)" = 1 ]
    commented "$TARGET/ac.conf" backlight 100
    commented "$TARGET/ac.conf" volume 0
    commented "$TARGET/ac.conf" mic mute

    [ "$(val "$TARGET/battery.conf" power_profile)" = power-saver ]
    [ "$(val "$TARGET/battery.conf" refresh_rate)" = 60 ]
    [ "$(val "$TARGET/battery.conf" bluetooth)" = off ]
    [ "$(val "$TARGET/battery.conf" kbd_backlight)" = 0 ]
    commented "$TARGET/battery.conf" backlight 50

    [ "$(val "$TARGET/pmm.conf" sound)" = /usr/share/sounds/freedesktop/stereo/complete.oga ]
    [ "$(val "$TARGET/pmm.conf" notify)" = yes ]

    # Empty service arrays keep the example line; hints stay.
    grep -q '^# service.example.service = ' "$TARGET/ac.conf"
    grep -q '^power_profile = performance  *# power-saver, balanced, performance$' "$TARGET/ac.conf"

    # Dropped keys are listed; NOTIFY_* map to notify.
    [[ "$output" == *"dropped (no equivalent): LOG_FILE LOG_WIN_X LOG_WIN_Y LOG_WIN_WIDTH LOG_WIN_HEIGHT GPU_MODE NVIDIA_POWERMIZER_MODE CINNAMON_REDUCE_ANIMATIONS SCREENSAVER_MODE"* ]]
    [[ "$output" != *NOTIFY* ]]

    # The result passes pmm's own check.
    run "$PMM_REPO/bin/pmm" config check
    [[ "$output" == *"config check: 0 problem(s)"* ]]
}

@test "migrate: services, quoting, \$HOME, missing keys; nothing executed" {
    cp "$PMM_REPO"/tests/fixtures/v1/edge/plugged_mode.conf "$OLD/"
    run migrate
    [ "$status" -eq 0 ]
    [ ! -e "$HOME/pwned" ]

    local ac="$TARGET/ac.conf"
    commented "$ac" power_profile performance   # absent in v1 -> untouched
    commented "$ac" bluetooth on                # both flags 0 -> untouched
    [ "$(val "$ac" refresh_rate)" = 120 ]
    [ "$(val "$ac" kbd_backlight)" = 2 ]
    commented "$ac" mic unmute
    [ "$(val "$ac" service.tracker-miner-fs-3.service)" = stopped ]
    [ "$(val "$ac" service.syncthing.service)" = stopped ]
    [ "$(val "$ac" service.backup.timer)" = stopped ]
    [ "$(val "$ac" service.pipewire.service)" = running ]
    [ "$(grep -c 'service.example' "$ac")" -eq 0 ]

    [ "$(val "$TARGET/pmm.conf" sound)" = "$HOME/sounds/plug.oga" ]

    # No battery_mode.conf: the shipped profile, unchanged.
    cmp "$TARGET/battery.conf" "$PMM_REPO/profiles/battery.conf"
    [[ "$output" == *"dropped (no equivalent): GPU_MODE"* ]]
}

@test "migrate: an existing target dir is left alone (status 1)" {
    cp "$PMM_REPO"/tests/fixtures/v1/real/*.conf "$OLD/"
    mkdir -p "$TARGET"
    run migrate
    [ "$status" -eq 1 ]
    [ -z "$(ls -A "$TARGET")" ]
    [ -z "$(ls -A "$XDG_CONFIG_HOME" | grep -v '^power-mode-manager$')" ]
}

@test "migrate: no v1 configs writes nothing (status 2)" {
    run migrate
    [ "$status" -eq 2 ]
    [ ! -e "$TARGET" ]
}
