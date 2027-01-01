# totp-guard-contract: the totp plugin's guard builds on THIS lego's contract (lib.cliContract,
# the data rendered to contract.json beside `secret`), never a copy of it. The legs of
# the guard-parity check nix-config ran before the plugin moved here, read from `self` at eval time:
#   (a) the guard exists;
#   (b) it resolves share/keychain-secrets/contract.json next to `secret` and insists on a
#       /nix/store realpath;
#   (c) it holds NO quoted copy of a reserved or no-export prefix, totp flag, internal verb or
#       the exec env name; `oathtool`, a by-design literal, is the scan's positive control;
#   (d) the plugin's fixture equals the contract.
# nix-config's totp-guard-pinned builds this at its pin and also pins contract.json's hash.
{
  pkgs,
  lib,
  contract,
  plugin,
}:
let
  guardFile = "${plugin}/scripts/totp-guard.js";
  guard = if builtins.pathExists guardFile then builtins.readFile guardFile else "";
  fixtureFile = "${plugin}/tests/fixtures/contract.json";
  quoted =
    x:
    lib.any (q: lib.hasInfix "${q}${x}${q}" guard) [
      "\""
      "'"
      "`"
    ];
  forbidden = lib.unique (
    builtins.attrNames contract.reservedPrefixes
    ++ contract.noExportPrefixes
    ++ lib.flatten (builtins.attrValues contract.totp.flags)
    ++ contract.totp.internalVerbs
    ++ [ contract.totp.execEnv ]
  );
  legs = [
    {
      name = "plugins/totp/scripts/totp-guard.js exists";
      ok = guard != "";
    }
    {
      name = "the guard builds the contract path share/keychain-secrets/contract.json";
      ok = lib.hasInfix "\"keychain-secrets\"" guard && lib.hasInfix "\"contract.json\"" guard;
    }
    {
      name = "the guard insists on a /nix/store realpath for the contract";
      ok = lib.hasInfix "startsWith(\"/nix/store/\")" guard;
    }
    {
      name = "scan control: the by-design literal oathtool IS seen quoted in the guard";
      ok = quoted "oathtool";
    }
    {
      name = "the plugin fixture equals lib.cliContract";
      ok =
        builtins.pathExists fixtureFile
        &&
          builtins.fromJSON (builtins.readFile fixtureFile) == builtins.fromJSON (builtins.toJSON contract);
    }
  ]
  ++ map (x: {
    name = "the guard holds no quoted copy of contract value ${x}";
    ok = !(quoted x);
  }) forbidden;
  bad = builtins.filter (l: !l.ok) legs;
in
pkgs.runCommand "totp-guard-contract" { } ''
  ${lib.concatMapStrings (
    l: "echo ${lib.escapeShellArg "${if l.ok then "ok  " else "FAIL"} ${l.name}"}\n"
  ) legs}
  ${
    if bad == [ ] then
      ''echo ok > "$out"''
    else
      ''
        echo "totp-guard-contract: ${toString (builtins.length bad)} leg(s) failed. A contract value moved in lib/cli-contract.nix, or the guard copied one; make the guard read contract.json and regenerate tests/fixtures/contract.json." >&2
        exit 1
      ''
  }
''
