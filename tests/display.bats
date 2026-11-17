#!/usr/bin/env bats
# display module: refresh_rate on one chosen output via the xrandr stub.

load test_helper

setup() {
    pmm_test_setup
    install_profiles
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }
use_fixture() { export PMM_STUB_XRANDR_FIXTURE="$PMM_REPO/tests/fixtures/xrandr/$1.txt"; }

# current_rate OUTPUT -> the starred rate of OUTPUT in the stub's state.
current_rate() {
    xrandr --query | awk -v out="$1" '
        /^[^ \t]/ { inblk = ($1 == out) }
        inblk && /\*/ { for (i = 2; i <= NF; i++) if ($i ~ /\*/) { gsub(/[*+]/, "", $i); print $i } }'
}

@test "display: dry run on the A14 plans max for ac, unchanged for battery" {
    run pmm apply --dry-run --profile ac
    [ "$status" -eq 0 ]
    [[ "$output" == *"refresh_rate: 60.00@DP-2 → 165.00@DP-2"* ]]
    [[ "$output" != *unknown* ]]

    run pmm apply --dry-run --profile battery
    [ "$status" -eq 0 ]
    [[ "$output" == *"refresh_rate: 60.00@DP-2 (unchanged)"* ]]
    [ "$(current_rate DP-2)" = 60.00 ]
}

@test "display: apply sets and verifies only the chosen output" {
    use_fixture laptop-external
    write_profile ac 'refresh_rate = 48' 'display = internal'
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(current_rate eDP-1)" = 48.00 ]
    [ "$(current_rate HDMI-1)" = 75.00 ]
    grep -q 'refresh_rate: 60.02@eDP-1 → 48.00@eDP-1 (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "display: a number picks the closest offered rate (60 -> 60.00, not 59.94)" {
    use_fixture laptop-external
    write_profile ac 'refresh_rate = 60' 'display = primary'
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(current_rate HDMI-1)" = 60.00 ]
    [ "$(current_rate eDP-1)" = 60.02 ]
}

@test "display: internal falls back to a connected eDP output without ConnectorType" {
    use_fixture laptop-external
    write_profile ac 'refresh_rate = max'
    run pmm apply --dry-run --profile ac
    [[ "$output" == *"refresh_rate: 60.02@eDP-1 (unchanged)"* ]]
}

@test "display: a rate the mode doesn't offer is invalid and changes nothing" {
    write_profile ac 'refresh_rate = 120'
    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    [ "$(current_rate DP-2)" = 60.00 ]
    grep -q "invalid value '120': DP-2 mode 2560x1600 offers 60.00 165.00 Hz" "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "display: a disconnected named output is an error" {
    write_profile ac 'refresh_rate = max' 'display = HDMI-0'
    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    [ "$(current_rate DP-2)" = 60.00 ]
    grep -q "ERROR display       display: invalid value 'HDMI-0': not connected" "$XDG_STATE_HOME/power-mode-manager/pmm.log"
    run grep -q "refresh_rate: invalid value" "$XDG_STATE_HOME/power-mode-manager/pmm.log"
    [ "$status" -ne 0 ]
}

@test "display: restore round-trips the refresh rate" {
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(current_rate DP-2)" = 165.00 ]
    grep -qx 'refresh_rate@DP-2 = 60.00@DP-2' "$(saved_file)"

    run pmm restore refresh_rate
    [ "$status" -eq 0 ]
    [ "$(current_rate DP-2)" = 60.00 ]
    run grep -q refresh_rate "$(saved_file)"
    [ "$status" -ne 0 ]
}
