## The perception feed and the space description a game shows its player, as the scene protocol's
## "Perceptions and space descriptions" and "Client controls" sections state them. The engine's
## conformance suite does not drive them, so these run ClockgroveClient and `scene_stream.gd` with
## controls on fake sockets and a clock only the test moves. Run from the repository root (any
## further arguments name the tests to run; `bash scripts/gdscript-check.sh` runs them all):
##
##   bash scripts/godot.sh --headless --no-header --path . \
##     --script res://tests/unit/perception_feed_test.gd
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")

const ORIGIN := "https://world.example"
const SCOPE := {
	"tenantId": "tenantid_test",
	"worldId": "worldid_test",
	"timelineId": "timelineid_test",
	"spaceId": "beacon.hall",
}
const SUBPROTOCOL := "clockgrove.scene.v1"
const SENT_AT := "2026-12-02T09:20:45.918Z"


class FakeSocket:
	extends RefCounted
	var sent: Array[String] = []

	func send_text(text: String) -> void:
		sent.append(text)

	func close() -> void:
		pass


## Runs timers only when `advance` moves its clock.
class FakeTransport:
	extends RefCounted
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


var _failures: Array[String] = []
var _ran := 0
var _current := ""
var _client: Client
var _transport: FakeTransport
var _sockets: Array[FakeSocket] = []
var _messages := 0
var _events: Array[Array] = []


func _initialize() -> void:
	var only := OS.get_cmdline_user_args()
	var tests := {
		"a perception is decoded, emitted and acknowledged": _test_perception,
		"a new socket's first resume carries the last accepted cursor": _test_resume_cursor,
		"an audience change forgets the cursor": _test_audience_change,
		"a malformed perception breaks the stream": _test_malformed,
		"describe_space is answered on space_described": _test_describe_space,
		"perception_gap is emitted": _test_gap,
	}
	for title: String in tests:
		if only.is_empty() or only.has(title):
			_ran += 1
			_current = title
			var before := _failures.size()
			tests[title].call()
			if _client != null:
				_client.free()
				_client = null
			print("%s %s" % ["ok  " if _failures.size() == before else "FAIL", title])
	if _ran == 0:
		_failures.append("no test is named %s" % [only])
	for failure in _failures:
		printerr(failure)
	print("%d tests, %d failures" % [_ran, _failures.size()])
	quit(1 if not _failures.is_empty() else 0)


# --- The tests --------------------------------------------------------------------------------


func _test_perception() -> void:
	_start()
	_snapshot("1", "audience")
	var sent_before := _socket().sent.size()
	var record := _perception("cursor-1")
	record.detailLevel = "full"
	record.actorId = "fixture.keeper"
	record.targetId = "fixture.crate"
	record.speech = {
		"kind": "whisper", "speakerPersonaId": "persona.ada", "text": "Meet me at dawn."
	}
	_send(record)
	var perceived := _only("perceived")
	_expect(perceived.size() == 1, "one perceived, not %s" % [perceived])
	if perceived.size() == 1:
		var got: Dictionary = perceived[0][1]
		_expect(got.cursor == "cursor-1", "the cursor")
		_expect(got.description == record.description, "the description")
		_expect(got.actorId == "fixture.keeper", "the actor at full detail")
		_expect(
			got.speech == record.speech, "the speech at full detail, not %s" % [got.get("speech")]
		)
		_expect(got.simulationTime == "79200000", "the simulation time as a decimal string")
	_expect(_socket().sent.size() == sent_before + 1, "one control sent")
	_expect(
		_socket().sent.back() == _control({"type": "perception_ack", "cursor": "cursor-1"}),
		"perception_ack with the cursor, not %s" % _socket().sent.back()
	)
	_expect(_client.status == "ready" and _client.revision == "1", "the scene is untouched")


func _test_resume_cursor() -> void:
	_start()
	_snapshot("5", "audience")
	_send(_perception("cursor-1"))
	_send(_perception("cursor-2"))
	_reopen()
	var resume: Dictionary = JSON.parse_string(_socket().sent[0])
	_expect(resume.type == "resume", "the new socket resumes first")
	_expect(resume.get("lastPerceptionCursor") == "cursor-2", "after the last accepted cursor")
	_expect(resume.lastAppliedRevision == "5", "from the committed revision")
	# A patch that overlaps the committed revision asks for a snapshot: a second resume.
	_patch("3", "6", "audience")
	var again: Dictionary = JSON.parse_string(_socket().sent.back())
	_expect(again.type == "resume", "a second resume on the same socket")
	_expect(not again.has("lastPerceptionCursor"), "with no cursor, not %s" % [again])


func _test_audience_change() -> void:
	_start()
	_snapshot("1", "audience")
	_send(_perception("cursor-1"))
	_patch("1", "2", "audience-2")
	_reopen()
	var resume: Dictionary = JSON.parse_string(_socket().sent[0])
	_expect(resume.type == "resume", "the new socket resumes first")
	_expect(not resume.has("lastPerceptionCursor"), "with no cursor, not %s" % [resume])


func _test_malformed() -> void:
	var reduced_actor := _perception("cursor-1")
	reduced_actor.actorId = "fixture.keeper"
	var too_long := _perception("cursor-1")
	too_long.description = "a".repeat(4095) + String.chr(0x1F56F)
	var blank := _perception("cursor-1")
	blank.description = " \n\t"
	var reduced_speech := _perception("cursor-1")
	reduced_speech.speech = _speech("Meet me at dawn.")
	var unknown_kind := _spoken("Meet me at dawn.")
	unknown_kind.speech.kind = "shout"
	var extra_field := _spoken("Meet me at dawn.")
	extra_field.speech.volume = "low"
	var cases := {
		"an actorId at reduced detail": reduced_actor,
		"a description of 4097 UTF-16 units": too_long,
		"a blank description": blank,
		"speech at reduced detail": reduced_speech,
		"speech of an unknown kind": unknown_kind,
		"speech with an unknown field": extra_field,
		"blank speech": _spoken(" \n\t"),
		"speech of 513 UTF-16 units": _spoken("a".repeat(511) + String.chr(0x1F56F)),
	}
	for what: String in cases:
		_start()
		_snapshot("1", "audience")
		_send(cases[what])
		_expect(_client.status == "unavailable", "%s to break the stream" % what)
		_expect(_only("perceived").is_empty(), "%s not to be perceived" % what)
		_client.free()
		_client = null
	_start()
	var at_limit := _perception("cursor-1")
	at_limit.description = "a".repeat(4094) + String.chr(0x1F56F)
	_send(at_limit)
	_expect(_only("perceived").size() == 1, "a description of 4096 UTF-16 units perceived")
	_send(_spoken("a".repeat(510) + String.chr(0x1F56F)))
	_expect(_only("perceived").size() == 1, "speech of 512 UTF-16 units perceived")


func _test_describe_space() -> void:
	_start(false)
	_expect(not _client.describe_space(), "nothing sent before the socket opens")
	_expect(_socket().sent.is_empty(), "no control before the socket opens")
	_client._stream.socket_opened(_socket(), SUBPROTOCOL)
	_expect(_client.describe_space(), "sent once the socket is open")
	_expect(
		_socket().sent.back() == _control({"type": "describe_space"}),
		"describe_space, not %s" % _socket().sent.back()
	)
	var description := {
		"protocolVersion": 1,
		"type": "space_description",
		"spaceId": "beacon.hall",
		"name": "Hall",
		"description": "A long hall lit by a beacon.",
		"exits": [{"name": "north door", "to": "beacon.yard"}],
		"entities":
		[
			{
				"id": "fixture.keeper",
				"name": "Keeper",
				"description": "The beacon's keeper.",
				"visibleState": ["awake"],
			}
		],
	}
	_send(description)
	var described := _only("space_described")
	_expect(described.size() == 1, "one space_described, not %s" % [described])
	if described.size() == 1:
		_expect(described[0][1].exits[0].to == "beacon.yard", "the exits")
		_expect(described[0][1].entities[0].visibleState == ["awake"], "the visible entities")


func _test_gap() -> void:
	_start()
	_send({"protocolVersion": 1, "type": "perception_gap"})
	_expect(_only("perception_gap").size() == 1, "one perception_gap")
	_expect(_client.status == "connecting", "the stream goes on")


# --- Helpers ----------------------------------------------------------------------------------


func _start(open := true) -> void:
	_events.clear()
	_sockets.clear()
	_transport = FakeTransport.new()
	_client = Client.new()
	_client.transport = _transport
	_client.socket_opener = _open
	_client.perceived.connect(
		func(perception: Dictionary) -> void: _events.append(["perceived", perception])
	)
	_client.perception_gap.connect(func() -> void: _events.append(["perception_gap"]))
	_client.space_described.connect(
		func(description: Dictionary) -> void: _events.append(["space_described", description])
	)
	_client.connect_world(ORIGIN, SCOPE, func() -> String: return "token")
	if open:
		_client._stream.socket_opened(_socket(), SUBPROTOCOL)


func _open(_stream: Object, _is_current: Callable) -> Dictionary:
	_sockets.append(FakeSocket.new())
	return {"socket": _sockets.back()}


func _socket() -> FakeSocket:
	return _sockets.back()


## Loses the socket and opens the reconnect's new one.
func _reopen() -> void:
	_client._stream.socket_closed(_socket())
	var count := _sockets.size()
	_transport.advance(1000)
	_expect(_sockets.size() == count + 1, "a reconnect's new socket")
	_client._stream.socket_opened(_socket(), SUBPROTOCOL)


## The recorded events named `name`, which are then forgotten with every other.
func _only(name: String) -> Array[Array]:
	var named: Array[Array] = _events.filter(func(event: Array) -> bool: return event[0] == name)
	_events.clear()
	return named


func _perception(cursor: String) -> Dictionary:
	return {
		"protocolVersion": 1,
		"type": "perception",
		"cursor": cursor,
		"resolverVersion": "clockgrove-audience-resolver@3",
		"reasonCode": "containing-space",
		"modality": "sound",
		"detailLevel": "reduced",
		"spaceId": "beacon.hall",
		"simulationTime": "79200000",
		"description": "You hear footsteps on the stairs.",
	}


## A full-detail perception that carries `text` as speech.
func _spoken(text: String) -> Dictionary:
	var record := _perception("cursor-1")
	record.detailLevel = "full"
	record.speech = _speech(text)
	return record


func _speech(text: String) -> Dictionary:
	return {"kind": "whisper", "speakerPersonaId": "persona.ada", "text": text}


func _control(fields: Dictionary) -> String:
	var control := {"protocolVersion": 1}
	control.merge(fields)
	return JSON.stringify(control)


func _send(control: Dictionary) -> void:
	_client._stream.socket_text(_socket(), JSON.stringify(control))


func _snapshot(revision: String, audience: String) -> void:
	var projection := SCOPE.duplicate()
	(
		projection
		. merge(
			{
				"privacyClass": "public_scene",
				"compatibility": {"projectionVersion": 2, "clientVersion": 1},
				"revision": revision,
				"simulationTime": "79200000",
				"weather": {"rainIntensity": 0},
				"hierarchy": [{"spaceId": "beacon.hall", "label": "Hall"}],
				"frames": [],
				"entities": [],
				"interactions": [],
				"feedCursor": "cursor-1",
				"audienceHash": audience,
			}
		)
	)
	_deliver("snapshot", revision, projection)


func _patch(from: String, to: String, audience: String) -> void:
	var payload := {
		"fromRevision": from,
		"toRevision": to,
		"operations": [{"op": "set_clock", "simulationTime": "79260000"}],
		"sourceEventIds": [],
		"audienceHash": audience,
	}
	_deliver("patch", to, payload)


func _deliver(type: String, revision: String, payload: Dictionary) -> void:
	_messages += 1
	var message := SCOPE.duplicate()
	(
		message
		. merge(
			{
				"protocolVersion": 1,
				"messageId": "message-%d" % _messages,
				"sentAt": SENT_AT,
				"lane": "projection",
				"type": type,
				"projectionRevision": revision,
				"payload": payload,
			}
		)
	)
	_send(message)


func _expect(condition: bool, what: String) -> void:
	if not condition:
		_failures.append("%s: expected %s" % [_current, what])
