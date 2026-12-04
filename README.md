# Clockgrove for Godot

**A Godot 4 add-on that connects your game to a [Clockgrove](https://github.com/clockgrove/clockgrove) world: a live, persistent simulation your game draws and talks to, without writing the network protocol yourself.**

A Clockgrove world keeps running whether or not anyone is watching. Rain fills the water bowl. An inhabitant gets wet, gets hungry, walks to the feeder. Every one of those facts comes from a deterministic simulation and is written to a journal, with its cause. The world decides what each player may see and sends it as a scene: the spaces, the spatial frames, the entities and their poses, what each one is doing.

This add-on is the Godot side of that connection. It keeps the world's current scene in step with the server, tells your game when it changes, and sends the player's commands back. Drawing the scene is your game's job.

## What you get

- **`ClockgroveClient`**, a node you add to your scene tree. Give it the world's address, the space to observe and a function that returns a fresh token from your game's sign-in.
- **The committed scene.** The client applies the world's snapshots and patches in revision order, buffers patches that arrive out of order, asks for what it missed, and only ever shows you a complete scene. `client.scene` is that scene as a Dictionary; `client.revision` is its revision.
- **One status signal.** `status_changed(status, scene)` reports `connecting`, `ready` and `recovering`, and the final statuses `unavailable`, `authorization_lost` and a compatibility code such as `unsupported_protocol_version`. A dropped connection reconnects on its own with backoff and keeps the last scene on screen meanwhile.
- **Commands.** `say(actor_id, text)` and `influence(object_id, resource_kind, expected_revision)` send the protocol's exact HTTP requests and return the world's receipt or its refusal code.
- **Tokens you control, tickets on the socket.** The client never keeps a token. For each connect and reconnect it calls your function and exchanges the token for a short-lived connection ticket (`POST /v1/connection-tickets`), then opens the scene socket with only that ticket; the token never goes in the socket's URL or subprotocols. It retries a busy or unreachable exchange as the protocol says, reconnects with a fresh token and ticket 5 s before the token's authentication expires, and reports `authorization_lost` when the world refuses the token. It also calls your function before every command.
- **Strict decoding.** Every frame is checked against the protocol: an unknown field, a newer protocol version or a broken patch stops the scene rather than showing something half-understood.
- **Proven against the engine's own tests.** The engine's client conformance suite runs against this add-on on every pull request, and a nightly journey connects it to a real local world.

## How it fits

```text
 your world pack ──▶  Clockgrove engine  ◀── scene protocol ──▶  clockgrove/threejs  (browser players)
                      simulation, journal,                       clockgrove/console  (world owners)
                      runtime, AI agents                         this add-on         (Godot games)
```

The engine has no UI. Clients like this one connect to it through its published [scene protocol](https://github.com/clockgrove/clockgrove/blob/main/docs/protocols/scene-protocol.md), and nothing else. This add-on was written from that specification, in GDScript, with no code from the engine. The engine never depends on a client, so you can replace this one, fork it for your game, or write your own.

## Try it

You need [Godot 4.7.2](https://godotengine.org/) (the version this add-on is tested with) and a Clockgrove world to connect to.

1. Copy `addons/clockgrove/` from this repository into your project's `addons/` folder.
2. In Godot, open **Project > Project Settings > Plugins** and enable **Clockgrove**.
3. Connect from any script:

```gdscript
extends Node

var client := ClockgroveClient.new()


func _ready() -> void:
	add_child(client)
	client.status_changed.connect(_on_status)
	var scope := {
		"tenantId": "…", "worldId": "…", "timelineId": "…", "spaceId": "fixture.neighborhood",
	}
	client.connect_world("http://127.0.0.1:8787", scope, _credential)


# Called for each connection-ticket exchange and before every command. It may await.
func _credential() -> String:
	return await MySignIn.current_credential()


func _on_status(status: String, scene: Dictionary) -> void:
	if status == "ready":
		for entity in scene.entities:
			print(entity.objectId, " at ", entity.pose.coordinates)


func greet() -> void:
	var result := await client.say("fixture.keeper", "Good evening")
	if result.has("receipt"):
		print(result.receipt.speech.text)
	else:
		print("refused: ", result.refused)
```

To run a world on your own machine, use the engine's local world: from a checkout of the engine at the commit in [`CLOCKGROVE_COMMIT`](CLOCKGROVE_COMMIT), `node scripts/dev-world.mjs --port 0` starts one and prints a line of JSON with its origin, scope and a player credential. It needs Node.js 24.21.0 and PostgreSQL 18.6 with pgvector 0.8.7; the engine's [development runbook](https://github.com/clockgrove/clockgrove/blob/main/docs/runbooks/development.md#local-world) has the details, and [Develop](#develop) below does all of it from this repository.

## Status

This is early, pre-1.0 software, with no release and no Asset Library entry yet. The add-on covers the scene feed, Say and Influence. It does not yet change the viewed space, ask for selection, conversation or operator detail, or hold private conversations (Talk), and it reports an upgrade the server refused only as a lost connection, since Godot's WebSocket does not expose the refusal's status. Issues are welcome. Pull requests from outside contributors are not accepted before 1.0.

## Find your way around

| Path | What it is |
| --- | --- |
| [`addons/clockgrove`](addons/clockgrove) | The add-on: `ClockgroveClient`, the scene stream, the decoder and the Godot transport |
| [`conformance/adapter.gd`](conformance/adapter.gd) | Drives the add-on for the engine's client conformance suite |
| [`tests/unit`](tests/unit) | Unit tests of the connection-ticket exchange and renewal, run by `scripts/gdscript-check.sh` |
| [`tests/live`](tests/live) | The live journey against a local world |
| [`scripts`](scripts) | The pinned Godot, the pinned engine and the GDScript checks |

## Develop

The repository is itself a Godot project holding the add-on. On Linux x86_64, with [mise](https://mise.jdx.dev/) for Node.js 24.21.0 and pnpm 12.9.1:

```bash
bash scripts/godot.sh --install-only               # the pinned Godot, checked against its SHA-512
mise exec -- bash scripts/clockgrove.sh fetch      # the engine, at the commit this add-on is built against
bash scripts/gdscript-check.sh                     # gdlint, gdformat and the unit tests
mise exec -- node .clockgrove/packages/client/conformance/cli.mjs -- \
  bash scripts/godot.sh --headless --no-header --path . --script res://conformance/adapter.gd
bash scripts/clockgrove.sh toolchain postgresql pgvector
mise exec -- node tests/live/run.mjs               # the live journey against a local world
```

Pull requests run the GDScript checks and the conformance suite. The live journey runs nightly, and on any pull request labelled `live`. [CONTRIBUTING.md](CONTRIBUTING.md) says how to move the engine pin, and [AGENTS.md](AGENTS.md) has the rules for human and agent contributors alike.

## Help, security and licence

- Questions and bugs: [issues](https://github.com/clockgrove/godot/issues).
- Security: report privately, as [SECURITY.md](SECURITY.md) describes.
- Licence: [MIT](LICENSE).
