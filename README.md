# nix-secrets

**Your API keys in every shell — from the macOS login Keychain, not a dotfile.**

A noun-verb CLI (`secret set/reveal/rm/ls/…`) backed by the macOS login Keychain, plus a
home-manager loader that exports your registered secrets into **every** shell — login,
non-login, interactive or not, **including the bash an AI coding agent spawns for its
tools**. Nothing secret (not even the key *names*) is ever written to the Nix store or to
git. No age/GPG key, no `.sops.yaml`, no subscription. `totp` keeps authenticator seeds in
the same store. macOS only: every CLI shells out to `/usr/bin/security`.

## The problem it solves
The usual "secrets in my shell" tricks break for **non-login shells**: a plain
`export FOO=…` in `.zshrc`/`.bash_profile` never reaches `zsh -c` from a Makefile, a VS Code
task, a launchd job, or **an AI agent's Bash tool** — so those processes silently get *zero*
secrets. This wires all four shell entry points (`.zshenv`, `.bash_profile`, `.bashrc`, and
non-interactive bash's only hook, `$BASH_ENV`) to a single loader that reads the Keychain
**once per process tree** (a `__SECRETS_KEYCHAIN_LOADED` sentinel; ~470 ms paid once at the
root) and exports each value to every descendant.

## Use it

```nix
# flake.nix
inputs.nix-secrets = {
  url = "github:kattakath/nix-secrets/stable";   # `stable` = the last green main
  inputs.nixpkgs.follows = "nixpkgs";
  inputs.home-manager.follows = "home-manager";
};

# a home-manager configuration (darwin-gated inside, so a Linux host is a clean no-op)
imports = [ inputs.nix-secrets.homeModules.client ];
programs.secrets.enable = true;
```

- **Outputs:** `homeModules.client` (a plain module path, using your `pkgs`),
  `packages.aarch64-darwin.{secret,set-secret,totp,secrets-status,secrets-rehydrate,secrets-push,secrets-resolve}`,
  and `lib.cliContract`, the CLI contract as plain data for a consumer's own checks.
- **`programs.secrets.loaderRelPath`** is the loader's path under `$HOME`. A nix-darwin host
  can point `launchd.user.envVariables.BASH_ENV` at it, which closes the `$BASH_ENV` gap for a
  bash spawned by a GUI app or a launchd job. `checks/module-evaluates.nix` pins its default.
- **Ordering:** the module writes the three shell-init options at `lib.mkAfter` (= 1500). A
  consumer module that reads a variable the loader exports runs after it (nix-config's
  Bedrock gate uses `lib.mkOrder 1600`, and checks the order on its side).

## Usage

```sh
secret set OPENAI_API_KEY          # hidden prompt (or: secret set KEY value)
secret reveal OPENAI_API_KEY       # PRINT it (last resort; there is no `get`)
secret copy glab:gitlab.com:token  # to the clipboard, concealed + auto-cleared
secret exec GH=gh:github.com:pat-me -- gh pr list   # value only in the child's env
secret fp  GITLAB_TOKEN            # digest + length + mdat, never the value
secret ls                          # list registered names (never values)
secret rm  OPENAI_API_KEY          # delete + unregister; refuses while a reader names it (--force)
secret bind/unbind <KEY> [ENV]     # control whether it becomes ambient at all
secret adopt SOME_KEY              # register an item added outside the CLI
secret load                        # re-load into the CURRENT shell

# pb-conceal is the pasteboard half, usable on its own with any value on stdin:
printf %s "$v" | pb-conceal --clear 45
```

`set-secret` remains as a back-compat alias (`remove-secret` was retired 2026-12-04: use `secret rm`). `set`/`rm`/`adopt`/`bind`/
`unbind`/`load` also update your *current* shell (a bare binary can't touch its parent's
env, so those run as a shell function from the loader).

**There is no `secret get`.** It was removed so that printing a value is always an explicit,
named act (`reveal`) rather than the path of least resistance — and with it the bare
`secret <KEY>` shorthand, which made a *missing verb* silently become a disclosure.

## `totp` — authenticator codes from the same Keychain

`packages/totp.nix`: RFC 6238 codes (SHA-1, 6 digits, 30 s) from setup keys stored **through
`secret`** as `totp:<issuer>:<account>` (`--no-export`: never ambient). The engine is
`oathtool` (nixpkgs `oath-toolkit`). The seed never crosses argv or stdout.

```sh
totp add  <issuer> <account> [--from-clipboard] [--force] [--mirror]  # key: stdin | clipboard | hidden prompt
totp code <issuer> <account> [--print] [--no-clip]          # code -> clipboard (concealed, clears 30s)
totp exec <issuer> <account> -- CMD [ARGS]                  # code in $TOTP; waits if <5s left
totp ls                                                     # "<issuer> <account>" per line
totp rm   <issuer> <account> [--yes]                        # --yes required without a TTY
totp doctor                                                 # oathtool, secret, RFC vector, Keychain
```

- **`add`** accepts base32 in any case with spaces/dashes, or an `otpauth://totp/` URI
  (refused unless SHA1/6/30). It checks the key with `oathtool`, stores it, regenerates a
  code from the **stored** copy and compares (never printed). It does **not** put the key
  back on the clipboard. **`--mirror`** (a human's flag) does: the seed goes to the clipboard,
  concealed, clearing in 45 s, for Passwords.app's *Verification Code* field.
- **Clock:** the internal verbs take the time on argv and refuse one more than 30 s from the
  real clock. `$TOTP_NOW` exists only in the check's `testClock` build, so the installed
  `totp` cannot mint a code for a future period.
- **Values:** every Keychain write goes through `kc_put` (`keychain-write.nix`): `security -i`
  on stdin, so the value never reaches argv. Printable ASCII only: anything else would read
  back hex-encoded, so it is refused before the write. Proven by `tests/real-keychain.sh`
  (run on a real session; linted by `checks.<system>.keychain-secrets-real-keychain-lint`).
- **Names:** `secret`'s SERVICE allows only `[A-Za-z0-9_.:-]` (`service-pattern.nix`), so the
  account is stored with every other byte as `_XX` hex (`_` included, so it reverses):
  `user@example.org` → `totp:example.com:user_40example.org`. You always type, and `ls`
  always prints, the real address. The issuer stays literal (`[A-Za-z0-9.-]`).
- **Exit codes:** `0` ok · `1` runtime failure · `64` usage. `doctor`: `0` healthy, `1` broken.
- **Rejected:** `ykman oath` (the seed lives on the YubiKey, not here); third-party TOTP
  CLIs (each brings a second store for the seed).
- **Test:** `checks.<system>.keychain-secrets-totp-cli` builds this same file against stub
  `secret`/`pb-conceal`/`pbpaste` and runs six RFC 6238 Appendix B vectors plus every verb.
  It is not darwin-gated, so CI's linux leg runs it on every push.
- **Weakest assumption:** the service issues SHA-1/6/30. A site using SHA-256 or 8
  digits is refused when given as a URI, but a bare base32 key carries no parameters, so
  its codes would silently not match.

## How it works

- **Store:** macOS login Keychain (`security` generic passwords), account = `id -un`.
- **Index:** one Keychain item (`__set_secret_index__`) holds the space-separated list of
  managed keys. The grammar — `ENV=SERVICE`, `=SERVICE` (stored but never exported), or a
  bare legacy `SERVICE` — is defined canonically in `packages/set-secret.nix`; `modules/home/client.nix`'s
  loader and `packages/secret.nix` parse it, and **every file that parses it must agree**. Only the
  writers named in `packages/secret.nix`'s header update the index, so an item added out-of-band
  (Keychain Access GUI, raw `security add-generic-password`) is found by a direct read but is
  invisible to `ls` and to the loader until `secret adopt <KEY>` — which registers it and, as
  a bonus, rewrites the item so the CLI is on its ACL (no more per-read auth prompts).
- **Loader:** `~/.config/secrets/loader.sh`, sourced by every shell; loads once per tree via
  an exported sentinel; `SECRETS_DEBUG=1` reports names/lengths/exit codes (never values).
- **Nothing on disk/git:** only the loader *script* lives outside the Keychain; values and
  key names never leave it except into process memory.

## ⚠️ Security model — read this

This deliberately makes your secrets **ambient in every shell**. That means **any process in
the tree — including a compromised dependency or the AI agent itself — can read them via
`env`.** That is the correct trade-off for *laptop / dev API keys* whose whole point is to be
present for your tools. It is **not** a model for high-value secrets, servers, or shared
machines — nix-config runs `agenix` alongside it for those. The full statement, and the two
properties that bound the blast radius, live with the rest of the fleet's secret policy in
[`docs/secrets-and-keychain.md`](https://github.com/kattakath/nix-config/blob/main/docs/secrets-and-keychain.md) § The threat model.

- Values rest only in the Keychain (encrypted at rest) and in process memory.
- First `security` read may trigger a Keychain ACL prompt — allow it once.
- Onboarding a new Mac still needs `secret set …` (or a Keychain restore); a rebuild
  provisions the *loader*, not the secret *values*.

## Tests

`tests/grammar.sh` is a **functional** test of the index grammar against a throwaway
keychain (`SET_SECRET_KEYCHAIN`), and it deliberately is **not** a `nix flake check`
derivation — the build sandbox has no login session and no Keychain, so every assertion
would fail there for reasons unrelated to the code:

```sh
nix shell .#set-secret .#secret -c tests/grammar.sh
```

The gated checks are `checks.aarch64-darwin.keychain-secrets-*` (see `flake.nix`), among
them `-module` (the loader's `$BASH_ENV` wiring and sentinel, on a throwaway home-manager config)
and `-clis` (builds every CLI, which is what runs shellcheck over them).

The Claude Code plugin in `plugins/totp/` (marketplace `nix-secrets`, `.claude-plugin/`) has two
checks on every system: `totp-cases` runs its `tests/run.sh` in the sandbox, reading the
fixture `secret` packages from a store path one derivation builds; `totp-guard-contract`
proves the guard reads `lib.cliContract` and copies none of its values.

## Backend — Secret Manager as the source of truth (ADR-004, off by default)

The Keychain is a **fast local cache**; GCP Secret Manager is the **durable copy** — when you
turn it on. `programs.secrets.backend.type` defaults to `"none"`, and with `"none"`
**nothing changes**: the loader, `home.activation` and the host's drv are byte-identical to the
pre-ADR-004 tree and the four CLIs below are not even installed
(`checks.aarch64-darwin.keychain-secrets-backend-inert` proves both halves).

```nix
programs.secrets.backend.type = "gcp";   # in your USER's home-manager block, not a profile
# backend.project stays null in a public repo — the CLIs read `gcloud config get-value project`
# backend.prefix defaults to "fleet-" (Secret Manager ids allow only [A-Za-z0-9_-])
```

**Push only what cannot be re-issued.** Secret Manager's free tier is **6 active versions per
billing account**; past it, each version costs US$0.06/month. A vendor API key you can re-mint
from its dashboard does not need a durable copy, and neither does a record you can read off a
statement. Master material does: a PGP key, a recovery phrase, the `tofu:state:passphrase`.
`backend.maxVersions` makes that a hard cap rather than advice, and the Claude Code deny list
(nix-config's `modules/home/claude-guardrails.nix`) blocks raw `gcloud secrets create` / `versions add`, so
`secrets-push` is the only writer.

| Command | Does | Network |
|---|---|---|
| `secrets-status [--all] [--offline]` | **exceptions only** by default, then one summary line (`N backed up, all in sync` / `N exceptions, M backed up`). An exception is a **backed-up** item (its secret is in the project listing, or `refs.tsv` holds its ref) that reads `DRIFT`, `local-missing`, `remote-missing` or `unreadable`, or a secret **anywhere in the project** that no Keychain item claims (`remote-only`). **Silent by design:** a Keychain-only item (`keychain-only` — only what cannot be re-issued is pushed), a reference-mode secret, and a secret annotated `keychain=none` by whatever owns it (`no-keychain`; nix-config's `infra/gcp/self-hosted-mcp.nix` marks `tasks-mcp-jwt-signing-key`). `--all` prints every row: run it before wiping a Mac. Values are compared by sha256, never printed, LFs stripped on both sides. **Exit:** `0` none, `2` exceptions, `1` could not check (no session, a failed listing, an `unreadable` secret), `64` usage. `checks.<system>.keychain-secrets-backend-cli` runs it against stub `gcloud`/`security` | yes, unless `--offline` or no backend |
| `secrets-rehydrate [--dry-run]` | pulls every `<prefix>*` secret that carries this store's annotations back into the Keychain **through `set-secret`**, so bindings return too; idempotent — matching values are skipped; reference-mode secrets only land in the manifest; one failed write is named and skipped, and the run exits 1 at the end | yes |
| `secrets-push <SERVICE> [<ACCOUNT>] [--mode cached\|reference] [--ref REF] [--allow-billable]`, `secrets-push --count` | pushes **one** Keychain item: creates the secret if needed, adds a version only when the value changed and **destroys every older one** (keep 1; the `KEEP ONE` loop runs `gcloud secrets versions destroy`), so there is **no rollback** to an earlier value. Records SERVICE/ENV/ACCOUNT/MODE as annotations. Always prints `active versions: N/MAX`: billable (enabled + disabled) versions across the **whole project** once the push is done, counted on what remains after the destroy, so a rotation never raises it. **Refuses**, writing nothing, when N passes `backend.maxVersions` (default: the free tier, bound once in `free-tier-versions.nix`); `--allow-billable` accepts the charge. `--count` prints the line for the project as it stands and writes nothing. The same stub check covers refuse / allow / rotate | yes |
| `secrets-resolve <REF\|ID\|SERVICE>` | prints one value to stdout, nothing else — the `mode = "reference"` runtime helper | yes |

Every one of them **fails loudly and touches nothing** when there is no active `gcloud` SSO
session, when the Secret Manager API is disabled on the project, or when no backend is
configured — and `gcloud` runs with `--quiet` so it can never prompt from inside a script.
**None of them is ever run by activation**: `ast-grep/rules/activation-must-not-touch-secrets.yml`
fails the build on any `home.activation` / `system.activationScripts` text that names them.

**How the two sides map.** A secret's id is `sanitize(<prefix> + SERVICE)` (every character
outside `[A-Za-z0-9_-]` becomes `_`, e.g. `fleet-gh_github_com_pat`), and the exact SERVICE,
ENV binding, account and mode ride on the secret as **annotations** — so rehydrate needs
nothing stored locally to rebuild a fresh Mac. `~/.config/secrets/refs.tsv` (`SERVICE REF
MODE ENV`, 0600, outside Nix and git) caches that mapping and holds any explicit `--ref`
override.

**`mode = "reference"`.** `secrets-push --mode reference SVC` unbinds the item so the value
is no longer ambient; new shells get `$<ENV>_REF=projects/…/secrets/…` instead, and the
consuming tool calls `secrets-resolve "$<ENV>_REF"` when it actually needs the value. A bare
resource name in an agent transcript is a pointer, useless without an SSO identity — this is
now the primary defence for anything log-adjacent; `secret copy` / `pb-conceal` are the second
layer.

**Fresh Mac:** bootstrap → activate → `gcloud auth login` → `secrets-rehydrate` → open a new
shell. Touch ID / ACL prompts on later reads are exactly as before, because the items were
written by the same `set-secret` path.

## When to use something else

| You want… | Use |
|---|---|
| Git-encrypted, multi-machine, or server secrets | [sops-nix](https://github.com/Mic92/sops-nix) / [agenix](https://github.com/ryantm/agenix) |
| Just-in-time, short-lived, team-shared secrets | [1Password CLI](https://developer.1password.com/docs/cli/) (`op run`) |
| Secrets only inside `nix develop` | [agenix-shell](https://github.com/aciceri/agenix-shell) |
| Per-project (not global) env | [direnv](https://direnv.net/) |
| **Global laptop API keys in *every* shell, incl. agent bash, no crypto ceremony** | **this** |

## Prior art declined — why this isn't just `envchain`

`pkgs.envchain` is in the pinned nixpkgs and is the obvious off-the-shelf answer. It does not
fit, for reasons read off its own source rather than recalled — the full citation is the
header comment of `modules/home/client.nix`. In short: envchain's only exec form is
`envchain NAMESPACE CMD [ARG…]`, i.e. **wrapper-scoped**, and the requirement here is *every*
shell including the non-interactive bash an agent spawns per tool call, which nobody gets to
wrap.
