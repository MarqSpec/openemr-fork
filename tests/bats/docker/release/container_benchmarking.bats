# BATS: container_benchmarking/test_suite.sh — its output checks survive pipefail

load '../test_helper/bats-support/load'
load '../test_helper/bats-assert/load'
load '../helpers'

setup() {
    SUITE="$(get_repo_root)/docker/container_benchmarking/test_suite.sh"
}

# A stand-in for `php -m`: the match comes first, then more output once grep
# has had time to exit, as a module list or a container log does.
modules() {
    echo "xdebug"
    sleep 0.2
    seq 1 2000
}

@test "a piped grep -q under pipefail reports a match as a miss, which is the failure this guards against" {
    export -f modules
    # shellcheck disable=SC2016  # expanded by the inner bash, not here
    run bash -c 'set -euo pipefail; modules | grep -q xdebug && echo 1 || echo 0'
    assert_output "0"
}

@test "grep -q on a captured here-string reports the same match as a match" {
    export -f modules
    # shellcheck disable=SC2016  # expanded by the inner bash, not here
    run bash -c 'set -euo pipefail; out=$(modules); grep -q xdebug <<< "$out" && echo 1 || echo 0'
    assert_output "1"
}

@test "test_suite.sh pipes no docker or php output into grep -q" {
    run grep -nE '^[^#]*(docker (exec|logs)|php -m)[^#]*\|[[:space:]]*grep -q' "${SUITE}"
    assert_failure
    assert_output ""
}

@test "test_suite.sh has valid bash syntax" {
    run bash -n "${SUITE}"
    assert_success
}
