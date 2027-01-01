# Provenance

This repository is the `keychain-secrets` capsule of
[kattakath/nix-config](https://github.com/kattakath/nix-config), lifted out as a flake on
2026-12-31 (the lego-flakes Phase 1 plan, Task 10). Before that it was the standalone
`kattakath/nix-keychain-secrets` flake, which nix-config absorbed as a capsule (its ADR-002).

| Here | Was, in the capsule's directory |
|---|---|
| `modules/home/client.nix` | `module.nix` |
| `lib/*.nix` | the capsule's top-level data files (`bindings.nix`, `cli-contract.nix`, the patterns, …) |
| `packages/`, `checks/`, `tests/` | the same directories |
| `flake.nix` `packages` and `checks` | `flake-module.nix` |

What changed in the lift:

- Import paths, for the new layout.
- A new output, `lib.cliContract`: the contract as plain data. The `keychain-secrets-contract`
  check pins it to the copy rendered beside `bin/secret`.
- nix-config kept its guard-parity check at the lift: the guard it compared with this contract
  still lived in another repository.
- No option lost its default: every default here is generic (paths under `$HOME`, the backend
  off, the free-tier cap), and no personal fact or decision has a default (R1).

`plugins/totp/` came from kattakath/skills' `plugins/totp` (version 1.2.4 there, 2.0.0 here)
in the plan's Task 11. The guard and its contract now ship from one repository, so nix-config's
guard-parity check became this repo's `totp-guard-contract`. skills' history keeps the
plugin's commits before the move.

nix-config's own history keeps the commits before the lift; the policy record is its
`docs/secrets-and-keychain.md`.
