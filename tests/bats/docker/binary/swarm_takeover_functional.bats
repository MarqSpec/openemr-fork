# BATS: binary openemr.sh leader takeover — a failed rm of the stale leader's files (#205, #206)

load '../test_helper/bats-support/load'
load '../test_helper/bats-assert/load'
load '../helpers'

setup() {
    upgrade_gate_setup binary
    LEADER="${FAKE_OE_ROOT}/sites/docker-leader"
    COMPLETED="${FAKE_OE_ROOT}/sites/docker-completed"
    swarm_boot_setup
    # A leader file older than LEADER_TIMEOUT (300s), so the next boot takes over.
    date +%s > "$LEADER"
    touch -d '1 hour ago' "$LEADER"
}

# Writes a copy of SWARM_BOOT whose rm runs <rm_body> for the takeover's rm (the
# one that names docker-initiated) and is the real rm otherwise. Two followers
# can take over at once, and BusyBox rm -f then exits non-zero for the one whose
# files are already gone. The stub makes that deterministic.
# Usage: takeover_boot <rm_body>
takeover_boot() {
    TAKEOVER_BOOT="${BATS_TEST_TMPDIR}/takeover-boot.bash"
    awk -v stub="rm() { if [[ \"\$*\" == *docker-initiated* ]]; then $1; else command rm \"\$@\"; fi; }" '{ print } /^sleep\(\) / { print stub }' "$SWARM_BOOT" > "$TAKEOVER_BOOT"
    # Without its anchor line the stub never goes in and every case here passes against the real rm (#221).
    grep -q '^rm() { if' "$TAKEOVER_BOOT" || { echo "takeover_boot: no sleep() line in SWARM_BOOT to put the rm stub after" >&2; return 1; }
}

@test "binary swarm takeover: an rm that fails after the files are gone still takes the lock and boots (#206)" {
    takeover_boot 'command rm "$@"; return 1'
    run bash "$TAKEOVER_BOOT"
    assert_success
    assert_output --partial "Current leader appears stale, attempting to take over..."
    assert_output --partial "This instance is the docker-leader (AUTHORITY=yes)"
    assert_output --partial "BOOTED AUTHORITY=yes"
    assert_file_exists "$COMPLETED"
}

@test "binary swarm takeover: an rm that fails and removes nothing leaves a follower that still boots (#206)" {
    takeover_boot 'return 1'
    # The stale file stays, so every takeover in the wait loop fails the same way; a short wait keeps the case quick.
    LEADER_WAIT_TIMEOUT=30 run bash "$TAKEOVER_BOOT"
    assert_success
    assert_output --partial "Current leader appears stale, attempting to take over..."
    assert_output --partial "This instance is a follower (AUTHORITY=no)"
    assert_output --partial "BOOTED AUTHORITY=no"
    refute_output --partial "AUTHORITY=yes"
    assert_file_exists "$LEADER"
}
