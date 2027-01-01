# The totp plugin's own suites (plugins/totp/tests/run.sh: guard-cases.js + entry-cases.sh), in
# the sandbox. The guard trusts a contract only under /nix/store, and a build cannot add to the
# store, so `fixtures` (one derivation) writes the fixture `secret` packages and the cases read
# them from its store path (TOTP_GUARD_FIXTURES). entry-cases.sh needs a store executable
# to stand for `secret`: coreutils' `true` (TOTP_TEST_STORE_EXE). Runs on every system: the
# guard is node reading files, the entries are POSIX sh.
{ pkgs, plugin }:
let
  fixtures = pkgs.runCommand "totp-guard-fixtures" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    mkdir -p "$out"
    node ${plugin}/tests/guard-cases.js --make-fixtures "$out"
  '';
in
pkgs.runCommand "totp-cases"
  {
    nativeBuildInputs = [
      pkgs.nodejs
      pkgs.python3
      pkgs.bash
      pkgs.coreutils
    ];
  }
  ''
    export HOME=$TMPDIR
    export TOTP_GUARD_FIXTURES=${fixtures}
    export TOTP_TEST_STORE_EXE=${pkgs.coreutils}/bin/true
    cp -R ${plugin} plugin
    chmod -R u+w plugin
    patchShebangs plugin/tests plugin/scripts >/dev/null
    bash plugin/tests/run.sh | tee "$out"
  ''
