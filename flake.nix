{
  description = "Keychain-backed secrets CLI and totp as a lego";

  inputs = {
    repo-kit.url = "github:ismailkattakath/repo-kit";
    # One nixpkgs and one flake-parts for the whole fleet: follow the kit's.
    nixpkgs.follows = "repo-kit/nixpkgs";
    flake-parts.follows = "repo-kit/flake-parts";
    # Only the checks use it (they evaluate the module in a throwaway home-manager config).
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    inputs@{ flake-parts, repo-kit, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      { lib, ... }:
      let
        # The CLI contract (lib/cli-contract.nix) as plain data, no pkgs: the same attrset
        # lib/bindings.nix renders to share/keychain-secrets/contract.json beside `secret`.
        # Exported so a consumer's checks (a guard that must not copy a contract value) read
        # the one copy.
        cliContract = import ./lib/cli-contract.nix {
          servicePattern = import ./lib/service-pattern.nix;
          envPattern = import ./lib/env-pattern.nix;
          reservedPrefixes = import ./lib/reserved-prefixes.nix;
          clipboard = import ./lib/clipboard.nix;
        };
      in
      {
        imports = [ repo-kit.flakeModules.default ];

        # The client role: a home-manager module (programs.secrets) that installs the CLIs
        # and writes the every-shell loader. A PLAIN PATH, never a flake-parts
        # `flake.modules.*` deferredModule: that merge wraps it in `{ imports = [ … ]; }`,
        # which reorders `home.packages` and changes the consumer's system derivation
        # (measured in nix-config). It uses the consumer's pkgs.
        flake.homeModules.client = ./modules/home/client.nix;

        flake.lib = { inherit cliContract; };

        repoKit = {
          name = "nix-secrets";
          license = {
            spdx = "MIT";
            year = "2026";
            holder = "Ismail Kattakath";
          };
          # .github/dependabot.yml is on by default; add ecosystems or directories through
          # repoKit.dependabot's other options BEFORE `nix run .#write-files`.
          gitignore.enable = true;
          # .claude/settings.json with the fleet's attribution block; add keys via claude.settings.
          claude.enable = true;
          # The repo-shape check: CLAUDE.md, the attribution block, LICENSE, the shared CI jobs
          # in .github/workflows, and kattakath/.github pins no more than one release behind.
          shape.enable = true;
          # The thin callers stay as `init` copied them: permissions, triggers, guards and secrets
          # match repo-kit's template; pins, comments and per-repo inputs may differ.
          shape.callers = [
            "arm-dependabot.yml"
            "status-labels.yml"
            "update-flake-lock.yml"
          ];
        };

        perSystem =
          { pkgs, ... }:
          let
            # DARWIN-ONLY: every path in these CLIs shells out to /usr/bin/security. The gate
            # is INSIDE each output, never around the whole perSystem body: gating the body on
            # `pkgs` makes the module's shape depend on `pkgs` (measured: infinite recursion
            # querying _module.args).
            isDarwin = pkgs.stdenv.hostPlatform.isDarwin;

            # The CLIs, built here AND in modules/home/client.nix from the same files and the
            # same arguments, so the flake packages and the home-manager install are the SAME
            # derivations.
            indexService = import ./lib/index-service.nix;
            indexGrammar = import ./lib/index-grammar.nix;
            freeTierVersions = import ./lib/free-tier-versions.nix;
            keychainWrite = import ./lib/keychain-write.nix;
            b = pkgs.callPackage ./lib/bindings.nix { };
            inherit (b) servicePattern;
            set-secret = pkgs.callPackage ./packages/set-secret.nix {
              inherit
                indexService
                indexGrammar
                keychainWrite
                ;
              inherit (b) servicePattern envPattern fence;
            };
            pb-conceal = pkgs.callPackage ./packages/pb-conceal.nix { };
            secret = pkgs.callPackage ./packages/secret.nix {
              inherit
                set-secret
                pb-conceal
                indexService
                indexGrammar
                keychainWrite
                ;
              inherit (b)
                servicePattern
                envPattern
                fence
                clipboard
                contractJson
                ;
            };
            # Config-free by design (see the package header), so the module installs these
            # exact derivations.
            backend = pkgs.callPackage ./packages/secrets-backend.nix {
              inherit
                set-secret
                secret
                indexService
                indexGrammar
                freeTierVersions
                ;
            };
            inherit (backend)
              secrets-status
              secrets-rehydrate
              secrets-push
              secrets-resolve
              ;
            totp = pkgs.callPackage ./packages/totp.nix {
              inherit secret pb-conceal;
              inherit (b) clipboard;
            };
            module = ./modules/home/client.nix;
            # The lego's Claude Code marketplace (.claude-plugin + plugins/), as ONE store path
            # a consumer registers as a directory marketplace. Only those two trees: a change
            # anywhere else in the repo does not move it.
            marketplaceSrc = lib.fileset.toSource {
              root = ./.;
              fileset = lib.fileset.unions [
                ./.claude-plugin
                ./plugins
              ];
            };
            totpPlugin = "${marketplaceSrc}/plugins/totp";
          in
          {
            repoKit = {
              devPackages = [ pkgs.git ];
              requiredBins = [ "git" ];
            };

            # `pb-conceal` is deliberately NOT exported: it reaches a host through the module's
            # `home.packages`, and the `-clis` check below still builds it.
            # `marketplace` is system-independent data, so it exists on every system.
            packages = {
              marketplace = pkgs.runCommandLocal "nix-secrets-marketplace" { } ''
                cp -R ${marketplaceSrc} "$out"
              '';
            }
            // lib.optionalAttrs isDarwin {
              inherit
                set-secret
                secret
                secrets-status
                secrets-rehydrate
                secrets-push
                secrets-resolve
                totp
                ;
            };

            checks =
              lib.optionalAttrs isDarwin {
                keychain-secrets-module = import ./checks/module-evaluates.nix {
                  inherit (inputs) home-manager;
                  inherit pkgs module;
                };

                # Every CLI, built: each is a writeShellApplication, so building it runs
                # shellcheck over its script.
                keychain-secrets-clis = pkgs.runCommand "keychain-secrets-clis" { } ''
                  for bin in ${secret}/bin/secret ${set-secret}/bin/set-secret \
                             ${pb-conceal}/bin/pb-conceal \
                             ${secrets-status}/bin/secrets-status ${secrets-rehydrate}/bin/secrets-rehydrate \
                             ${secrets-push}/bin/secrets-push ${secrets-resolve}/bin/secrets-resolve \
                             ${totp}/bin/totp; do
                    test -x "$bin"
                  done
                  echo ok > "$out"
                '';

                # The backend options are INERT for activation, and the loader is
                # byte-identical to a config that never heard of a backend when
                # backend.type = "none".
                keychain-secrets-backend-inert = import ./checks/backend-inert.nix {
                  inherit (inputs) home-manager;
                  inherit pkgs module;
                };

                # tests/*.sh need a login Keychain (a real session), so they are LINTED here.
                keychain-secrets-real-keychain-lint = import ./checks/real-keychain-lint.nix {
                  inherit pkgs;
                  script = ./tests/real-keychain.sh;
                };
                keychain-secrets-grammar-lint = import ./checks/grammar-lint.nix {
                  inherit pkgs indexService;
                  script = ./tests/grammar.sh;
                };
              }
              # Need no Keychain and no macOS: they run on the Linux CI legs too.
              // {
                # The totp plugin's guard and entry suites (plugins/totp/tests/run.sh).
                totp-cases = import ./checks/totp-cases.nix {
                  inherit pkgs;
                  plugin = totpPlugin;
                };
                # The plugin's guard reads this lego's contract, never a copy (eval time).
                totp-guard-contract = import ./checks/totp-guard-contract.nix {
                  inherit pkgs lib;
                  contract = cliContract;
                  plugin = totpPlugin;
                };
                keychain-secrets-grammar-parse = import ./checks/grammar-parse.nix {
                  inherit pkgs indexGrammar indexService;
                  # The emitted loader, from a throwaway home-manager config. Darwin pkgs on
                  # every system: the loader text holds no store path, so this is evaluation only.
                  loader =
                    (inputs.home-manager.lib.homeManagerConfiguration {
                      pkgs = inputs.nixpkgs.legacyPackages.aarch64-darwin;
                      modules = [
                        module
                        {
                          home.username = "tester";
                          home.homeDirectory = "/home/tester";
                          home.stateVersion = "24.05";
                          programs.secrets.enable = true;
                        }
                      ];
                    }).config.home.file.".config/secrets/loader.sh".text;
                  clis = [
                    "${set-secret}/bin/set-secret"
                    "${secret}/bin/secret"
                    "${secrets-status}/bin/secrets-status"
                    "${secrets-rehydrate}/bin/secrets-rehydrate"
                    "${secrets-push}/bin/secrets-push"
                    "${secrets-resolve}/bin/secrets-resolve"
                  ];
                };
                # secrets-status / -rehydrate / -push against stub gcloud + security: every
                # DRIFT verdict and the push cap.
                keychain-secrets-backend-cli = import ./checks/backend-cli.nix {
                  inherit
                    pkgs
                    secrets-status
                    secrets-rehydrate
                    secrets-push
                    indexService
                    ;
                };
                # `set-secret --remove` against a stub security + fake $HOME: the reader scan.
                keychain-secrets-rm-reader-scan = import ./checks/rm-reader-scan.nix {
                  inherit pkgs set-secret indexService;
                };
                # `totp` (RFC 6238 vectors, every verb) against stub secret + pb-conceal + pbpaste.
                keychain-secrets-totp-cli = import ./checks/totp-cli.nix {
                  inherit pkgs servicePattern;
                  inherit (b) contract;
                  totpPackage = pkgs.callPackage ./packages/totp.nix {
                    secret = null;
                    pb-conceal = null;
                    inherit (b) clipboard;
                  };
                };
                # The rendered contract.json is exactly lib/cli-contract.nix, sits beside
                # bin/secret in the SAME store path, and its fence data is non-empty. The
                # last line also pins `lib.cliContract` (the export) to the rendered copy.
                keychain-secrets-contract =
                  pkgs.runCommand "keychain-secrets-contract" { nativeBuildInputs = [ pkgs.jq ]; }
                    ''
                      f=${secret}/share/keychain-secrets/contract.json
                      test -x ${secret}/bin/secret
                      jq -e '.schema == 1 and (.reservedPrefixes | length > 0) and (.secret.fencedVerbs | length > 0)
                             and (.totp.internalVerbs | length > 0) and (.totp.humanOnlyFlags | length > 0)
                             and .totp.execEnv == "TOTP"' "$f" >/dev/null
                      [ "$(jq -S . "$f")" = "$(jq -S . ${b.contractJson})" ]
                      [ "$(jq -S . "$f")" = "$(jq -S . ${pkgs.writeText "cli-contract.json" (builtins.toJSON cliContract)})" ]
                      echo ok > "$out"
                    '';
              };
          };
      }
    );
}
