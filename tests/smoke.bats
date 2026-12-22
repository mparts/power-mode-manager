#!/usr/bin/env bats

load test_helper

setup() {
    pmm_test_setup
}

@test "helper isolates HOME and XDG dirs in the test tmpdir" {
    local var
    for var in HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_RUNTIME_DIR; do
        [[ "${!var}" == "${BATS_TEST_TMPDIR}"/* ]]
        [ -d "${!var}" ]
    done
    [[ "$PATH" == "${PMM_REPO}/tests/stubs:"* ]]
}
