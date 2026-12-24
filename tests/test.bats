#!/usr/bin/env bats

# Bats is a testing framework for Bash
# Documentation https://bats-core.readthedocs.io/en/stable/
# Bats libraries documentation https://github.com/ztombol/bats-docs

# For local tests, install bats-core, bats-assert, bats-file, bats-support
# And run this in the add-on root directory:
#   bats ./tests/test.bats
# To exclude release tests:
#   bats ./tests/test.bats --filter-tags '!release'
# For debugging:
#   bats ./tests/test.bats --show-output-of-passing-tests --verbose-run --print-output-on-failure

setup() {
  set -eu -o pipefail

  # Override this variable for your add-on:
  export GITHUB_REPO=ddev/ddev-ibexa-cloud

  TEST_BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
  export BATS_LIB_PATH="${BATS_LIB_PATH}:${TEST_BREW_PREFIX}/lib:/usr/lib/bats"
  bats_load_library bats-assert
  bats_load_library bats-file
  bats_load_library bats-support

  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." >/dev/null 2>&1 && pwd)"
  export PROJNAME="test-$(basename "${GITHUB_REPO}")"
  mkdir -p ~/tmp
  export TESTDIR=$(mktemp -d ~/tmp/${PROJNAME}.XXXXXX)
  export DDEV_NONINTERACTIVE=true
  export DDEV_NO_INSTRUMENTATION=true
  export CI=true
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1 || true
  cd "${TESTDIR}"
  run ddev config --project-name="${PROJNAME}" --project-tld=ddev.site
  assert_success

  cp -r ${DIR}/tests/testdata/.platform.app.yaml ${DIR}/tests/testdata/.platform ${TESTDIR}

  run ddev start -y
  assert_success
}

pull_health_checks() {
  # set -x
  rm -rf ${TESTDIR}/var/encore/*
  run ddev pull ibexa-cloud -y
  assert_success
  run ddev mysql -e 'SELECT COUNT(*) from dummy_table;'
  assert_success
  assert_line --index 1 "3"
  ddev mutagen sync
  assert_file_exist "${TESTDIR}/var/encore/ibexa.richtext.config.manager.js"
}

push_health_checks() {
  # set -x
  # Add a new value into local database so we can test it arrives in push environment
  run ddev mysql -e "INSERT INTO dummy_table VALUES(9999, 'dummy-name', 22);"
  assert_success
  run ddev mysql -e "SELECT name FROM dummy_table WHERE id=9999;"
  assert_success
  assert_output --partial "dummy-name"
  # The push environment is auto-paused when idle; the provider's auth_command only
  # resumes it during `ddev push`, but we access it directly below before that.
  run ddev exec "IBEXA_CLI_NO_INTERACTION=1 ibexa_cloud environment:resume -p ${IBEXA_PROJECT} -e push 2>/dev/null || true"
  assert_success
  # make sure it doesn't already exist upstream
  run ddev ibexa_cloud db:sql -p ${IBEXA_PROJECT} -e push -- 'DROP TABLE IF EXISTS dummy_table;'
  assert_success
  run ddev ibexa_cloud db:sql -p ${IBEXA_PROJECT} -e push -- 'SHOW TABLES like "dummy_table";'
  assert_success

  # Add a spare file into local mount so we can test it arrives in push
  run ddev ibexa_cloud ssh -p ${IBEXA_PROJECT} -e push -- rm -f var/encore/files-push-test.txt
  assert_success
  # Verify that it doesn't exist to start with
  run ddev ibexa_cloud ssh -p ${IBEXA_PROJECT} -e push -- ls var/encore/files-push-test.txt
  assert_failure
  touch ${TESTDIR}/var/encore/files-push-test.txt
  ddev mutagen sync

  run ddev push ibexa-cloud --environment=IBEXA_ENVIRONMENT=push -y
  assert_success
  # Verify that our new record now exists
  run ddev ibexa_cloud db:sql -p ${IBEXA_PROJECT} -e push -- 'SELECT name FROM dummy_table WHERE id=9999;'
  assert_output --partial dummy-name
  # Verify the new file exists
  run ddev ibexa_cloud ssh -p ${IBEXA_PROJECT} -e push -- ls var/encore/files-push-test.txt
  assert_success
}

teardown() {
  set -eu -o pipefail
  ddev delete -Oy ${PROJNAME} >/dev/null 2>&1
  if [ -n "${GITHUB_ENV:-}" ]; then
    [ -e "${GITHUB_ENV:-}" ] && echo "TESTDIR=${HOME}/tmp/${PROJNAME}" >> "${GITHUB_ENV}"
  else
    [ "${TESTDIR}" != "" ] && rm -rf "${TESTDIR}"
  fi
}

@test "install from directory" {
  set -eu -o pipefail
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success

  run ddev config --web-environment=IBEXA_CLI_TOKEN=${IBEXA_CLI_TOKEN},IBEXA_PROJECT=${IBEXA_PROJECT},IBEXA_ENVIRONMENT=pull
  assert_success

  run ddev restart -y
  assert_success

  echo "# pull health checks" >&3
  pull_health_checks

  echo "# push health checks" >&3
  push_health_checks
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${GITHUB_REPO}"
  assert_success

  run ddev config --web-environment=IBEXA_CLI_TOKEN=${IBEXA_CLI_TOKEN},IBEXA_PROJECT=${IBEXA_PROJECT},IBEXA_ENVIRONMENT=pull
  assert_success

  run ddev restart -y
  assert_success

  echo "# pull health checks" >&3
  pull_health_checks

  echo "# push health checks" >&3
  push_health_checks
}
