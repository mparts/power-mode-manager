# Shared bats setup: keep every test away from the real system (design §9.7).
# Load with `load test_helper` and call `pmm_test_setup` from setup().

PMM_REPO="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
export PMM_REPO

pmm_test_setup() {
    local root="${BATS_TEST_TMPDIR}/home"
    mkdir -p "$root"/{config,data,state,cache,runtime}
    chmod 700 "$root/runtime"

    export HOME="$root"
    export XDG_CONFIG_HOME="$root/config"
    export XDG_DATA_HOME="$root/data"
    export XDG_STATE_HOME="$root/state"
    export XDG_CACHE_HOME="$root/cache"
    export XDG_RUNTIME_DIR="$root/runtime"

    # Stub commands shadow real ones.
    export PATH="${PMM_REPO}/tests/stubs:${PATH}"
}
