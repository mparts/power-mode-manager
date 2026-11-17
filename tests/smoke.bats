#!/usr/bin/env bats

load test_helper

setup() {
    pmm_test_setup
}

@test "bash is version 5 or newer" {
    [ "${BASH_VERSINFO[0]}" -ge 5 ]
}

@test "helper isolates HOME and XDG dirs in the test tmpdir" {
    local var
    for var in HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR; do
        [[ "${!var}" == "${BATS_TEST_TMPDIR}"/* ]]
        [ -d "${!var}" ]
    done
    [[ "$PATH" == "${PMM_REPO}/tests/stubs:"* ]]
}
