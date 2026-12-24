# Clockgrove for Godot: contributor and agent instructions

These rules apply to human and agent contributors alike. [README.md](README.md) says what this repository is and how to run it.

## This repository is public

- Never commit credentials, tokens, personal data or private source, and never put them in an issue, a pull request or a log you publish. A local world's ready line carries credentials: parse it, never print it. Use synthetic values in tests and reproductions.
- File every issue with Pendulum's `pendulum file-issue` (the `pendulum-file` skill): it sets the native issue type (`Feature`, `Task` or `Bug`) and exactly one of `P0`, `P1`, `P2`, refuses an issue without both and verifies both once filed.
- Everything committed here is published under the MIT licence; [REUSE.toml](REUSE.toml) gives every file its licence and copyright, and `reuse lint` checks it. Code or data that is not original work of this project needs an annotation there naming its source and licence.

## A client, nothing upstream

- This repository is a client of [Clockgrove](https://github.com/clockgrove/clockgrove): the Godot add-on in `addons/clockgrove/`, its conformance adapter and its live journey. It never holds engine code, engine tests or world rules.
- The engine never depends on this repository. Nothing here may be needed by the engine to build, test or run, and nothing moves out of the engine for this client.
- Tests here prove the add-on's behaviour. A test that proves what the engine does belongs in the engine.
- A change adds no entry to a file that unrelated changes also add to when the item can carry it itself. A list that must exist is sorted and checked against what it lists.

## Pin Clockgrove by package version

- Clockgrove comes only from npm, like any third party. `package.json` holds each Clockgrove package (`clockgrove`, `@clockgrove/client`) and the `wrangler` peer at one exact version, with no ranges, and `pnpm-lock.yaml` locks them. Never point at a git commit, a branch or an engine checkout.
- The packages move like any dependency, and Dependabot proposes their updates. Move them in their own pull request, with the fixes they need ([CONTRIBUTING.md](CONTRIBUTING.md), "Moving the Clockgrove packages").
- Node.js and pnpm follow the packages: `mise.toml`, `engines` in `package.json` and the workflows' `node-version` must satisfy what they need.

## Built from the specification, through the protocol only

- The add-on is written from the engine's [scene protocol specification](https://github.com/clockgrove/clockgrove/blob/main/docs/protocols/scene-protocol.md), not ported from the engine's TypeScript SDK. When the add-on and the specification disagree, fix the add-on; when the specification is unclear or disagrees with the engine, raise it as an issue on the engine.
- The add-on talks to a world only over the scene socket and the HTTP routes the specification lists. Nothing in this repository imports or runs engine source, except the published packages' entry points: the conformance runner (`clockgrove-conformance` from `@clockgrove/client`) and the local world (`clockgrove world dev` from `clockgrove`).
- Use what Godot provides (WebSocketPeer, HTTPRequest, JSON, Timer) and maintained, pinned tools before writing your own. The protocol state machine and the strict decoder are this repository's own code because nothing else implements them.
- No backward compatibility before 1.0: when the protocol changes, change the add-on in place, with no shim for an older engine.

## Tests

- Keep only tests that prove a behaviour a game or a player relies on, through the real path, with no duplicate coverage. Today that is the engine's conformance suite (through `conformance/adapter.gd`), the add-on's unit tests (`tests/unit/`) for the rules the suite drives below (the connection-ticket exchange and the socket's renewal), and the live journey (`tests/live/`).
- Pull requests run the fast tier in `.github/workflows/ci.yml`: `reuse lint`, `bash scripts/gdscript-check.sh` (lint, format and the unit tests) and the conformance suite. The live journey needs PostgreSQL and runs in `.github/workflows/live.yml`: nightly, on dispatch, and on a pull request labelled `live`.
- Godot is the version `scripts/godot.sh` pins, checked against the SHA-512 Godot publishes; CI and local runs use the same script. gdtoolkit is the version `scripts/gdscript-check.sh` pins.
- Pin every GitHub Action by its full commit SHA, with its version in a comment, on the engine's runner image (`ubuntu-26.04`).
- Never use `pgrep -f` or `pkill -f`.
