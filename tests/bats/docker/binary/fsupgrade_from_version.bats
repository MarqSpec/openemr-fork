# BATS: binary fsupgrade scripts start the SQL upgrade from their priorOpenemrVersion (#155)
#
# Each fsupgrade runs sql_upgrade.php from the version before it. It used to
# set that version with a sed on sql_upgrade.php's source; when the line it
# matched changed, the sed matched nothing and every fsupgrade replayed the
# whole SQL upgrade chain. The scripts now pass --from, which sql_upgrade.php
# reads in CLI mode. These cases run each script with real php against a
# sql_upgrade.php made of the real file's CLI argument parsing.

load '../test_helper/bats-support/load'
load '../test_helper/bats-assert/load'
load '../helpers'

OE_PATH=/var/www/localhost/htdocs/openemr

setup() {
    UPGRADE_DIR="$(get_script_dir binary)/upgrade"
    SQL_UPGRADE="$(get_repo_root)/sql_upgrade.php"
    FAKE_ROOT="${BATS_TEST_TMPDIR}/openemr"
    STUBS="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${FAKE_ROOT}/sites/default" "${STUBS}"
    # su-exec runs its command as the given user; here, as this one.
    printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "${STUBS}/su-exec"
    printf '#!/usr/bin/env bash\nexit 0\n' > "${STUBS}/chown"
    chmod +x "${STUBS}/su-exec" "${STUBS}/chown"
}

# sql_upgrade.php's own CLI block, then a report of what it parsed and the
# site the fsupgrade script chose, in place of the upgrade itself.
fake_sql_upgrade() {
    {
        echo '<?php'
        awk '/^\$cliFromVersion = null;/,/^}/' "${SQL_UPGRADE}"
        # shellcheck disable=SC2016  # PHP variables, not shell ones
        printf '%s\n' 'echo "from=" . ($cliFromVersion ?? "none") . " site=" . ($_GET["site"] ?? "none") . "\n";'
    } > "${FAKE_ROOT}/sql_upgrade.php"
}

# Usage: run_fsupgrade <path to fsupgrade-N.sh>
run_fsupgrade() {
    sed "s@${OE_PATH}@${FAKE_ROOT}@g" "$1" > "${BATS_TEST_TMPDIR}/fsupgrade.sh"
    PATH="${STUBS}:${PATH}" run bash "${BATS_TEST_TMPDIR}/fsupgrade.sh"
}

@test "binary sql_upgrade.php still reads --from and starts the upgrade from it" {
    run grep -c "str_starts_with(\$arg, '--from=')" "${SQL_UPGRADE}"
    assert_output "1"
    # shellcheck disable=SC2016  # a literal PHP line, not a shell expansion
    run grep -c '\$form_old_version = \$cliFromVersion' "${SQL_UPGRADE}"
    assert_output "1"
}

@test "binary no fsupgrade script edits sql_upgrade.php with sed to set its start version" {
    run grep -l 'sed .*form_old_version\|form_old_version.*sed' "${UPGRADE_DIR}"/fsupgrade-*.sh
    assert_failure
    # shellcheck disable=SC2016  # the literal text the scripts carry
    run grep -L -- '--from="${priorOpenemrVersion}"' "${UPGRADE_DIR}"/fsupgrade-*.sh
    assert_output ""
}

@test "binary each fsupgrade runs sql_upgrade.php for its site from its priorOpenemrVersion" {
    command -v php >/dev/null || skip "php is not installed"
    fake_sql_upgrade
    local script prior
    for script in "${UPGRADE_DIR}"/fsupgrade-*.sh; do
        prior=$(sed -n 's/^priorOpenemrVersion="\(.*\)"$/\1/p' "${script}")
        [[ -n "${prior}" ]] || fail "${script##*/} sets no priorOpenemrVersion"
        run_fsupgrade "${script}"
        assert_success
        assert_output --partial "from=${prior} site=default"
        refute [ -e "${FAKE_ROOT}/TEMPsql_upgrade.php" ]
    done
}
