@icon("res://addons/clockgrove/icon.svg")
class_name ClockgroveClient
extends Node
## A Clockgrove world's scene, and its Say and Influence commands, through the scene protocol.
##
## Add it to the tree, then call [method connect_world] with the world's origin, the scope to
## observe and a [Callable] that returns a fresh token from the game's sign-in. The client
## exchanges the token for a connection ticket and opens the scene socket with the ticket, keeps
## the committed projection ([member scene]) and its revision, and reports each status change with
## [signal status_changed]. Beside the scene, it reports what the connection's persona or view
## perceives with [signal perceived], and the anchor's description, on [method describe_space],
## with [signal space_described].
## [codeblock]
## var client := ClockgroveClient.new()
## add_child(client)
## client.status_changed.connect(func(status, scene): print(status, " ", scene.get("revision")))
## client.connect_world("http://127.0.0.1:8787", scope, func(): return await sign_in())
## var result := await client.say("fixture.keeper", "Good evening")
## [/codeblock]

## The scene feed's status changed, or a projection was committed. [param status] is
## [code]connecting[/code], [code]ready[/code], [code]recovering[/code], or a final status:
## [code]unavailable[/code], [code]authorization_lost[/code] or a compatibility code such as
## [code]unsupported_protocol_version[/code]. [param scene] is the committed projection, empty
## when there is none.
signal status_changed(status: String, scene: Dictionary)
## A transient cue (footstep, sound, emote...), at most once per dedupe key while that key
## counts: for the cue's lifetime ([code]expiresAt[/code] minus the envelope's
## [code]sentAt[/code]) from its arrival, on the client's own clock. It never changes the scene.
signal cue_received(cue: Dictionary)
## A command was answered 401: the token is invalid or expired. Get a fresh one from the sign-in.
signal unauthorized
## An entity's physical properties were added, changed or removed in a newly committed projection
## (each one present in the first projection after none counts as added). [param physics] is null
## when the entity or its physics is gone. Emitted after [signal status_changed].
signal physics_changed(object_id: String, physics: Types.Physics)
## The weather or the environment differs in a newly committed projection, or this is the first
## projection after none. Never emitted when the scene is discarded. Emitted after
## [signal status_changed].
signal environment_changed(environment: Types.Weather)
## An entity's movement was added, changed or removed in a newly committed projection (each one
## present in the first projection after none counts as added). [param movement] is null when it
## is gone. Emitted after [signal status_changed].
signal movement_changed(object_id: String, movement: Types.Movement)
## A cue that carries a pose, with its position in the committed frame it names (when that frame
## and version are committed). Emitted right after its [signal cue_received].
signal cue_positioned(cue: Types.Cue)
## The connection's persona or view perceived something: [param perception] holds
## [code]cursor[/code], [code]resolverVersion[/code], [code]reasonCode[/code],
## [code]modality[/code], [code]detailLevel[/code] ([code]full[/code] or [code]reduced[/code]),
## [code]spaceId[/code], [code]simulationTime[/code] (a decimal string) and an English
## [code]description[/code], plus [code]actorId[/code] and [code]targetId[/code] when present at
## full detail, and at full detail [code]speech[/code] ([code]kind[/code],
## [code]speakerPersonaId[/code], [code]text[/code]) when the perception carries spoken words.
## It never changes the scene. Once every listener returns it is acknowledged, and a
## reconnect resumes the feed after it.
signal perceived(perception: Dictionary)
## The world could not replay every perception since the last one received: some were missed.
signal perception_gap
## The anchor's description, the answer to [method describe_space]: [code]spaceId[/code],
## [code]name[/code], [code]description[/code], [code]exits[/code] (each [code]name[/code] and
## [code]to[/code]) and the visible [code]entities[/code] (each [code]id[/code], [code]name[/code],
## [code]description[/code] and [code]visibleState[/code], a list of strings).
signal space_described(description: Dictionary)

const SceneStream := preload("scene_stream.gd")
const WorldCommands := preload("world_commands.gd")
const GodotTransport := preload("godot_transport.gd")
const SceneSocket := preload("scene_socket.gd")
const Types := preload("scene_types.gd")

## The transport the client uses. Left null, [method connect_world] makes one that uses
## WebSocketPeer, HTTPRequest and Timer nodes. A test may set its own before connecting.
var transport: Object

## Opens each scene socket. Left empty, [method connect_world] exchanges a ticket and opens the
## socket through [member transport] ([code]scene_socket.gd[/code]). A test may set its own:
## [code]func(stream: Object, current: Callable) -> Dictionary[/code], as
## [code]scene_stream.gd[/code] describes.
var socket_opener: Callable

## The scene feed's last reported status; empty before [method connect_world].
var status: String:
	get:
		return _stream.status if _stream != null else ""

## The committed projection, a Dictionary as the scene protocol's Snapshot section describes it;
## empty when there is none.
var scene: Dictionary:
	get:
		return _stream.scene if _stream != null else {}

## The committed projection revision, a canonical decimal string; empty when there is none.
var revision: String:
	get:
		return _stream.revision() if _stream != null else ""

var _stream: SceneStream
var _scene_socket: SceneSocket
var _commands: WorldCommands
# The fields of the last committed projection the change signals compared; "" and empty for none.
var _seen_revision := ""
var _seen_physics := {}
var _seen_movements := {}
var _seen_environment: Types.Weather


## Connects to a world: [param origin] is its HTTP origin (for example
## [code]https://world.example[/code]), [param scope] holds [code]tenantId[/code],
## [code]worldId[/code], [code]timelineId[/code] and [code]spaceId[/code], and
## [param credentials] returns a fresh token from the game's sign-in (a [String]); it may be a
## coroutine. The client never keeps the token. It calls [param credentials] for each
## connection-ticket exchange ([code]POST /v1/connection-tickets[/code]: every connect and
## reconnect, a ticket too close to expiry, and the renewal 5 s before the token's authentication
## expires) and before every command. The scene socket carries only the ticket, as the
## [code]clockgrove.ticket.<ticket>[/code] subprotocol. A refused exchange is the final status
## [code]authorization_lost[/code]. Connecting again replaces the previous connection.
func connect_world(origin: String, scope: Dictionary, credentials: Callable) -> void:
	disconnect_world()
	if transport == null:
		transport = GodotTransport.new()
		transport.name = "Transport"
		add_child(transport)
	var opener := socket_opener
	if not opener.is_valid():
		# Held here: a Callable does not keep its object alive.
		_scene_socket = SceneSocket.new(origin, scope.duplicate(), credentials, transport)
		opener = _scene_socket.open
	_stream = SceneStream.new(scope.duplicate(), opener, transport)
	_stream.changed.connect(_on_stream_changed)
	_stream.cue.connect(_on_stream_cue)
	_stream.perception.connect(perceived.emit)
	_stream.perception_gap.connect(perception_gap.emit)
	_stream.space_description.connect(space_described.emit)
	_commands = WorldCommands.new(origin, scope.duplicate(), credentials, transport)
	_commands.unauthorized.connect(unauthorized.emit)
	_stream.start()


## Opens the scene socket again after a final status, keeping the same world and credentials.
func retry() -> void:
	if _stream != null:
		_stream.start()


## Closes the scene socket and stops reconnecting. Nothing is reported after it.
func disconnect_world() -> void:
	if _stream != null:
		_stream.stop()
	_stream = null
	_commands = null
	_forget_fields()


## Asks the world to describe the anchor's space; [signal space_described] brings the answer.
## Answers false, sending nothing, when the scene socket is not open.
func describe_space() -> bool:
	return _stream != null and _stream.describe_space()


## [param object_id]'s physical properties in the committed projection; null when the entity is
## not projected or the world has no physics.
func physics(object_id: String) -> Types.Physics:
	var entity := _entity(scene, object_id)
	if not entity.has("physics"):
		return null
	return Types.physics_from(entity.physics)


## The committed projection's weather and environment; null when there is no projection.
func environment() -> Types.Weather:
	var committed := scene
	if committed.is_empty():
		return null
	return Types.environment_from(committed.weather)


## [param object_id]'s movement in the committed projection, in metres; null when it has none.
func movement(object_id: String) -> Types.Movement:
	var committed := scene
	for value: Dictionary in committed.get("movements", []):
		if value.objectId == object_id:
			return _movement_in(committed, value)
	return null


## The committed frame [param frame_id], as the scene protocol's "Frames and poses" section
## describes it; empty when it is not projected. [method ClockgroveTypes.to_position] and
## [method ClockgroveTypes.to_pose] convert between its coordinates and metres.
func frame(frame_id: String) -> Dictionary:
	return _frame_in(scene, frame_id)


## Makes [param actor_id] speak its scripted public line. Answers
## [code]{"receipt": {...}}[/code] with the Say receipt, or [code]{"refused": code}[/code] (plus
## [code]"unauthorized": true[/code] on a 401).
func say(actor_id: String, text: String) -> Dictionary:
	assert(_commands != null, "connect_world first")
	return await _commands.say(actor_id, text)


## Offers one unit of [param object_id]'s [param resource_kind], against the projection
## revision the caller saw ([member revision] when it acted). Answers
## [code]{"receipt": {...}}[/code] with the influence receipt, committed or rejected, or
## [code]{"refused": code}[/code].
func influence(object_id: String, resource_kind: String, expected_revision: String) -> Dictionary:
	assert(_commands != null, "connect_world first")
	return await _commands.influence(object_id, resource_kind, expected_revision)


## Settles movable [param object_id] at [param pose] in its space
## ([code]object.move_within_space[/code]), against the partition revision the caller saw and the
## partition's routing and authority epochs.
## Needs the [code]runtime:world-move-object[/code] grant, and the target must be movable;
## [method ClockgroveTypes.to_pose] builds the pose. The projected pose stays authoritative: the
## object moves when the scene says so. Answers [code]{"receipt": {...}}[/code] with the committed
## world command result, or [code]{"refused": code, "reason": why}[/code] (plus
## [code]"unauthorized": true[/code] on a 401).
func move_object(
	object_id: String,
	pose: Dictionary,
	expected_revision: String,
	routing_epoch := "0",
	authority_epoch := "0",
) -> Dictionary:
	assert(_commands != null, "connect_world first")
	return await _commands.move_object(
		object_id, pose, expected_revision, routing_epoch, authority_epoch
	)


func _exit_tree() -> void:
	disconnect_world()


func _on_stream_changed(new_status: String, new_scene: Dictionary) -> void:
	status_changed.emit(new_status, new_scene)
	if new_scene.is_empty():
		_forget_fields()
		return
	if new_scene.revision == _seen_revision:
		return
	_seen_revision = new_scene.revision
	var physics_now := {}
	for entity: Dictionary in new_scene.entities:
		if entity.has("physics"):
			physics_now[entity.objectId] = Types.physics_from(entity.physics)
	var movements_now := {}
	for value: Dictionary in new_scene.get("movements", []):
		movements_now[value.objectId] = _movement_in(new_scene, value)
	var environment_now := Types.environment_from(new_scene.weather)
	var physics_before := _seen_physics
	var movements_before := _seen_movements
	var environment_before := _seen_environment
	_seen_physics = physics_now
	_seen_movements = movements_now
	_seen_environment = environment_now
	_emit_differences(physics_changed, physics_before, physics_now)
	if not environment_now.equals(environment_before):
		environment_changed.emit(environment_now)
	_emit_differences(movement_changed, movements_before, movements_now)


func _on_stream_cue(cue: Dictionary) -> void:
	cue_received.emit(cue)
	if cue.has("pose"):
		cue_positioned.emit(Types.cue_from(cue, frame(cue.pose.frameId)))


# Emits `report` with each object whose value was removed (null), added or changed.
func _emit_differences(report: Signal, before: Dictionary, now: Dictionary) -> void:
	for object_id: String in before:
		if not now.has(object_id):
			report.emit(object_id, null)
	for object_id: String in now:
		if not now[object_id].equals(before.get(object_id)):
			report.emit(object_id, now[object_id])


func _forget_fields() -> void:
	_seen_revision = ""
	_seen_physics = {}
	_seen_movements = {}
	_seen_environment = null


static func _entity(projection: Dictionary, object_id: String) -> Dictionary:
	for entity: Dictionary in projection.get("entities", []):
		if entity.objectId == object_id:
			return entity
	return {}


static func _frame_in(projection: Dictionary, frame_id: String) -> Dictionary:
	for value: Dictionary in projection.get("frames", []):
		if value.frameId == frame_id:
			return value
	return {}


# A movement's points are in its mover's pose frame.
static func _movement_in(projection: Dictionary, value: Dictionary) -> Types.Movement:
	var pose: Dictionary = _entity(projection, value.objectId).pose
	return Types.movement_from(value, _frame_in(projection, pose.frameId))
