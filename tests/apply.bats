#!/usr/bin/env bats
# apply / restore / status through the core runner, using power_profile.

load test_helper

setup() {
    pmm_test_setup
    install_profiles
    stub_set power_profile balanced
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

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

@test "apply: --profile without a value is a usage error and changes nothing" {
    fake_supply ACAD type=Mains online=1
    run pmm apply --profile
    [ "$status" -eq 2 ]
    [[ "$output" == *"--profile must be ac or battery"* ]]
    [ "$(stub_get power_profile)" = balanced ]
    [ ! -e "$(saved_file)" ]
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

@test "apply: each module's available runs once per apply" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    cat > "$mods/fake.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_fake=(alpha beta)
mod_fake_available() { echo x >> "$PMM_STUB_STATE/fake_available"; }
mod_fake_validate() { printf '%s\n' "$2"; }
mod_fake_get() { cat "$PMM_STUB_STATE/fake_$1" 2>/dev/null || echo 0; }
mod_fake_set() { printf '%s\n' "$2" > "$PMM_STUB_STATE/fake_$1"; }
MOD
    export PMM_MODULES_DIR="$mods"
    write_profile ac 'alpha = 1' 'beta = 2'

    run pmm apply --dry-run --profile ac
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$PMM_STUB_STATE/fake_available")" -eq 1 ]

    rm "$PMM_STUB_STATE/fake_available"
    run pmm apply --profile ac
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$PMM_STUB_STATE/fake_available")" -eq 1 ]
    [ "$(cat "$PMM_STUB_STATE/fake_beta")" = 2 ]
}

@test "apply: a module whose set fails doesn't stop the other modules" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    cp "$PMM_REPO"/lib/modules/power_profile.sh "$mods/"
    # broken: alpha's set fails, beta's set exits the shell it runs in.
    cat > "$mods/broken.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_broken=(alpha beta)
mod_broken_available() { :; }
mod_broken_validate() { printf '%s\n' "$2"; }
mod_broken_get() { echo 0; }
mod_broken_set() { [[ "$1" == beta ]] && exit 7; return 1; }
MOD
    # fine: runs after broken (unlisted modules go in name order).
    cat > "$mods/fine.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_fine=(gamma)
mod_fine_available() { :; }
mod_fine_validate() { printf '%s\n' "$2"; }
mod_fine_get() { cat "$PMM_STUB_STATE/fine_gamma" 2>/dev/null || echo 0; }
mod_fine_set() { printf '%s\n' "$2" > "$PMM_STUB_STATE/fine_gamma"; }
MOD
    export PMM_MODULES_DIR="$mods"
    write_profile ac 'power_profile = performance' 'alpha = 1' 'beta = 2' 'gamma = 3'

    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    [[ "$output" == *"2 changed, 0 unchanged, 2 failed"* ]]
    local log="$XDG_STATE_HOME/power-mode-manager/pmm.log"
    grep -qE "ERROR +broken +alpha: setting 0 → 1 failed \(status 1\)" "$log"
    grep -qE "ERROR +broken +beta: setting 0 → 2 failed \(status 7\)" "$log"
    # gamma is applied after the failures, not before.
    local fail_at gamma_at
    fail_at="$(grep -nE 'broken +alpha:' "$log" | cut -d: -f1)"
    gamma_at="$(grep -nE 'fine +gamma: 0 → 3' "$log" | cut -d: -f1)"
    (( gamma_at > fail_at ))
    [ "$(stub_get power_profile)" = performance ]
    [ "$(cat "$PMM_STUB_STATE/fine_gamma")" = 3 ]
    grep -qx 'gamma = 3' "$(applied_file)"
    grep -qx 'power_profile = performance' "$(applied_file)"
    run grep -qE '^(alpha|beta) ' "$(applied_file)"
    [ "$status" -ne 0 ]
    # A failed set leaves no original behind, applied ones keep theirs.
    run grep -qE '^(alpha|beta) ' "$(saved_file)"
    [ "$status" -ne 0 ]
    grep -qE '^power_profile = ' "$(saved_file)"
}

@test "apply: a failed set keeps an original saved by an earlier apply" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    cat > "$mods/flaky.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_flaky=(delta)
mod_flaky_available() { :; }
mod_flaky_validate() { printf '%s\n' "$2"; }
mod_flaky_get() { echo 5; }
mod_flaky_set() { return 1; }
MOD
    export PMM_MODULES_DIR="$mods"
    mkdir -p "$(dirname "$(saved_file)")"
    printf 'delta = 1\n' > "$(saved_file)"
    write_profile ac 'delta = 2'

    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    grep -qx 'delta = 1' "$(saved_file)"
}

@test "apply: a failed apply keeps the original only if the device changed" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    # delta: set changes the value, then fails. epsilon: set "succeeds" but
    # the device ignores it, so verify fails with nothing changed.
    cat > "$mods/flaky.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_flaky=(delta epsilon)
mod_flaky_available() { :; }
mod_flaky_validate() { printf '%s\n' "$2"; }
mod_flaky_get() { cat "$PMM_STUB_STATE/flaky_$1" 2>/dev/null || echo 0; }
mod_flaky_set() {
    [[ "$1" == epsilon ]] && return 0
    printf '%s\n' "$2" > "$PMM_STUB_STATE/flaky_$1"
    return 1
}
MOD
    export PMM_MODULES_DIR="$mods"
    write_profile ac 'delta = 1' 'epsilon = 2'

    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "ac: 0 changed, 0 unchanged, 2 failed" ]
    grep -qx 'delta = 0' "$(saved_file)"
    run grep -q '^epsilon ' "$(saved_file)"
    [ "$status" -ne 0 ]
}

@test "apply: a module whose set exits with an outcome code is counted as failed" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    # exit 3 is PMM_RC_UNCHANGED: it must not be counted as unchanged.
    cat > "$mods/quitter.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_quitter=(delta)
mod_quitter_available() { :; }
mod_quitter_validate() { printf '%s\n' "$2"; }
mod_quitter_get() { echo 0; }
mod_quitter_set() { exit 3; }
MOD
    export PMM_MODULES_DIR="$mods"
    write_profile ac 'delta = 1'

    run pmm apply --profile ac
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "ac: 0 changed, 0 unchanged, 1 failed" ]
    grep -qE "ERROR +quitter +delta: setting 0 → 1 failed \(status 3\)" \
        "$XDG_STATE_HOME/power-mode-manager/pmm.log"
}

@test "restore: a module whose set exits with an outcome code is counted as failed" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    cat > "$mods/quitter.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_quitter=(delta)
mod_quitter_available() { :; }
mod_quitter_validate() { printf '%s\n' "$2"; }
mod_quitter_get() { echo 0; }
mod_quitter_set() { exit 3; }
MOD
    export PMM_MODULES_DIR="$mods"
    mkdir -p "$XDG_STATE_HOME/power-mode-manager"
    printf 'delta = 1\n' > "$(saved_file)"

    run pmm restore
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "restore: 0 restored, 0 unchanged, 1 failed" ]
    grep -qE "ERROR +quitter +delta: restoring 0 → 1 failed \(status 3\)" \
        "$XDG_STATE_HOME/power-mode-manager/pmm.log"
    grep -qx 'delta = 1' "$(saved_file)"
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

@test "status: shows current, wanted, saved and drift" {
    fake_supply ACAD type=Mains online=0
    pmm apply
    stub_set power_profile performance   # changed by hand
    run pmm status
    [ "$status" -eq 0 ]
    [[ "$output" =~ power_profile\ +performance\ +power-saver\ +balanced\ +drifted ]]
}

@test "status: columns line up with an audio node name and a long service key" {
    local table header row before col
    fake_supply ACAD type=Mains online=0
    stub_set mic_mute.source_a no
    write_profile battery 'power_profile = power-saver' 'mic = mute' \
        'service.pipewire-pulse.service = stopped'
    run pmm status
    [ "$status" -eq 0 ]
    [[ "$output" =~ mic\ +unmute@source_a\ +mute\ +- ]]
    mapfile -t table < <(sed -n '/^  SETTING/,$p' <<< "$output")
    [ "${#table[@]}" -eq 4 ]
    header="${table[0]}"
    for row in "${table[@]:1}"; do
        for col in CURRENT WANTED SAVED; do
            before="${header%%"$col"*}"
            [[ "${row:${#before}-1:2}" =~ ^\ [^\ ]$ ]]
        done
    done
}

@test "status: a module whose available exits doesn't end the table" {
    local mods="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$mods"
    cp "$PMM_REPO"/lib/modules/power_profile.sh "$mods/"
    cat > "$mods/quitter.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_quitter=(alpha)
mod_quitter_available() { exit 5; }
mod_quitter_validate() { printf '%s\n' "$2"; }
mod_quitter_get() { echo 0; }
mod_quitter_set() { :; }
MOD
    # zfine: runs after quitter (unlisted modules go in name order).
    cat > "$mods/zfine.sh" <<'MOD'
# shellcheck shell=bash
PMM_KEYS_zfine=(gamma)
mod_zfine_available() { :; }
mod_zfine_validate() { printf '%s\n' "$2"; }
mod_zfine_get() { echo 0; }
mod_zfine_set() { :; }
MOD
    export PMM_MODULES_DIR="$mods"
    fake_supply ACAD type=Mains online=1
    write_profile ac 'power_profile = performance' 'alpha = 1' 'gamma = 3'

    run pmm status
    [ "$status" -eq 0 ]
    [[ "$output" =~ power_profile\ +balanced\ +performance ]]
    [[ "$output" =~ alpha\ +unavailable\ +1 ]]
    [[ "$output" =~ gamma\ +0\ +3 ]]
}

@test "apply: a change sends one notification" {
    printf 'notify = yes\n' > "$XDG_CONFIG_HOME/power-mode-manager/pmm.conf"
    fake_supply ACAD type=Mains online=0
    write_profile battery 'power_profile = power-saver'
    run pmm apply
    [ "$status" -eq 0 ]
    [ "$(cat "$PMM_STUB_STATE/notify-send.calls")" = \
      "--app-name=Power Mode Manager --icon=battery -- Power mode: battery 1 changed, 0 unchanged, 0 failed" ]
}

@test "apply: no notification for a dry run or when nothing changed" {
    fake_supply ACAD type=Mains online=0
    write_profile battery 'power_profile = power-saver'
    run pmm apply --dry-run
    [ "$status" -eq 0 ]
    stub_set power_profile power-saver
    run pmm apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"0 changed, 1 unchanged"* ]]
    [ ! -e "$PMM_STUB_STATE/notify-send.calls" ]
}

@test "apply: notify = no sends no notification after a change" {
    printf 'notify = no\n' > "$XDG_CONFIG_HOME/power-mode-manager/pmm.conf"
    fake_supply ACAD type=Mains online=0
    write_profile battery 'power_profile = power-saver'
    run pmm apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 changed"* ]]
    [ ! -e "$PMM_STUB_STATE/notify-send.calls" ]
}
