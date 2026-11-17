#!/usr/bin/env bats
# apply / restore / status through the core runner, using power_profile.

load test_helper

setup() {
    pmm_test_setup
    install_profiles
    stub_set power_profile balanced
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

# ---- dry run

@test "apply --dry-run: plans both profiles and changes nothing" {
    run pmm apply --dry-run --profile battery
    [ "$status" -eq 0 ]
    [[ "$output" == *"power_profile: balanced → power-saver"* ]]

    run pmm apply --dry-run --profile ac
    [ "$status" -eq 0 ]
    [[ "$output" == *"power_profile: balanced → performance"* ]]

    [ "$(stub_get power_profile)" = balanced ]
    [ ! -e "$(saved_file)" ]
    [ ! -e "$XDG_STATE_HOME/power-mode-manager/pmm.log" ]
}

@test "apply: profile follows AC state" {
    fake_supply ACAD type=Mains online=0
    run pmm apply
    [ "$status" -eq 0 ]
    [ "$(stub_get power_profile)" = power-saver ]
}

@test "apply: no Mains supply changes nothing" {
    run pmm apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing changed"* ]]
    [ "$(stub_get power_profile)" = balanced ]
}

# ---- apply flow (design §8)

@test "apply: sets, verifies, saves original and records last-applied" {
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "$(stub_get power_profile)" = power-saver ]
    grep -qx 'power_profile = balanced' "$(saved_file)"
    grep -qx 'power_profile = power-saver' "$(applied_file)"
    grep -q 'power_profile: balanced → power-saver (verified)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "apply: an already-correct value is not set again" {
    write_profile battery 'power_profile = power-saver'
    stub_set power_profile power-saver
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ ! -e "$(saved_file)" ]
    grep -q 'power_profile: power-saver (unchanged)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "apply: a set that doesn't take effect fails verification (exit 1)" {
    export PMM_STUB_PPD_IGNORE_SET=1
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    grep -q 'not verified' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
    run grep -q power_profile "$(applied_file)" 2>/dev/null
    [ "$status" -ne 0 ]
}

@test "apply: an invalid value is an error and changes nothing" {
    echo 'power_profile = turbo' > "$XDG_CONFIG_HOME/power-mode-manager/battery.conf"
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    [ "$(stub_get power_profile)" = balanced ]
    grep -q "invalid value 'turbo'" "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "apply: the first saved original is kept across applies" {
    pmm apply --profile battery
    pmm apply --profile ac
    [ "$(stub_get power_profile)" = performance ]
    grep -qx 'power_profile = balanced' "$(saved_file)"
}

@test "apply: missing profile file is a config error (exit 2)" {
    rm "$XDG_CONFIG_HOME/power-mode-manager/ac.conf"
    run pmm apply --profile ac
    [ "$status" -eq 2 ]
    [[ "$output" == *"not found"* ]]
}

@test "apply: unknown key warns and the rest still applies" {
    printf 'power_profile = power-saver\nbluetoth = off\n' > "$XDG_CONFIG_HOME/power-mode-manager/battery.conf"
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [[ "$output" == *"unknown setting 'bluetoth'"* ]]
    [ "$(stub_get power_profile)" = power-saver ]
}

@test "apply: a bad module option is reported once and fails only that module" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    cp "$PMM_REPO"/lib/modules/power_profile.sh "$mods/"
    cat > "$mods/fake.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_fake=(alpha beta)
PMM_OPTS_fake=(mode)
mod_fake_available() { :; }
mod_fake_validate() {
    [[ "$1" == mode && "$2" != good ]] && { echo "must be good"; return 1; }
    printf '%s\n' "$2"
}
mod_fake_get() { cat "$PMM_STUB_STATE/fake_$1" 2>/dev/null || echo 0; }
mod_fake_set() { printf '%s\n' "$2" > "$PMM_STUB_STATE/fake_$1"; }
MOD
    export PMM_MODULES_DIR="$mods"
    write_profile ac 'power_profile = performance' 'alpha = 1' 'beta = 2' 'mode = bad'

    run pmm apply --dry-run --profile ac
    [ "$status" -eq 1 ]
    [ "$(grep -c "mode: invalid value" <<< "$output")" -eq 1 ]
    [[ "$output" == *"alpha: not planned (invalid fake option)"* ]]
    [[ "$output" == *"beta: not planned (invalid fake option)"* ]]

    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    [[ "$output" == *"1 changed, 0 unchanged, 2 failed"* ]]
    local log="$XDG_STATE_HOME/power-mode-manager/pmm.log"
    [ "$(grep -c ERROR "$log")" -eq 1 ]
    grep -q "ERROR fake          mode: invalid value 'bad': must be good" "$log"
    grep -q "WARN  fake          alpha: not applied, invalid fake option" "$log"
    [ "$(stub_get power_profile)" = performance ]
    [ ! -e "$PMM_STUB_STATE/fake_alpha" ]
    [ ! -e "$PMM_STUB_STATE/fake_beta" ]
}

@test "apply: prints a summary line, also when not on a terminal" {
    write_profile battery 'power_profile = power-saver' 'refresh_rate = 120'
    run pmm apply --profile battery
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "battery: 1 changed, 0 unchanged, 1 failed" ]

    run pmm apply --profile battery
    [ "${lines[-1]}" = "battery: 0 changed, 1 unchanged, 1 failed" ]
}

@test "apply: skipped settings appear in the summary" {
    export PMM_STUB_XRANDR_NO_DISPLAY=1
    write_profile battery 'power_profile = power-saver' 'refresh_rate = max'
    run pmm apply --profile battery
    [ "$status" -eq 0 ]
    [ "${lines[-1]}" = "battery: 1 changed, 0 unchanged, 0 failed, 1 skipped" ]
}

# ---- restore

@test "restore: round-trips to the original and forgets it" {
    pmm apply --profile battery

    run pmm restore --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"power_profile: power-saver → balanced"* ]]
    [ "$(stub_get power_profile)" = power-saver ]

    run pmm restore
    [ "$status" -eq 0 ]
    [ "$(stub_get power_profile)" = balanced ]
    run grep -q power_profile "$(saved_file)"
    [ "$status" -ne 0 ]
    run grep -q power_profile "$(applied_file)"
    [ "$status" -ne 0 ]
}

@test "restore: prints a summary and logs a closing line" {
    write_profile battery 'power_profile = power-saver'
    pmm apply --profile battery
    run pmm restore
    [ "$status" -eq 0 ]
    [ "${lines[-1]}" = "restore: 1 restored, 0 unchanged, 0 failed" ]
    grep -q 'core          restore done (0 failed)' "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "restore: a failed restore keeps the saved value for a retry" {
    pmm apply --profile battery
    export PMM_STUB_PPD_IGNORE_SET=1
    run pmm restore
    [ "$status" -eq 1 ]
    grep -qx 'power_profile = balanced' "$(saved_file)"
}

@test "restore: nothing saved is fine" {
    run pmm restore
    [ "$status" -eq 0 ]
    [[ "$output" == *"Nothing saved"* ]]
}

# ---- status

@test "status: shows current, wanted, saved and drift" {
    fake_supply ACAD type=Mains online=0
    pmm apply
    stub_set power_profile performance   # changed by hand
    run pmm status
    [ "$status" -eq 0 ]
    [[ "$output" =~ power_profile\ +performance\ +power-saver\ +balanced\ +drifted ]]
}
