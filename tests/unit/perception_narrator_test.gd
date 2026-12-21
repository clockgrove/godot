## The captions, screen-reader announcements and speech a player relies on, as ClockgroveNarrator
## gives them from a ClockgroveClient's perceptions and space descriptions, and the switches
## ClockgroveAccessibilitySettings offers for them. These run the narrator in the tree with a client
## on a fake socket, a clock only the test moves and a settings file of their own. Run from the
## repository root (any further arguments name the tests to run; `bash scripts/gdscript-check.sh`
## runs them all):
##
##   bash scripts/godot.sh --headless --no-header --path . \
##     --script res://tests/unit/perception_narrator_test.gd
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")
const Narrator := preload("res://addons/clockgrove/perception_narrator.gd")
const Settings := preload("res://addons/clockgrove/accessibility_settings.gd")

const ORIGIN := "https://world.example"
const SCOPE := {
	"tenantId": "tenantid_test",
	"worldId": "worldid_test",
	"timelineId": "timelineid_test",
	"spaceId": "beacon.hall",
}
const SUBPROTOCOL := "clockgrove.scene.v1"
const SENT_AT := "2026-12-02T09:20:45.918Z"
const SETTINGS_PATH := "user://perception_narrator_test.cfg"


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
var _narrator: Narrator
var _camera: Camera3D
var _transport: FakeTransport
var _sockets: Array[FakeSocket] = []
var _messages := 0
var _events: Array[Array] = []


func _initialize() -> void:
	# The root enters the tree only after _initialize; the narrator needs to be inside it.
	_run.call_deferred()


func _run() -> void:
	var only := OS.get_cmdline_user_args()
	var tests := {
		"a perception is captioned with the direction it came from": _test_direction,
		"captions and speech are switched and kept across a reload": _test_settings,
		"announcements are rate-limited and grouped, captions are not": _test_rate_limit,
		"the describe action asks for the space and reads it at once": _test_describe,
		"a whisper to the player is read after a burst": _test_direct_kept,
		"every whisper to the player is read, in arrival order": _test_direct_order,
		"the words of a decoded whisper are read": _test_speech_words,
		"speech repeats each announcement only while it is on": _test_speech,
		"the settings panel follows and changes the narrator": _test_panel,
	}
	for title: String in tests:
		if only.is_empty() or only.has(title):
			_ran += 1
			_current = title
			var before := _failures.size()
			tests[title].call()
			_stop()
			print("%s %s" % ["ok  " if _failures.size() == before else "FAIL", title])
	if _ran == 0:
		_failures.append("no test is named %s" % [only])
	for failure in _failures:
		printerr(failure)
	print("%d tests, %d failures" % [_ran, _failures.size()])
	quit(1 if not _failures.is_empty() else 0)


# --- The tests --------------------------------------------------------------------------------


func _test_direction() -> void:
	_start()
	_snapshot()
	_camera = Camera3D.new()
	root.add_child(_camera)
	_camera.make_current()
	_perceive("A loud thud from the crate!", "fixture.crate")
	_expect(_captions() == ["A loud thud from the crate, to your left!"], "left of the camera")
	_perceive("The keeper coughs.", "fixture.keeper")
	_expect(_captions() == ["The keeper coughs, behind."], "behind the camera")
	_camera.rotation = Vector3(0, PI / 2, 0)
	_perceive("A loud thud from the crate", "fixture.crate")
	_expect(_captions() == ["A loud thud from the crate, ahead."], "ahead once the camera turns")
	_perceive("Footsteps on the stairs.", "fixture.ghost")
	_expect(_captions() == ["Footsteps on the stairs."], "no pose: the description unchanged")
	_camera.free()
	_camera = null
	_perceive("The keeper coughs.", "fixture.keeper")
	_expect(_captions() == ["The keeper coughs."], "no camera: the description unchanged")


func _test_settings() -> void:
	_start()
	_expect(_narrator.captions_enabled, "captions on by default")
	_expect(not _narrator.speech_enabled, "speech off by default")
	_narrator.captions_enabled = false
	_narrator.speech_enabled = true
	_perceive("The keeper coughs.", "")
	_expect(_captions().is_empty(), "no caption while captions are off")
	_reload()
	_expect(not _narrator.captions_enabled, "captions stay off after a reload")
	_expect(_narrator.speech_enabled, "speech stays on after a reload")
	_narrator.captions_enabled = true
	_reload()
	_expect(_narrator.captions_enabled, "captions back on after a reload")
	_perceive("The keeper coughs.", "")
	_expect(_captions() == ["The keeper coughs."], "captioned again")


func _test_rate_limit() -> void:
	_start()
	_perceive("One.", "")
	_expect(_named("announced") == ["One."], "the first perception announced at once")
	for text: String in ["Two.", "Three.", "Four.", "Five."]:
		_transport.advance(100)
		_perceive(text, "")
	_expect(_named("captioned").size() == 5, "every perception captioned")
	_expect(_named("announced").is_empty(), "nothing more announced inside the interval")
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS - 401)
	_expect(_named("announced").is_empty(), "nothing before the interval ends")
	_transport.advance(1)
	_expect(_named("announced") == ["Three. Four. Five."], "the latest three, grouped")
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS * 2)
	_expect(_named("announced").is_empty(), "nothing more once they are read")


func _test_describe() -> void:
	_start()
	var sent_before := _socket().sent.size()
	var press := InputEventAction.new()
	press.action = Narrator.DESCRIBE_ACTION
	press.pressed = true
	_narrator._unhandled_input(press)
	_expect(_socket().sent.size() == sent_before + 1, "one control sent")
	_expect(
		_socket().sent.back() == _control({"type": "describe_space"}),
		"describe_space, not %s" % _socket().sent.back()
	)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_F2
	key.pressed = true
	_narrator._unhandled_input(key)
	_expect(_socket().sent.size() == sent_before + 2, "F2 asks again")
	_perceive("One.", "")
	_perceive("Two.", "")
	_events.clear()
	(
		_client
		. space_described
		. emit(
			{
				"name": "Hall",
				"description": "A long hall lit by a beacon.",
				"exits": [{"name": "north door", "to": "beacon.yard"}],
				"entities": [{"id": "fixture.keeper", "name": "Keeper"}],
			}
		)
	)
	var text := "Hall. A long hall lit by a beacon. Exits: north door. You see: Keeper."
	_expect(_named("announced") == [text], "the description announced inside the interval")
	_expect(_named("captioned") == [text], "and captioned")
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS)
	_expect(_named("announced") == ["Two."], "the waiting perception after it")


func _test_direct_kept() -> void:
	_start()
	_perceive("One.", "")
	_expect(_named("announced") == ["One."], "the first perception announced at once")
	_perceive("A visitor whispers to you.", "", "direct-target")
	for text: String in ["Step one.", "Step two.", "Step three.", "Step four.", "A door shuts."]:
		_perceive(text, "")
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS)
	var announced := _named("announced")
	var expected := "A visitor whispers to you. Step three. Step four. A door shuts."
	_expect(announced == [expected], "the whisper and the latest three, not %s" % [announced])


func _test_direct_order() -> void:
	_start()
	_perceive("One.", "")
	_named("announced")
	var arrivals := [
		["Rain.", ""],
		["First whisper.", "direct-target"],
		["Wind.", ""],
		["Bell.", ""],
		["Second whisper.", "direct-target"],
		["Steps.", ""],
		["Door.", ""],
		["Third whisper.", "direct-target"],
		["Owl.", ""],
	]
	for arrival: Array in arrivals:
		_perceive(arrival[0], "", arrival[1])
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS - 1)
	_expect(_named("announced").is_empty(), "nothing inside the interval")
	_transport.advance(1)
	var announced := _named("announced")
	_expect(announced.size() == 1, "one announcement in the interval, not %s" % [announced])
	var text: String = announced[0] if announced.size() == 1 else ""
	var at := -1
	for whisper: String in ["First whisper.", "Second whisper.", "Third whisper."]:
		var index := text.find(whisper)
		_expect(index > at, "%s after the one before it in %s" % [whisper, text])
		at = index
	_expect(text.contains("Steps. Door."), "the latest others kept in %s" % text)
	_expect(not text.contains("Rain."), "the oldest other dropped from %s" % text)
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS * 2)
	_expect(_named("announced").is_empty(), "nothing more once they are read")


func _test_speech_words() -> void:
	_start()
	_snapshot()
	_events.clear()
	_send(
		{
			"protocolVersion": 1,
			"type": "perception",
			"cursor": "cursor-1",
			"resolverVersion": "clockgrove-audience-resolver@3",
			"reasonCode": "direct-target",
			"modality": "sound",
			"detailLevel": "full",
			"spaceId": "beacon.hall",
			"simulationTime": "79200000",
			"description": "A visitor whispers to you.",
			"speech":
			{"kind": "whisper", "speakerPersonaId": "persona.ada", "text": "Meet me at dawn."},
		}
	)
	var announced := _named("announced")
	_expect(
		announced == ['A visitor whispers to you. "Meet me at dawn."'],
		"the words read, not %s" % [announced]
	)


func _test_speech() -> void:
	_start()
	_perceive("One.", "")
	_expect(_named("speech_requested").is_empty(), "no speech while it is off")
	_events.clear()
	_narrator.speech_enabled = true
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS)
	_perceive("Two.", "")
	_perceive("Three.", "")
	_client.perception_gap.emit()
	_transport.advance(Narrator.ANNOUNCE_INTERVAL_MS)
	var announced := _named("announced")
	_expect(announced == ["Two.", "Three. " + Narrator.GAP_TEXT], "announced %s" % [announced])
	_expect(_named("speech_requested") == announced, "each announcement spoken")


func _test_panel() -> void:
	_start()
	var panel := Settings.new()
	panel.narrator = _narrator
	var captions: CheckButton = panel._captions
	var speech: CheckButton = panel._speech
	_expect(captions.button_pressed and not speech.button_pressed, "the switches follow it")
	speech.button_pressed = true
	captions.button_pressed = false
	_expect(_narrator.speech_enabled and not _narrator.captions_enabled, "the switches change it")
	_narrator.speech_enabled = false
	_expect(not speech.button_pressed, "a change on the narrator shows on the switch")
	panel.free()


# --- Helpers ----------------------------------------------------------------------------------


func _start() -> void:
	_events.clear()
	_sockets.clear()
	_transport = FakeTransport.new()
	_client = Client.new()
	_client.transport = _transport
	_client.socket_opener = _open
	_client.connect_world(ORIGIN, SCOPE, func() -> String: return "token")
	_client._stream.socket_opened(_socket(), SUBPROTOCOL)
	_narrate()


func _narrate() -> void:
	_narrator = Narrator.new()
	_narrator.transport = _transport
	_narrator.settings_path = SETTINGS_PATH
	_narrator.client = _client
	for name: String in ["captioned", "announced", "speech_requested"]:
		_narrator.connect(name, func(text: String) -> void: _events.append([name, text]))
	root.add_child(_narrator)


## A new narrator in place of the current one, reading the same settings file.
func _reload() -> void:
	_narrator.free()
	_narrate()


func _stop() -> void:
	for node: Node in [_narrator, _camera, _client]:
		if node != null:
			node.free()
	_narrator = null
	_camera = null
	_client = null
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SETTINGS_PATH))


func _open(_stream: Object, _is_current: Callable) -> Dictionary:
	_sockets.append(FakeSocket.new())
	return {"socket": _sockets.back()}


func _socket() -> FakeSocket:
	return _sockets.back()


func _perceive(description: String, actor_id: String, reason_code := "") -> void:
	var perception := {"description": description}
	if not actor_id.is_empty():
		perception.actorId = actor_id
	if not reason_code.is_empty():
		perception.reasonCode = reason_code
	_client.perceived.emit(perception)


## The texts of the recorded events named `name`, which are then forgotten.
func _named(name: String) -> Array[String]:
	var texts: Array[String] = []
	var rest: Array[Array] = []
	for event in _events:
		if event[0] == name:
			texts.append(event[1])
		else:
			rest.append(event)
	_events = rest
	return texts


## The captions since the last call; every other event is forgotten.
func _captions() -> Array[String]:
	var texts := _named("captioned")
	_events.clear()
	return texts


func _control(fields: Dictionary) -> String:
	var control := {"protocolVersion": 1}
	control.merge(fields)
	return JSON.stringify(control)


func _send(control: Dictionary) -> void:
	_client._stream.socket_text(_socket(), JSON.stringify(control))


## Commits a scene with the crate 2 m to the left of the origin and the keeper 3 m behind it, both
## in a frame in metres.
func _snapshot() -> void:
	var projection := SCOPE.duplicate()
	(
		projection
		. merge(
			{
				"privacyClass": "public_scene",
				"compatibility": {"projectionVersion": 2, "clientVersion": 1},
				"revision": "1",
				"simulationTime": "79200000",
				"weather": {"rainIntensity": 0},
				"hierarchy": [{"spaceId": "beacon.hall", "label": "Hall"}],
				"frames": [_frame()],
				"entities":
				[
					_entity("fixture.crate", ["-2000", "0", "0"]),
					_entity("fixture.keeper", ["0", "0", "3000"]),
				],
				"interactions": [],
				"feedCursor": "cursor-1",
				"audienceHash": "audience",
			}
		)
	)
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
				"type": "snapshot",
				"projectionRevision": "1",
				"payload": projection,
			}
		)
	)
	_send(message)
	_expect(_client.status == "ready", "the scene committed, not %s" % _client.status)


func _frame() -> Dictionary:
	return {
		"frameId": "frame.hall",
		"version": 1,
		"dimensions": 3,
		"unit": {"name": "metre", "fractionalDigits": 3},
		"axes":
		{
			"axes":
			["x", "y", "z"].map(
				func(axis: String) -> Dictionary: return {"name": axis, "positiveDirection": axis}
			)
		},
		"origin": ["0", "0", "0"],
		"gravity": {"kind": "constant-vector", "vector": ["0", "0", "0"]},
	}


func _entity(object_id: String, coordinates: Array) -> Dictionary:
	return {
		"objectId": object_id,
		"archetypeId": "placeholder",
		"pose": {"frameId": "frame.hall", "frameVersion": 1, "coordinates": coordinates},
		"presentation": {"kind": "placeholder", "label": object_id},
	}


func _expect(condition: bool, what: String) -> void:
	if not condition:
		_failures.append("%s: expected %s" % [_current, what])
