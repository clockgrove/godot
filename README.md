<img src="assets/icon.png" width="120" height="120" alt="A smiling beaver in a hard hat, holding a mallet">

# Clockgrove for Godot

[![CI](https://github.com/clockgrove/godot/actions/workflows/ci.yml/badge.svg)](https://github.com/clockgrove/godot/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**A Godot 4 add-on that connects your game to a [Clockgrove](https://github.com/clockgrove/clockgrove) world: a live, persistent simulation your game draws and talks to, without writing the network protocol yourself.**

A Clockgrove world keeps running whether or not anyone is watching. Rain fills the water bowl. An inhabitant gets wet, gets hungry, walks to the feeder. Every one of those facts comes from a deterministic simulation and is written to a journal, with its cause. The world decides what each player may see and sends it as a scene: the spaces, the spatial frames, the entities and their poses, what each one is doing.

This add-on is the Godot side of that connection. It keeps the world's current scene in step with the server, tells your game when it changes, and sends the player's commands back. Drawing the scene is your game's job.

## What you get

- **`ClockgroveClient`**, a node you add to your scene tree. Give it the world's address, the space to observe and a function that returns a fresh token from your game's sign-in.
- **The committed scene.** The client applies the world's snapshots and patches in revision order, buffers patches that arrive out of order, asks for what it missed, and only ever shows you a complete scene. `client.scene` is that scene as a Dictionary; `client.revision` is its revision.
- **One status signal.** `status_changed(status, scene)` reports `connecting`, `ready` and `recovering`, and the final statuses `unavailable`, `authorization_lost` and a compatibility code such as `unsupported_protocol_version`. A dropped connection reconnects on its own with backoff and keeps the last scene on screen meanwhile.
- **Commands.** `say(actor_id, text)` and `influence(object_id, resource_kind, expected_revision)` send the protocol's exact HTTP requests and return the world's receipt or its refusal code.
- **Physics, day and night, routes and cues.** `physics_changed(object_id, physics)`, `environment_changed(environment)`, `movement_changed(object_id, movement)` and `cue_positioned(cue)` hand you typed `ClockgroveTypes` values in metres, with `physics(object_id)`, `environment()`, `movement(object_id)` and `frame(frame_id)` to read them back. `move_object(object_id, pose, expected_revision)` sends where a movable object came to rest. See [Bodies, light, walks and sounds](#bodies-light-walks-and-sounds).
- **What your character perceives.** `perceived(perception)` brings each thing the connection's persona or view perceives, with an English `description`, its `modality` and `detailLevel`; the client acknowledges it, and a reconnect resumes the feed after it. `perception_gap` says some were missed. `describe_space()` asks for the current space's description (false when the socket is not open), which arrives on `space_described(description)` with its exits and visible entities.
- **Captions, screen readers and speech.** `ClockgroveNarrator` captions each perception, with the direction a sound came from relative to your camera, announces it to screen readers, reads where the viewer is on F2 and can speak through Godot's text-to-speech. See [Captions and screen readers](#captions-and-screen-readers).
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

To run a world on your own machine, use the published [`clockgrove`](https://www.npmjs.com/package/clockgrove) package. In your project, install it and its Wrangler peer:

```bash
npm install --save-dev clockgrove
npm install --save-dev "wrangler@$(node -p "require('clockgrove/package.json').peerDependencies.wrangler")"
npx clockgrove world dev --example reference --port 0
```

The last command starts the reference world and prints a line of JSON with its origin, scope and a player credential. It needs Node.js 24 or later, and PostgreSQL 18 with pgvector 1.0.x or 0.8.6+ on `PATH`. [Develop](#develop) below does all of it from this repository.

## Bodies, light, walks and sounds

The world says what an object is made of, what the weather and the light are, where an inhabitant walks and where a sound happens. Turning that into nodes stays your game's job. Positions are metres in the frame's own axis order; map them onto your scene's axes if they differ. The snippets below extend the script above.

A rigid body for each movable object. When it comes to rest, send where it settled; the world's next scene says where the object really is. The player's grant needs `runtime:world-move-object`.

```gdscript
var bodies := {}


func _on_physics(object_id: String, physics: ClockgroveTypes.Physics) -> void:
	var body: RigidBody3D = bodies.get(object_id)
	if physics == null:
		if body:
			body.queue_free()
			bodies.erase(object_id)
		return
	if body == null:
		body = RigidBody3D.new()
		body.add_child(CollisionShape3D.new())
		body.set_meta("frame_id", _pose(object_id).frameId)
		body.position = ClockgroveTypes.to_position(
			_pose(object_id).coordinates, client.frame(_pose(object_id).frameId)
		)
		body.sleeping_state_changed.connect(_on_rest.bind(object_id, body))
		add_child(body)
		bodies[object_id] = body
	body.mass = physics.mass_grams / 1000.0
	body.freeze = not physics.movable
	body.physics_material_override = physics.physics_material()
	var collider: CollisionShape3D = body.get_child(0)
	match physics.shape:
		"sphere":
			collider.shape = SphereShape3D.new()
		"capsule":
			collider.shape = CapsuleShape3D.new()
		_:
			collider.shape = BoxShape3D.new()


func _on_rest(object_id: String, body: RigidBody3D) -> void:
	if not body.sleeping:
		return
	var frame: Dictionary = client.frame(body.get_meta("frame_id"))
	var pose := ClockgroveTypes.to_pose(body.position, frame)
	var result := await client.move_object(object_id, pose, client.revision)
	if result.has("refused"):
		print("move refused: ", result.reason)


func _pose(object_id: String) -> Dictionary:
	for entity in client.scene.entities:
		if entity.objectId == object_id:
			return entity.pose
	return {}
```

Light from the light band. Band names come from the world pack, so the game maps them to energies.

```gdscript
const LIGHT := {"night": 0.05, "dusk": 0.4, "day": 1.0}

@onready var sun: DirectionalLight3D = $Sun
@onready var rain: GPUParticles3D = $Rain


func _on_environment(environment: ClockgroveTypes.Weather) -> void:
	sun.light_energy = LIGHT.get(environment.light_band, 1.0)
	rain.emitting = environment.rain_intensity > 0
	rain.amount_ratio = environment.rain_intensity / 10000.0
```

A walk along the route, at the world's speed.

```gdscript
var walkers := {}  # object id -> the Node3D your game draws for it


func _on_movement(object_id: String, movement: ClockgroveTypes.Movement) -> void:
	var walker: Node3D = walkers.get(object_id)
	if walker == null or movement == null or movement.status != "active":
		return
	var tween := create_tween()
	var from := walker.position
	for point in movement.waypoints:
		tween.tween_property(walker, "position", point, from.distance_to(point) / movement.speed)
		from = point
```

A sound at a cue.

```gdscript
@export var chime: AudioStream


func _on_cue(cue: ClockgroveTypes.Cue) -> void:
	if cue.kind != "sound":
		return
	var player := AudioStreamPlayer3D.new()
	player.stream = chime
	player.position = cue.position
	player.finished.connect(player.queue_free)
	add_child(player)
	player.play()
```

Connect them in `_ready()`:

```gdscript
	client.physics_changed.connect(_on_physics)
	client.environment_changed.connect(_on_environment)
	client.movement_changed.connect(_on_movement)
	client.cue_positioned.connect(_on_cue)
```

## Captions and screen readers

`ClockgroveNarrator` turns what the client perceives into captions and announcements. Add it beside the client:

```gdscript
var narrator := ClockgroveNarrator.new()
narrator.client = client
add_child(narrator)
```

- **Captions.** Each perception's description shows at the bottom of the screen, the latest three for five seconds each. When the perception names an entity whose pose is in the scene, the caption says where it is relative to the current camera: "A loud thud from the desk, to your left." (ahead, behind, to your left or right with a `Camera3D`; left or right with a `Camera2D`). Words spoken to the viewer follow in quotes: 'A visitor whispers to you. "Meet me at dawn."'. A gap in the feed is captioned "Some events were missed." `captioned(text)` reports each one.
- **Screen readers.** Each perception is also announced through Godot's accessibility support (a polite live region), at most one announcement every 1.5 s; the ones in between are read together, the latest three, plus every perception addressed to the player (`reasonCode` `direct-target`), which is always kept and read. `announced(text)` reports each one.
- **Where am I.** The `clockgrove_describe_location` input action (F2 unless your game binds it) calls `describe_location()`, and the space's name, description, exits and what is visible are read at once.
- **Speech.** With `speech_enabled`, each announcement is also spoken with Godot's text-to-speech in the player's language, when the platform has a voice. Speech is off by default, and your project must turn on the `audio/general/text_to_speech` project setting for it. `speech_requested(text)` reports each one, so a game can use its own voice instead.
- **Settings.** `captions_enabled` (on by default) and `speech_enabled` are saved to `user://clockgrove_accessibility.cfg` on change and loaded when the narrator is ready. Drop a `ClockgroveAccessibilitySettings` into your settings menu and set its `narrator` for the two switches.

## Status

This is early, pre-1.0 software, with no release and no Asset Library entry yet. The add-on covers the scene feed, physics, environment, routes, positioned cues, perceptions with captions and screen-reader announcements, Say, Influence and settled moves. It does not yet change the viewed space, ask for selection, conversation or operator detail, or hold private conversations (Talk), and it reports an upgrade the server refused only as a lost connection, since Godot's WebSocket does not expose the refusal's status. Issues are welcome. Pull requests from outside contributors are not accepted before 1.0.

## Find your way around

| Path | What it is |
| --- | --- |
| [`addons/clockgrove`](addons/clockgrove) | The add-on: `ClockgroveClient`, the narrator and its settings, the scene stream, the decoder and the Godot transport |
| [`conformance/adapter.gd`](conformance/adapter.gd) | Drives the add-on for the engine's client conformance suite |
| [`tests/unit`](tests/unit) | Unit tests of the connection-ticket exchange and renewal, run by `scripts/gdscript-check.sh` |
| [`tests/live`](tests/live) | The live journey against a local world |
| [`scripts`](scripts) | The pinned Godot and the GDScript checks |

## Develop

The repository is itself a Godot project holding the add-on. On Linux x86_64 you need Node.js 26.15.0, pnpm 12.31.0, PostgreSQL 18 with pgvector 1.0.x or 0.8.6+, Python 3 with `venv` (for gdtoolkit, which `scripts/gdscript-check.sh` installs), and `curl` and `unzip` (for `scripts/godot.sh`). [mise](https://mise.jdx.dev/) is optional: `mise.toml` pins Node.js and pnpm.

System tools. On Debian or Ubuntu, install Python's `venv`, `curl` and `unzip`, then PostgreSQL and pgvector from the PostgreSQL project's apt repository, and put them on `PATH`:

```bash
sudo apt install -y python3-venv curl unzip postgresql-common
sudo /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
sudo apt install -y postgresql-18 postgresql-18-pgvector
export PATH="/usr/lib/postgresql/18/bin:$PATH"
```

Then, from a fresh clone:

```bash
bash scripts/godot.sh --install-only               # the pinned Godot, checked against its SHA-512
pnpm install --frozen-lockfile                     # the Clockgrove packages at package.json's exact versions: the conformance runner and the local world
bash scripts/gdscript-check.sh                     # gdlint, gdformat and the unit tests
pnpm exec clockgrove-conformance -- \
  bash scripts/godot.sh --headless --no-header --path . --script res://conformance/adapter.gd
node tests/live/run.mjs                            # the live journey against a local world
```

Pull requests run the GDScript checks and the conformance suite. The live journey runs nightly, and on any pull request labelled `live`. [CONTRIBUTING.md](CONTRIBUTING.md) says how to move the Clockgrove package versions, and [AGENTS.md](AGENTS.md) has the rules for human and agent contributors alike.

## Help, security and licence

- Questions and bugs: [issues](https://github.com/clockgrove/godot/issues).
- Security: report privately, as [SECURITY.md](SECURITY.md) describes.
- Licence: [MIT](LICENSE).
