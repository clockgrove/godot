# Contributing to Clockgrove for Godot

Until 1.0, this repository does not accept pull requests from outside contributors: the design is still changing quickly. Issues are welcome, and so are private security reports ([SECURITY.md](SECURITY.md)). The rules below are how the maintainers work, and they will apply to everyone after 1.0.

This repository is licensed under the [MIT License](LICENSE). Contributions are accepted under the MIT License: by opening a pull request you agree that your contribution is licensed under it, and you confirm that you have the right to license it so.

## Before you start

- Set up a checkout with the [Develop](README.md#develop) steps.
- Read [AGENTS.md](AGENTS.md) for the repository rules. They apply to human and agent contributors alike.
- A change to the engine itself, its protocol or its fixture world belongs in [clockgrove/clockgrove](https://github.com/clockgrove/clockgrove), not here.

## Issues

Search the existing issues first. Each issue has a native issue type (`Feature`, `Task` or `Bug`) and, while open, exactly one priority label: `P0`, `P1` or `P2`.

## Pull requests

- Reference the issue the pull request resolves, for example `Fixes #123`, and keep the pull request to that one outcome.
- Run `bash scripts/gdscript-check.sh --write`, then `bash scripts/gdscript-check.sh` and the conformance suite, and the live journey when the change affects the socket, the HTTP commands or decoding (README, "Develop"). Report the commands you ran and their results.
- Never include credentials, secrets, personal data or private source in an issue, a pull request or a commit.

## Moving the engine pin

`CLOCKGROVE_COMMIT` holds one full engine commit SHA. The live journey's local world, locally and in CI, uses that commit, fetched into `.clockgrove/` by `scripts/clockgrove.sh`. To move to a newer engine:

1. Put the new full SHA in `CLOCKGROVE_COMMIT` and run `mise exec -- bash scripts/clockgrove.sh fetch`. If the engine's `package.json` pins another Node.js, the fetch says so: update `mise.toml` and the `node-version` in `.github/workflows/` to match.
2. Read what changed in the engine's `docs/protocols/scene-protocol.md` since the old pin, and in the conformance suite in `@clockgrove/client`'s releases, and change the add-on to match.
3. Run the conformance suite and the live journey (README, "Develop"). If the local world's fixture changed, update the expected entities in `tests/live/journey.gd`.
4. Open one pull request with the pin and its fixes.

The conformance runner is not part of the pin. `@clockgrove/client` moves like any npm dependency: change its exact version in `package.json`, run `mise exec -- pnpm install`, and run the conformance suite. Dependabot proposes these updates. `pnpm-workspace.yaml` exempts Clockgrove's own packages (`@clockgrove/*`, `clockgrove`, `create-clockgrove`) from pnpm's one-day `minimumReleaseAge`, so a new release installs at once; every other package keeps the one-day guard.

## Moving the Godot version

`scripts/godot.sh` pins one Godot release and the SHA-512 of its Linux x86_64 zip. To move to another release, change `GODOT_VERSION` and `GODOT_SHA512` together, taking the hash from the line for `Godot_v<version>_linux.x86_64.zip` in that release's `SHA512-SUMS.txt`, update `config/features` in `project.godot` and the version named in README.md, and run the checks above.

## Security

Report a suspected vulnerability privately, as [SECURITY.md](SECURITY.md) describes, never in a public issue or pull request.
