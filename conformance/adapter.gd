## The conformance adapter: the client conformance runner of @clockgrove/client (the exact version
## in package.json) drives ClockgroveClient through it, one process per scenario, over NDJSON
## (actions on stdin, events on stdout; "Adapter protocol" in packages/client/conformance/README.md
## of https://github.com/clockgrove/clockgrove). Run from the repository root:
##
##   pnpm exec clockgrove-conformance -- \
##     bash scripts/godot.sh --headless --no-header --path . --script res://conformance/adapter.gd
##
## The client gets a fake transport: sockets the runner opens, delivers to, closes and errors (an
## error is a close), an HTTP transport that reports each request and waits for the runner's answer
## (or fails in transport), and a clock only `advance` moves, with the reconnect jitter fixed at its
## midpoint. The suite drives the scene socket itself, below the connection-ticket exchange, as the
## engine's SDK adapter does: the client's socket opener opens a fake socket at once, or fails as
## a socket the platform refuses to create after `refuse`. Everything the client does between
## actions is synchronous, so each action has settled when its handler returns.
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")

## The longest action line read; a longer one is refused rather than split.
const LINE_BYTES := 1 << 24


class FakeSocket:
	extends RefCounted
	var stream: Object
	var transport: FakeTransport

	func send_text(text: String) -> void:
		if stream != null:
			transport.emit({"type": "send", "frame": text})

	func close() -> void:
		stream = null


class FakeTransport:
	extends RefCounted
	signal answered(answer: Dictionary)

	var socket: FakeSocket
	var requests := 0
	var results := 0
	var _now := 0
	var _timers: Array[Dictionary] = []
	var _next_timer := 0

	func emit(event: Dictionary) -> void:
		print(JSON.stringify(event))

	func now() -> int:
		return _now

	func random() -> float:
		return 0.5

	func schedule(ms: int, callback: Callable) -> int:
		_next_timer += 1
		_timers.append({"id": _next_timer, "due": _now + ms, "callback": callback})
		return _next_timer

	func cancel(id: int) -> void:
		_timers = _timers.filter(func(timer: Dictionary) -> bool: return timer.id != id)

	## Runs every timer due by now + ms in due order (then scheduling order), each at its time.
	func advance(ms: int) -> void:
		var until := _now + ms
		while true:
			var due := _timers.filter(func(timer: Dictionary) -> bool: return timer.due <= until)
			if due.is_empty():
				break
			var next: Dictionary = due[0]
			for timer: Dictionary in due:
				if timer.due < next.due:
					next = timer
			_timers.erase(next)
			_now = next.due
			next.callback.call()
		_now = until

	func open_socket(_url: String, _protocols: PackedStringArray, stream: Object) -> Object:
		socket = FakeSocket.new()
		socket.stream = stream
		socket.transport = self
		emit({"type": "socket"})
		return socket

	func request(url: String, headers: PackedStringArray, body: String) -> Dictionary:
		var authorization: Variant = null
		for header in headers:
			if header.to_lower().begins_with("authorization:"):
				authorization = header.substr(len("authorization:")).strip_edges()
		var path := url.substr(url.find("/", url.find("://") + 3))
		requests += 1
		emit(
			{
				"type": "request",
				"method": "POST",
				"path": path,
				"authorization": authorization,
				"body": JSON.parse_string(body),
			}
		)
		return await answered


var _client: Client
var _transport := FakeTransport.new()
var _credential := ""
var _refusing := false


func _initialize() -> void:
	while true:
		var line := OS.read_string_from_stdin(LINE_BYTES)
		if line.is_empty():
			break  # stdin closed: the scenario is over
		if line.to_utf8_buffer().size() >= LINE_BYTES - 1:
			_transport.emit({"type": "error", "message": "action line too long"})
			break
		var action: Variant = JSON.parse_string(line)
		var failure := _act(action) if action is Dictionary else "the action is not a JSON object"
		if failure.is_empty():
			_transport.emit({"type": "done"})
		else:
			_transport.emit({"type": "error", "message": failure})
	if _client != null:
		_client.disconnect_world()
		_client.free()
	_transport.socket = null  # the socket and the transport refer to each other
	quit()


func _act(action: Dictionary) -> String:
	if action.type == "refuse":
		_refusing = true
		return ""
	if action.type != "connect" and _client == null:
		return "connect first"
	var socket := _transport.socket
	# A frame for a socket the client already retired is a late message, and changes nothing.
	var stream: Object = socket.stream if socket != null else null
	match action.type:
		"connect":
			_client = Client.new()
			_client.transport = _transport
			_client.socket_opener = _open_socket
			_client.status_changed.connect(_on_status)
			_client.cue_received.connect(_on_cue)
			_credential = action.credential
			_client.connect_world(action.origin, action.scope, func() -> String: return _credential)
		"open":
			if stream != null:
				stream.socket_opened(socket, "clockgrove.scene.v1")
		"deliver":
			if stream != null:
				stream.socket_text(socket, action.frame)
		"close", "error":
			if stream != null:
				stream.socket_closed(socket)
		"advance":
			_transport.advance(int(action.ms))
		"command":
			var before := _transport.requests + _transport.results
			_command(action.command)
			if _transport.requests + _transport.results == before:
				return "the command made no request and has no result"
		"respond":
			_transport.answered.emit(
				{"status": int(action.status), "body": JSON.stringify(action.body)}
			)
		"unanswered":
			_transport.answered.emit({"status": 0, "body": ""})
		"signOut":
			_credential = ""
		_:
			return "unknown action %s" % action.type
	return ""


func _command(command: Dictionary) -> void:
	var result: Dictionary
	if command.kind == "say":
		result = await _client.say(command.actorId, command.text)
	else:
		result = await _client.influence(
			command.objectId, command.resourceKind, command.get("expectedRevision", "")
		)
	_transport.results += 1
	_transport.emit({"type": "result", "result": result})


## The client's socket opener: a fake socket at once, as the SDK adapter's socket factory, or none
## once the platform refuses to create sockets.
func _open_socket(stream: Object, _current: Callable) -> Dictionary:
	if _refusing:
		return {"failure": "unavailable"}
	return {"socket": _transport.open_socket("", PackedStringArray(), stream)}


func _on_cue(cue: Dictionary) -> void:
	_transport.emit({"type": "cue", "dedupeKey": cue.dedupeKey})


func _on_status(status: String, scene: Dictionary) -> void:
	var entities: Array = scene.get("entities", []).map(
		func(entity: Dictionary) -> String: return entity.objectId
	)
	entities.sort()
	(
		_transport
		. emit(
			{
				"type": "state",
				"status": status,
				"revision": scene.get("revision", null),
				"entities": entities,
			}
		)
	)
