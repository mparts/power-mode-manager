#!/usr/bin/env bats
# pmm log [-f]: shows or follows the log.

load test_helper

setup() {
    pmm_test_setup
    install_profiles
    LOG="$XDG_STATE_HOME/power-mode-manager/pmm.log"
    mkdir -p "${LOG%/*}"
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

@test "log: prints the rotated log, then the current one" {
    printf 'old line\n' > "$LOG.1"
    printf 'new line\n' > "$LOG"
    run pmm log
    [ "$status" -eq 0 ]
    [ "$output" = $'old line\nnew line' ]
}

@test "log: no log yet is reported, not an error" {
    run pmm log
    [ "$status" -eq 0 ]
    [ "$output" = "No log yet ($LOG)" ]
}

@test "log: still works when pmm.conf is invalid" {
    printf 'notify = maybe\n' > "$XDG_CONFIG_HOME/power-mode-manager/pmm.conf"
    printf 'a line\n' > "$LOG"
    run pmm log
    [ "$status" -eq 0 ]
    [ "$output" = "a line" ]
}

@test "log -f: follows from the last lines; a bad option is a usage error" {
    seq 1 30 > "$LOG"
    run timeout 1 "$PMM_REPO/bin/pmm" log -f
    [ "$status" -eq 124 ]
    [ "${lines[0]}" = 11 ]
    [ "${lines[19]}" = 30 ]

    run pmm log --bogus
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage: pmm log [-f]"* ]]
}
