## The connection-ticket exchange and the socket's renewal, as the scene protocol's "Connecting"
## section and its refusals table state them. The engine's conformance suite drives the scene
## socket below the exchange, and the live journey meets only the refusals a real world gives, so
## these run ClockgroveClient through `scene_socket.gd` and `scene_stream.gd` with a fake transport:
## scripted exchange answers and a clock only the test moves. Run from the repository root (any
## further arguments name the tests to run; `bash scripts/gdscript-check.sh` runs them all):
##
##   bash scripts/godot.sh --headless --no-header --path . \
##     --script res://tests/unit/scene_socket_test.gd
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")
const Decoder := preload("res://addons/clockgrove/scene_decoder.gd")

const ORIGIN := "https://world.example"
const SCOPE := {
	"tenantId": "tenantid_test",
	"worldId": "worldid_test",
	"timelineId": "timelineid_test",
	"spaceId": "beacon.hall",
}
const SUBPROTOCOL := "clockgrove.scene.v1"


class FakeSocket:
	extends RefCounted
	var url: String
	var protocols: PackedStringArray
	var closed := false

	func send_text(_text: String) -> void:
		pass

	func close() -> void:
		closed = true


## Answers each exchange from `answers` in order (a 503 once they run out), opens a socket unless
## `refuse_sockets`, and runs timers only when `advance` moves its clock.
class FakeTransport:
	extends RefCounted
	var answers: Array[Dictionary] = []
	var requests: Array[Dictionary] = []
	var sockets: Array[FakeSocket] = []
	var refuse_sockets := false
	var _now := 0
	var _timers: Array[Dictionary] = []
	var _next_timer := 0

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

	func open_socket(url: String, protocols: PackedStringArray, _stream: Object) -> Object:
		if refuse_sockets:
			return null
		var socket := FakeSocket.new()
		socket.url = url
		socket.protocols = protocols
		sockets.append(socket)
		return socket

	func request(url: String, headers: PackedStringArray, body: String) -> Dictionary:
		requests.append({"url": url, "headers": headers, "body": body})
		if answers.is_empty():
			return {"status": 503, "body": ""}
		return answers.pop_front()


var _failures: Array[String] = []
var _ran := 0
var _tokens := 0
var _current := ""


func _initialize() -> void:
	var only := OS.get_cmdline_user_args()
	var tests := {
		"the socket carries the ticket and never the token": _test_connect,
		"a 503 is exchanged again after 1 s and 2 s, then reconnected": _test_unavailable_retries,
		"a 401 issuer-unavailable is retried like a 503": _test_issuer_unavailable,
		"a refused token is exchanged once more with a fresh one": _test_fresh_token,
		"a second 401 is authorization_lost": _test_second_refusal,
		"a 401 membership-banned is authorization_lost at once": _test_banned,
		"a 403 is authorization_lost with no reconnect": _test_forbidden,
		"a 400 invalid_scene_scope is final unavailable and not retried": _test_client_bug,
		"a ticket with 5 s or less left is exchanged again at once": _test_short_ticket,
		"a socket that cannot be created is final unavailable": _test_no_socket,
		"the socket is renewed 5 s before the token's authentication expires": _test_renewal,
		"disconnect/authentication_expired renews at once": _test_authentication_expired,
		"a cue expiring later within sentAt's millisecond is a cue": _test_sub_millisecond_cue,
		"weather may carry the environment and nothing unknown": _test_weather_environment,
	}
	for title: String in tests:
		if only.is_empty() or only.has(title):
			_ran += 1
			_current = title
			var before := _failures.size()
			tests[title].call()
			print("%s %s" % ["ok  " if _failures.size() == before else "FAIL", title])
	if _ran == 0:
		_failures.append("no test is named %s" % [only])
	for failure in _failures:
		printerr(failure)
	print("%d tests, %d failures" % [_ran, _failures.size()])
	quit(1 if not _failures.is_empty() else 0)


# --- The tests --------------------------------------------------------------------------------


func _test_connect() -> void:
	var transport := _transport([_ticket("ticket.one", 30000, 600000)])
	var client := _connect(transport)
	_expect(transport.requests.size() == 1, "one exchange")
	var request: Dictionary = transport.requests[0]
	_expect(request.url == ORIGIN + "/v1/connection-tickets", "the exchange's route")
	_expect(request.headers.has("authorization: Bearer token-1"), "the token in the header")
	_expect(JSON.parse_string(request.body) == SCOPE, "the body is exactly the scope")
	_expect(transport.sockets.size() == 1, "one socket")
	var socket: FakeSocket = transport.sockets[0]
	_expect(socket.url.begins_with("wss://world.example/v1/projection?"), "the socket's URL")
	_expect(
		socket.protocols == PackedStringArray([SUBPROTOCOL, "clockgrove.ticket.ticket.one"]),
		"the subprotocols"
	)
	_expect(not socket.url.contains("token-1"), "no token in the URL")
	_expect(not "".join(socket.protocols).contains("token-1"), "no token in a subprotocol")
	_expect(client.status == "connecting", "connecting until the socket opens")
	client.free()


func _test_unavailable_retries() -> void:
	var transport := _transport([_answer(503), _answer(429), {"status": 0, "body": ""}])
	var client := _connect(transport)
	_expect(transport.requests.size() == 1, "the first exchange at once")
	transport.advance(999)
	_expect(transport.requests.size() == 1, "no retry before 1 s")
	transport.advance(1)
	_expect(transport.requests.size() == 2, "the first retry after 1 s")
	transport.advance(1999)
	_expect(transport.requests.size() == 2, "no second retry before 2 s more")
	transport.advance(1)
	_expect(transport.requests.size() == 3, "the second retry after 2 s more")
	_expect(transport.sockets.is_empty(), "no socket")
	_expect(client.status == "recovering", "an exchange that still fails is a lost connection")
	client.free()


func _test_issuer_unavailable() -> void:
	var transport := _transport(
		[_refusal(401, "issuer-unavailable"), _ticket("ticket.one", 30000, 600000)]
	)
	var client := _connect(transport)
	transport.advance(999)
	_expect(transport.requests.size() == 1, "no retry before 1 s")
	transport.advance(1)
	_expect(transport.requests.size() == 2, "retried after 1 s")
	_expect(transport.sockets.size() == 1, "the socket opens")
	_expect(client.status == "connecting", "not an authorization loss")
	client.free()


func _test_fresh_token() -> void:
	var transport := _transport(
		[_refusal(401, "token-expired"), _ticket("ticket.one", 30000, 600000)]
	)
	var client := _connect(transport)
	_expect(transport.requests.size() == 2, "exchanged again at once")
	_expect(
		transport.requests[1].headers.has("authorization: Bearer token-2"), "with a fresh token"
	)
	_expect(transport.sockets.size() == 1, "the socket opens")
	client.free()


func _test_second_refusal() -> void:
	var transport := _transport([_refusal(401, "token-expired"), _refusal(401, "token-expired")])
	var client := _connect(transport)
	_expect(transport.requests.size() == 2, "two exchanges")
	_expect(client.status == "authorization_lost", "authorization_lost")
	transport.advance(60000)
	_expect(transport.requests.size() == 2, "no reconnect")
	client.free()


func _test_banned() -> void:
	var transport := _transport([_refusal(401, "membership-banned")])
	var client := _connect(transport)
	_expect(transport.requests.size() == 1, "no fresh-token retry")
	_expect(client.status == "authorization_lost", "authorization_lost")
	client.free()


func _test_forbidden() -> void:
	var transport := _transport([_refusal(403, "")])
	var client := _connect(transport)
	_expect(client.status == "authorization_lost", "authorization_lost")
	transport.advance(60000)
	_expect(transport.requests.size() == 1, "no retry and no reconnect")
	client.free()


func _test_client_bug() -> void:
	var transport := _transport([_answer(400, {"error": "invalid_scene_scope"})])
	var client := _connect(transport)
	_expect(client.status == "unavailable", "final unavailable")
	transport.advance(60000)
	_expect(transport.requests.size() == 1, "not retried and not reconnected")
	client.free()


func _test_short_ticket() -> void:
	var transport := _transport(
		[_ticket("ticket.short", 5000, 600000), _ticket("ticket.long", 30000, 600000)]
	)
	var client := _connect(transport)
	_expect(transport.requests.size() == 2, "exchanged again with no wait")
	_expect(
		transport.requests[1].headers.has("authorization: Bearer token-2"), "with a fresh token"
	)
	_expect(transport.sockets.size() == 1, "one socket")
	_expect(
		transport.sockets[0].protocols.has("clockgrove.ticket.ticket.long"),
		"opened with the ticket that has time left"
	)
	client.free()


func _test_no_socket() -> void:
	var transport := _transport([_ticket("ticket.one", 30000, 600000)])
	transport.refuse_sockets = true
	var client := _connect(transport)
	_expect(client.status == "unavailable", "final unavailable")
	transport.advance(60000)
	_expect(transport.requests.size() == 1, "no reconnect")
	client.free()


func _test_renewal() -> void:
	var transport := _transport(
		[_ticket("ticket.one", 30000, 20000), _ticket("ticket.two", 30000, 600000)]
	)
	var client := _connect(transport)
	client._stream.socket_opened(transport.sockets[0], SUBPROTOCOL)
	# Within the 30 s the open socket has to deliver, so only the renewal replaces it.
	transport.advance(14999)
	_expect(transport.requests.size() == 1, "no renewal before 15 s")
	transport.advance(1)
	_expect(transport.requests.size() == 2, "a fresh exchange 5 s before the token expires")
	_expect(transport.sockets[0].closed, "the old socket is closed")
	_expect(transport.sockets.size() == 2, "a new socket")
	_expect(
		transport.sockets[1].protocols.has("clockgrove.ticket.ticket.two"), "with the new ticket"
	)
	client.free()


func _test_authentication_expired() -> void:
	var transport := _transport(
		[_ticket("ticket.one", 30000, 600000), _ticket("ticket.two", 30000, 600000)]
	)
	var client := _connect(transport)
	var socket: FakeSocket = transport.sockets[0]
	client._stream.socket_opened(socket, SUBPROTOCOL)
	var disconnect := {
		"protocolVersion": 1, "type": "disconnect", "reason": "authentication_expired"
	}
	client._stream.socket_text(socket, JSON.stringify(disconnect))
	_expect(transport.requests.size() == 2, "a fresh exchange at once")
	_expect(socket.closed, "the old socket is closed")
	_expect(transport.sockets.size() == 2, "a new socket")
	_expect(client.status == "connecting", "not a final status")
	client.free()


func _test_sub_millisecond_cue() -> void:
	var frame := SCOPE.duplicate()
	(
		frame
		. merge(
			{
				"protocolVersion": 1,
				"messageId": "881ae9d8-d9b3-47f7-ae0a-ac4dec61314f",
				"sentAt": "2026-12-02T09:20:45.918Z",
				"lane": "transient",
				"type": "cue",
				"payload":
				{
					"kind": "footstep",
					"objectId": "fixture.keeper",
					"reference": "step",
					"expiresAt": "2026-12-02T09:20:45.9185Z",
					"dedupeKey": "fixture.keeper:step",
				},
			}
		)
	)
	var message := Decoder.decode_frame(JSON.stringify(frame), SCOPE)
	_expect(message.kind == "cue", "decoded as a cue, not %s" % message)
	_expect(message.get("lifetime_ms") == 0, "a lifetime under a millisecond is 0 ms")
	frame.payload.expiresAt = frame.sentAt
	message = Decoder.decode_frame(JSON.stringify(frame), SCOPE)
	_expect(message.kind == "broken", "a cue that expires at sentAt is a broken stream")


func _test_weather_environment() -> void:
	var weather := {
		"rainIntensity": 2500,
		"environment":
		{
			"phase": "night",
			"lightBand": "dark",
			"temperatureBand": "cool",
			"dayLengthMs": "86400000",
			"timeOfDayMs": "79200000",
		},
	}
	var frame := SCOPE.duplicate()
	(
		frame
		. merge(
			{
				"protocolVersion": 1,
				"messageId": "5d0f3f3e-6a55-4c1e-9d43-2f6f0b7c9a10",
				"sentAt": "2026-12-02T09:20:45.918Z",
				"lane": "projection",
				"type": "patch",
				"projectionRevision": "8",
				"payload":
				{
					"fromRevision": "7",
					"toRevision": "8",
					"operations": [{"op": "set_weather", "weather": weather}],
					"sourceEventIds": [],
					"audienceHash": "audience",
				},
			}
		)
	)
	var message := Decoder.decode_frame(JSON.stringify(frame), SCOPE)
	_expect(message.kind == "patch", "weather with an environment decoded, not %s" % message)
	weather.erase("environment")
	message = Decoder.decode_frame(JSON.stringify(frame), SCOPE)
	_expect(message.kind == "patch", "weather without an environment decoded, not %s" % message)
	weather.wind = 3
	message = Decoder.decode_frame(JSON.stringify(frame), SCOPE)
	_expect(message.kind == "broken", "an unknown weather field is a broken stream")


# --- Helpers ----------------------------------------------------------------------------------


func _transport(answers: Array[Dictionary]) -> FakeTransport:
	var transport := FakeTransport.new()
	transport.answers = answers
	return transport


func _connect(transport: FakeTransport) -> Client:
	_tokens = 0
	var client := Client.new()
	client.transport = transport
	client.connect_world(ORIGIN, SCOPE, _token)
	return client


func _token() -> String:
	_tokens += 1
	return "token-%d" % _tokens


func _answer(status: int, body: Variant = null) -> Dictionary:
	return {"status": status, "body": JSON.stringify(body) if body != null else ""}


func _refusal(status: int, reason: String) -> Dictionary:
	var body := {"error": "authorization_refused" if status == 403 else "authentication_refused"}
	if not reason.is_empty():
		body.reason = reason
	return _answer(status, body)


func _ticket(ticket: String, expires_in_ms: int, authentication_expires_in_ms: int) -> Dictionary:
	return _answer(
		200,
		{
			"ticket": ticket,
			"expiresAt": 1798000000000,
			"expiresInMs": expires_in_ms,
			"authenticationExpiresInMs": authentication_expires_in_ms,
		}
	)


func _expect(condition: bool, what: String) -> void:
	if not condition:
		_failures.append("%s: expected %s" % [_current, what])
