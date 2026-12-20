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

## Pin the engine by commit

- `CLOCKGROVE_COMMIT` holds the one engine commit this repository is built and tested against; `bash scripts/clockgrove.sh fetch` checks it out into `.clockgrove/` (ignored by Git). Never point at a branch, a tag or a local engine clone, and never edit `.clockgrove/`.
- Move the pin in its own pull request, with the fixes it needs ([CONTRIBUTING.md](CONTRIBUTING.md), "Moving the engine pin").
- The conformance runner is `@clockgrove/client` from npm, at the exact version in `package.json` and `pnpm-lock.yaml`. It moves like any dependency, and Dependabot proposes its updates. The commit pin is for the local world only.
- Node.js and pnpm follow the pinned engine: `mise.toml` and the workflows' `node-version` match its `engines.node`. Run Node through `mise exec --`.

## Built from the specification, through the protocol only

- The add-on is written from the pinned engine's [scene protocol specification](https://github.com/clockgrove/clockgrove/blob/main/docs/protocols/scene-protocol.md), not ported from the engine's TypeScript SDK. When the add-on and the specification disagree, fix the add-on; when the specification is unclear or disagrees with the engine, raise it as an issue on the engine.
- The add-on talks to a world only over the scene socket and the HTTP routes the specification lists. Nothing in this repository imports or runs engine source, except the engine's published entry points: the conformance runner (`clockgrove-conformance` from `@clockgrove/client`) and the local world (`scripts/dev-world.mjs`).
- Use what Godot provides (WebSocketPeer, HTTPRequest, JSON, Timer) and maintained, pinned tools before writing your own. The protocol state machine and the strict decoder are this repository's own code because nothing else implements them.
- No backward compatibility before 1.0: when the protocol changes, change the add-on in place, with no shim for an older engine.

## Tests

- Keep only tests that prove a behaviour a game or a player relies on, through the real path, with no duplicate coverage. Today that is the engine's conformance suite (through `conformance/adapter.gd`), the add-on's unit tests (`tests/unit/`) for the rules the suite drives below (the connection-ticket exchange and the socket's renewal), and the live journey (`tests/live/`).
- Pull requests run the fast tier in `.github/workflows/ci.yml`: `reuse lint`, `bash scripts/gdscript-check.sh` (lint, format and the unit tests) and the conformance suite. The live journey needs PostgreSQL and runs in `.github/workflows/live.yml`: nightly, on dispatch, and on a pull request labelled `live`.
- Godot is the version `scripts/godot.sh` pins, checked against the SHA-512 Godot publishes; CI and local runs use the same script. gdtoolkit is the version `scripts/gdscript-check.sh` pins.
- Pin every GitHub Action by its full commit SHA, with its version in a comment, on the engine's runner image (`ubuntu-26.04`).
- Never use `pgrep -f` or `pkill -f`.
