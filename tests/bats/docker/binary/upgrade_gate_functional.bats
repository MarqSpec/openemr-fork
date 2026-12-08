# BATS: binary openemr.sh upgrade gate — a new image on an old sites/ volume (#153)

load '../test_helper/bats-support/load'
load '../test_helper/bats-assert/load'
load '../helpers'

setup() {
    upgrade_gate_setup binary
    (( IMAGE_VERSION > 3 ))
    SITES_MARKER="${FAKE_OE_ROOT}/sites/default/docker-version"
    COMPLETED="${FAKE_OE_ROOT}/sites/docker-completed"
    LEADER="${FAKE_OE_ROOT}/sites/docker-leader"
    swarm_boot_setup
}

@test "binary upgrade gate: the image ships its docker-version as the webroot code marker" {
    assert_file_exists "${FAKE_OE_ROOT}/docker-version"
    assert_equal "$(cat "${FAKE_OE_ROOT}/docker-version")" "$IMAGE_VERSION"
}

@test "binary upgrade gate: image swap on an older sites/ volume runs each fsupgrade above it, in order" {
    local old=$(( IMAGE_VERSION - 3 ))
    printf '%s' "$old" > "$SITES_MARKER"
    run_upgrade_gate 1
    assert_success
    assert_output --partial "Upgrade detected: ${old} -> ${IMAGE_VERSION}"
    assert_output --partial "GATE_PASSED"
    assert_equal "$(cat "$UPGRADE_RAN")" "$(seq $(( old + 1 )) "$IMAGE_VERSION")"
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
}

@test "binary upgrade gate: the boot after an upgrade runs nothing" {
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    run_upgrade_gate 1
    assert_success
    assert_equal "$(cat "$UPGRADE_RAN")" "$IMAGE_VERSION"
    : > "$UPGRADE_RAN"
    run_upgrade_gate 1
    assert_success
    assert_output "GATE_PASSED"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
}

@test "binary upgrade gate: a whole webroot kept on an old volume is not upgraded" {
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "${FAKE_OE_ROOT}/docker-version"
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    run_upgrade_gate 1
    assert_success
    assert_output "GATE_PASSED"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
    assert_equal "$(cat "$SITES_MARKER")" "$(( IMAGE_VERSION - 1 ))"
}

@test "binary upgrade gate: a site set up through the web installer gets a marker and replays nothing" {
    # Only auto-configure writes the sites marker; MANUAL_SETUP sites have none.
    run_upgrade_gate 1
    assert_success
    assert_output --partial "GATE_PASSED"
    refute_output --partial "Upgrade detected"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
}

@test "binary upgrade gate: each fsupgrade's own start version maps to the marker just below it (#156)" {
    local n prior
    source "$UPGRADE_LIB"
    for (( n = 1; n <= IMAGE_VERSION; n++ )); do
        prior=$(sed -n 's/^priorOpenemrVersion="\(.*\)"$/\1/p' "$(get_script_dir binary)/upgrade/fsupgrade-${n}.sh")
        assert_equal "$(data_version_marker "$prior")" "$(( n - 1 ))"
    done
    assert_equal "$(data_version_marker 99.0.0)" "$IMAGE_VERSION"
    assert_equal "$(data_version_marker 0.0.1)" "0"
    run data_version_marker "not-a-version"
    assert_failure
}

@test "binary upgrade gate: a web-installer site swapped to a newer image before its next boot runs the fsupgrades above its own version (#156)" {
    local old=$(( IMAGE_VERSION - 2 )) prior
    # The site's database holds the version the image at marker ${old} installed:
    # the version fsupgrade-$(( old + 1 )) starts from.
    prior=$(sed -n 's/^priorOpenemrVersion="\(.*\)"$/\1/p' "$(get_script_dir binary)/upgrade/fsupgrade-$(( old + 1 )).sh")
    SITE_DATA_VERSION="$prior" run_upgrade_gate 1
    assert_success
    assert_output --partial "Version marker created for a manually set-up site on OpenEMR ${prior}: ${old}"
    assert_output --partial "Upgrade detected: ${old} -> ${IMAGE_VERSION}"
    assert_output --partial "GATE_PASSED"
    assert_equal "$(cat "$UPGRADE_RAN")" "$(seq $(( old + 1 )) "$IMAGE_VERSION")"
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
}

@test "binary upgrade gate: a web-installer site whose database cannot be read gets no marker, runs nothing, and boots on (#156)" {
    SITE_DATA_VERSION=unreadable run_upgrade_gate 1
    assert_success
    assert_output --partial "no version marker recorded, retrying on the next boot"
    assert_output --partial "GATE_PASSED"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
    [[ ! -e "$SITES_MARKER" ]]
}

@test "binary upgrade gate: site_data_version fails quietly when the site's database cannot be reached (#156)" {
    command -v php >/dev/null || skip "php is not installed"
    local sqlconf="${BATS_TEST_TMPDIR}/sqlconf.php"
    printf '%s\n' '<?php' '$host = "127.0.0.1";' '$port = "1";' '$login = "openemr";' '$pass = "x";' '$dbase = "openemr";' > "$sqlconf"
    extract_bash_function "$(get_script_dir binary)/openemr.sh" site_data_version | sed 's|/usr/local/bin/php -r|php -r|' > "${BATS_TEST_TMPDIR}/site.bash"
    # shellcheck disable=SC2016  # expanded by the inner bash, not here
    run bash -c 'set -euo pipefail; SQLCONF_FILE="$1"; source "$2"; site_data_version' _ "$sqlconf" "${BATS_TEST_TMPDIR}/site.bash"
    assert_failure
    assert_output ""
}

@test "binary upgrade gate: a sites marker of 0 runs every fsupgrade without tripping set -e" {
    printf '0' > "$SITES_MARKER"
    run_upgrade_gate 1
    assert_success
    assert_output --partial "GATE_PASSED"
    assert_equal "$(cat "$UPGRADE_RAN")" "$(seq 1 "$IMAGE_VERSION")"
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
}

@test "binary upgrade gate: a never-configured site boots on to first-time setup" {
    run_upgrade_gate 0
    assert_success
    assert_output "GATE_PASSED"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
}

@test "binary swarm: a new image on a completed volume upgrades, then releases the lock" {
    printf '%s' "$(( IMAGE_VERSION - 2 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "This instance is the docker-leader (AUTHORITY=yes)"
    assert_output --partial "Upgrade detected: $(( IMAGE_VERSION - 2 )) -> ${IMAGE_VERSION}"
    assert_output --partial "BOOTED AUTHORITY=yes HEARTBEAT=none"
    assert_equal "$(cat "$UPGRADE_RAN")" "$(seq $(( IMAGE_VERSION - 1 )) "$IMAGE_VERSION")"
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
    [[ ! -e "$LEADER" ]]
}

@test "binary swarm: no newer version stays a follower and takes no lock" {
    printf '%s' "$IMAGE_VERSION" > "$SITES_MARKER"
    touch "$COMPLETED"
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "Setup already complete, this instance is a follower (AUTHORITY=no)"
    assert_output --partial "BOOTED AUTHORITY=no"
    refute_output --partial "Waiting for docker-leader"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
    [[ ! -e "$LEADER" ]]
}

@test "binary swarm: a volume ahead of the image stays a follower" {
    printf '%s' "$(( IMAGE_VERSION + 1 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "BOOTED AUTHORITY=no"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
    assert_equal "$(cat "$SITES_MARKER")" "$(( IMAGE_VERSION + 1 ))"
}

@test "binary swarm: a whole webroot kept on an old volume stays a follower" {
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "${FAKE_OE_ROOT}/docker-version"
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "BOOTED AUTHORITY=no"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
}

@test "binary swarm: a completed web-installer site with no sites marker elects a leader that records one (#207)" {
    touch "$COMPLETED"
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "This instance is the docker-leader (AUTHORITY=yes)"
    assert_output --partial "Version marker created for a manually set-up site on OpenEMR 99.0.0: ${IMAGE_VERSION}"
    assert_output --partial "BOOTED AUTHORITY=yes HEARTBEAT=none"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
    [[ ! -e "$LEADER" ]]
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "Setup already complete, this instance is a follower (AUTHORITY=no)"
    assert_output --partial "BOOTED AUTHORITY=no"
}

@test "binary swarm: a web-installer site that got its marker then upgrades with a new image (#207)" {
    local old=$(( IMAGE_VERSION - 2 ))
    touch "$COMPLETED"
    printf '%s' "$old" > "${FAKE_ROOT}/docker-version"
    printf '%s' "$old" > "${FAKE_OE_ROOT}/docker-version"
    run bash "$SWARM_BOOT"
    assert_success
    assert_equal "$(cat "$SITES_MARKER")" "$old"
    printf '%s' "$IMAGE_VERSION" > "${FAKE_ROOT}/docker-version"
    printf '%s' "$IMAGE_VERSION" > "${FAKE_OE_ROOT}/docker-version"
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "Upgrade detected: ${old} -> ${IMAGE_VERSION}"
    assert_equal "$(cat "$UPGRADE_RAN")" "$(seq $(( old + 1 )) "$IMAGE_VERSION")"
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
}

@test "binary swarm: replicas on a web-installer site record its marker, then upgrade it, exactly once each (#207)" {
    local old=$(( IMAGE_VERSION - 2 )) statuses
    touch "$COMPLETED"
    printf '%s' "$old" > "${FAKE_ROOT}/docker-version"
    printf '%s' "$old" > "${FAKE_OE_ROOT}/docker-version"
    # Recording the marker is quick, so a replica that starts late can still win
    # an election after the work is done; check_upgrade then finds nothing to do.
    statuses="$(run_replicas 8 | sort -u)"
    assert_equal "$statuses" "0"
    assert_equal "$(grep -l 'Version marker created' "$REPLICA_LOGS"/*.log | wc -l)" "1"
    assert_equal "$(cat "$SITES_MARKER")" "$old"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
    printf '%s' "$IMAGE_VERSION" > "${FAKE_ROOT}/docker-version"
    printf '%s' "$IMAGE_VERSION" > "${FAKE_OE_ROOT}/docker-version"
    statuses="$(run_replicas 8 | sort -u)"
    assert_equal "$statuses" "0"
    assert_equal "$(grep -l 'BOOTED AUTHORITY=yes' "$REPLICA_LOGS"/*.log | wc -l)" "1"
    assert_equal "$(cat "$UPGRADE_RAN")" "$(seq $(( old + 1 )) "$IMAGE_VERSION")"
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
}

@test "binary swarm: a completed site the web installer has not configured yet stays a follower" {
    touch "$COMPLETED"
    SWARM_CONFIGURED=0 run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "Setup already complete, this instance is a follower (AUTHORITY=no)"
    refute_output --partial "Waiting for docker-leader"
    [[ ! -e "$SITES_MARKER" ]]
    [[ ! -e "$LEADER" ]]
}

@test "binary swarm: a markerless site whose webroot has no code marker stays a follower and does not wait" {
    rm -f "${FAKE_OE_ROOT}/docker-version"
    touch "$COMPLETED"
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "BOOTED AUTHORITY=no"
    refute_output --partial "Waiting for docker-leader"
    [[ ! -e "$SITES_MARKER" ]]
}

@test "binary swarm: a leader file whose stat gives no time reads as live, not as a crash or a takeover (#223)" {
    # Deterministic stand-in for a file changing hands: it passes the -f check, then stat -c fails, and the BSD form
    # stat -f would print a file-system report for the new file, not its time.
    touch "$LEADER"
    run bash -c '
        set -euo pipefail
        OE_ROOT="$1"
        source "$2"
        stat() { [[ "$1" == -c ]] && return 1; printf "  File: \"%s\"\n" "${@: -1}"; }
        if is_leader_stale; then echo STALE; else echo LIVE; fi
    ' _ "$FAKE_OE_ROOT" "$SWARM_LIB"
    assert_success
    assert_output "LIVE"
}

@test "binary swarm: a takeover never deletes a leader file that changes hands during its check (#223)" {
    echo 12345 > "$LEADER"
    run bash -c '
        set -euo pipefail
        OE_ROOT="$1"
        source "$2"
        AUTHORITY=
        stat() { [[ "$1" == -c ]] && return 1; printf "  File: \"%s\"\n" "${@: -1}"; }
        sleep() { :; }
        try_become_leader
        echo "AUTHORITY=${AUTHORITY}"
    ' _ "$FAKE_OE_ROOT" "$SWARM_LIB"
    assert_success
    assert_output --partial "AUTHORITY=no"
    refute_output --partial "stale"
    assert_equal "$(cat "$LEADER")" "12345"
}

@test "binary swarm: a follower waits while a web-installer site's marker is pending, and not once it is recorded (#223)" {
    touch "$COMPLETED"
    local script='
        set -euo pipefail
        OE_ROOT="$1"
        source "$2"
        source "$3"
        is_configured() { echo 1; }
        if swarm_wait; then echo WAIT; else echo GO; fi
    '
    run bash -c "$script" _ "$FAKE_OE_ROOT" "$UPGRADE_LIB" "$SWARM_LIB"
    assert_success
    assert_output "WAIT"
    printf '%s' "$IMAGE_VERSION" > "$SITES_MARKER"
    run bash -c "$script" _ "$FAKE_OE_ROOT" "$UPGRADE_LIB" "$SWARM_LIB"
    assert_success
    assert_output "GO"
}

@test "binary swarm: first-time setup still elects a leader, and no leader file is not a takeover" {
    run bash "$SWARM_BOOT"
    assert_success
    assert_output --partial "This instance is the docker-leader (AUTHORITY=yes)"
    refute_output --partial "appears stale"
    assert_file_exists "$COMPLETED"
}

@test "binary swarm: replicas starting together run each fsupgrade exactly once" {
    local round statuses
    touch "$COMPLETED"
    printf 'sleep 0.5\n' >> "${FAKE_ROOT}/fsupgrade-${IMAGE_VERSION}.sh"
    for round in 1 2 3; do
        printf '%s' "$(( IMAGE_VERSION - 2 ))" > "$SITES_MARKER"
        : > "$UPGRADE_RAN"
        statuses="$(run_replicas 8 | sort -u)"
        assert_equal "$statuses" "0"
        assert_equal "$(cat "$UPGRADE_RAN")" "$(seq $(( IMAGE_VERSION - 1 )) "$IMAGE_VERSION")"
        assert_equal "$(grep -l 'BOOTED AUTHORITY=yes' "$REPLICA_LOGS"/*.log | wc -l)" "1"
        assert_equal "$(grep -l 'BOOTED AUTHORITY=no' "$REPLICA_LOGS"/*.log | wc -l)" "7"
        assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
    done
}

@test "binary swarm: a follower waits for a live upgrade, then starts without running it" {
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    date +%s > "$LEADER"
    ( command sleep 0.5; printf '%s' "$IMAGE_VERSION" > "$SITES_MARKER" ) &
    run bash "$SWARM_BOOT"
    wait
    assert_success
    assert_output --partial "Waiting for docker-leader"
    assert_output --partial "BOOTED AUTHORITY=no"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
}

@test "binary swarm: a live upgrade that outlasts the wait stops the follower" {
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    date +%s > "$LEADER"
    LEADER_WAIT_TIMEOUT=20 run bash "$SWARM_BOOT"
    assert_failure 1
    assert_output --partial "the upgrade to this image did not finish within 20s"
    refute_output --partial "BOOTED"
    assert_equal "$(cat "$UPGRADE_RAN")" ""
}

@test "binary swarm: a crashed upgrade keeps the old marker, and the stale lock goes to one replica" {
    local statuses
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    cp "${FAKE_ROOT}/fsupgrade-${IMAGE_VERSION}.sh" "${BATS_TEST_TMPDIR}/good.sh"
    printf 'exit 7\n' > "${FAKE_ROOT}/fsupgrade-${IMAGE_VERSION}.sh"
    run bash "$SWARM_BOOT"
    assert_failure 7
    assert_equal "$(cat "$SITES_MARKER")" "$(( IMAGE_VERSION - 1 ))"
    assert_file_exists "$LEADER"

    cp "${BATS_TEST_TMPDIR}/good.sh" "${FAKE_ROOT}/fsupgrade-${IMAGE_VERSION}.sh"
    printf 'sleep 0.5\n' >> "${FAKE_ROOT}/fsupgrade-${IMAGE_VERSION}.sh"
    touch -t 200001010000 "$LEADER"
    statuses="$(run_replicas 2 | sort -u)"
    assert_equal "$statuses" "0"
    assert_equal "$(cat "$UPGRADE_RAN")" "$IMAGE_VERSION"
    assert_equal "$(cat "$SITES_MARKER")" "$IMAGE_VERSION"
    [[ ! -e "$LEADER" ]]
}

@test "binary swarm: a follower that finds the leader dead while waiting takes the upgrade over" {
    local statuses
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    date +%s > "$LEADER"
    printf 'sleep 0.5\n' >> "${FAKE_ROOT}/fsupgrade-${IMAGE_VERSION}.sh"
    ( command sleep 0.3; touch -t 200001010000 "$LEADER" ) &
    statuses="$(run_replicas 3 | sort -u)"
    wait
    assert_equal "$statuses" "0"
    assert_equal "$(grep -l 'Successfully became leader' "$REPLICA_LOGS"/*.log | wc -l)" "1"
    assert_equal "$(grep -l 'BOOTED AUTHORITY=yes' "$REPLICA_LOGS"/*.log | wc -l)" "1"
    assert_equal "$(cat "$UPGRADE_RAN")" "$IMAGE_VERSION"
}

@test "binary swarm: the heartbeat keeps an fsupgrade longer than LEADER_TIMEOUT from a takeover" {
    local statuses
    printf '%s' "$(( IMAGE_VERSION - 1 ))" > "$SITES_MARKER"
    touch "$COMPLETED"
    printf 'sleep 4\n' >> "${FAKE_ROOT}/fsupgrade-${IMAGE_VERSION}.sh"
    export LEADER_TIMEOUT=1 LEADER_WAIT_TIMEOUT=100000
    statuses="$(run_replicas 2 | sort -u)"
    unset LEADER_TIMEOUT LEADER_WAIT_TIMEOUT
    assert_equal "$statuses" "0"
    assert_equal "$(cat "$UPGRADE_RAN")" "$IMAGE_VERSION"
}
