#!/usr/bin/env bats
# pmm daemon: applies at start, once per AC change after the debounce,
# falls back to polling, and runs one instance at a time.

load test_helper

setup() {
    pmm_test_setup
    write_profile pmm "notify = no" "sound =" "debounce = 1" "poll_interval = 1"
    write_profile ac "power_profile = performance"
    write_profile battery "power_profile = power-saver"
    stub_set power_profile balanced
    fake_supply ACAD type=Mains online=1
    LOG="$XDG_STATE_HOME/power-mode-manager/pmm.log"
    EVENTS="$PMM_STUB_STATE/udev.events"
    DAEMON_PID=""
}

teardown() {
    if [[ -n "$DAEMON_PID" ]]; then
        kill "$DAEMON_PID" 2>/dev/null
        wait "$DAEMON_PID" 2>/dev/null
    fi
    return 0
}

# Started in the background with bats' fd 3 closed, so bats doesn't wait on it.
start_daemon() {
    "$PMM_REPO/bin/pmm" daemon >/dev/null 2>&1 3>&- &
    DAEMON_PID=$!
}

# wait_log PATTERN [SECONDS] -> waits for a log line matching PATTERN.
wait_log() {
    local i
    for (( i = 0; i < ${2:-5} * 10; i++ )); do
        grep -q -- "$1" "$LOG" 2>/dev/null && return 0
        sleep 0.1
    done
    echo "no log line matching '$1'; log:" >&2
    cat "$LOG" >&2
    return 1
}

# wait_file_lines FILE COUNT -> waits up to 5 s for FILE to have COUNT lines.
wait_file_lines() {
    local i
    for (( i = 0; i < 50; i++ )); do
        [[ -f "$1" && "$(wc -l < "$1")" -eq "$2" ]] && return 0
        sleep 0.1
    done
    echo "$1 never had $2 lines" >&2
    return 1
}

count_log() { grep -c -- "$1" "$LOG"; }

event() { printf 'UDEV  [100.0] change   /devices/LNXSYSTM:00/ACPI0003:00/power_supply/ACAD (power_supply)\n' >> "$EVENTS"; }

@test "daemon: applies at start, then once per AC change after the debounce" {
    start_daemon
    wait_log "profile ac done"
    [ "$(count_log 'applying profile ac')" -eq 1 ]
    [ "$(stub_get power_profile)" = performance ]

    fake_supply ACAD online=0
    event; event; event
    wait_log "profile battery done"
    sleep 2.5    # more than debounce + a poll: nothing else may apply
    [ "$(count_log 'applying profile battery')" -eq 1 ]
    [ "$(count_log 'applying profile')" -eq 2 ]
    [ "$(stub_get power_profile)" = power-saver ]

    kill "$DAEMON_PID"
    wait "$DAEMON_PID"
    DAEMON_PID=""
    grep -q "daemon *stopped" "$LOG"
}

@test "daemon: unplug and replug within the debounce applies nothing" {
    # No poll may land while AC is off: only the debounce is under test.
    write_profile pmm "notify = no" "sound =" "debounce = 1" "poll_interval = 30"
    start_daemon
    wait_log "profile ac done"
    # The event comes first, so the daemon is in its debounce while AC flaps.
    event
    fake_supply ACAD online=0
    sleep 0.3
    fake_supply ACAD online=1
    event
    sleep 2.5
    [ "$(count_log 'applying profile')" -eq 1 ]
    [ "$(count_log 'applying profile battery')" -eq 0 ]
}

@test "daemon: reads pmm.conf before each apply, keeps the old options if it is invalid" {
    local calls="$PMM_STUB_STATE/notify-send.calls"
    start_daemon
    wait_log "profile ac done"

    write_profile pmm "notify = yes" "sound =" "debounce = 1" "poll_interval = 1"
    fake_supply ACAD online=0
    wait_file_lines "$calls" 1
    grep -q "Power mode: battery" "$calls"

    write_profile pmm "notify = maybe" "sound =" "debounce = 1" "poll_interval = 1"
    fake_supply ACAD online=1
    wait_log "pmm.conf is invalid"
    wait_file_lines "$calls" 2
    [ "$(stub_get power_profile)" = performance ]
}

@test "daemon: a second one exits 0 while one runs" {
    start_daemon
    wait_log "profile ac done"
    run timeout 5 "$PMM_REPO/bin/pmm" daemon
    [ "$status" -eq 0 ]
    grep -q "already running" "$LOG"
    [ "$(count_log 'applying profile')" -eq 1 ]
}

@test "daemon: polling takes over when the udev monitor exits" {
    export PMM_STUB_UDEVADM_FAIL=1
    start_daemon
    wait_log "udev monitor stopped: polling every 1 s"
    fake_supply ACAD online=0
    wait_log "profile battery done" 4
    [ "$(stub_get power_profile)" = power-saver ]
}

@test "daemon: polls when udevadm is missing" {
    # A PATH with the stubs and /usr/bin, minus every udevadm.
    local dir="$BATS_TEST_TMPDIR/path" f
    mkdir -p "$dir"
    for f in "$PMM_REPO"/tests/stubs/* /usr/bin/*; do
        [[ "${f##*/}" == udevadm || -e "$dir/${f##*/}" ]] || ln -s "$f" "$dir/"
    done
    PATH="$dir" start_daemon
    wait_log "udevadm not found: polling every 1 s"
    fake_supply ACAD online=0
    wait_log "profile battery done" 4
    [ "$(stub_get power_profile)" = power-saver ]
}

@test "daemon: no child keeps the daemon lock after it stops" {
    export PMM_STUB_UDEVADM_FAIL=1
    start_daemon
    wait_log "udev monitor stopped"
    sleep 0.3    # into its poll sleep
    kill "$DAEMON_PID"
    wait "$DAEMON_PID"
    DAEMON_PID=""
    run flock -n "$XDG_RUNTIME_DIR/pmm-daemon.lock" true
    [ "$status" -eq 0 ]
}
