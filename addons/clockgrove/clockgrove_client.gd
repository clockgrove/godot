@icon("res://addons/clockgrove/icon.svg")
class_name ClockgroveClient
extends Node
## A Clockgrove world's scene, and its Say and Influence commands, through the scene protocol.
##
## Add it to the tree, then call [method connect_world] with the world's origin, the scope to
## observe and a [Callable] that returns a fresh token from the game's sign-in. The client
## exchanges the token for a connection ticket and opens the scene socket with the ticket, keeps
## the committed projection ([member scene]) and its revision, and reports each status change with
## [signal status_changed].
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

const SceneStream := preload("scene_stream.gd")
const WorldCommands := preload("world_commands.gd")
const GodotTransport := preload("godot_transport.gd")
const SceneSocket := preload("scene_socket.gd")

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
	_stream.changed.connect(status_changed.emit)
	_stream.cue.connect(cue_received.emit)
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


func _exit_tree() -> void:
	disconnect_world()
