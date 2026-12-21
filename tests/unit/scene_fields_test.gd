## The scene fields a game simulates and renders, as ClockgroveClient exposes them: entities'
## physical properties, the environment, each movement's route, speed and destination, and each
## cue's position, as typed data with a change signal, in metres. These drive the real client and
## `scene_stream.gd` with snapshot, patch and cue frames on a fake socket. Run from the repository
## root (any further arguments name the tests to run; `bash scripts/gdscript-check.sh` runs them
## all):
##
##   bash scripts/godot.sh --headless --no-header --path . \
##     --script res://tests/unit/scene_fields_test.gd
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")
const Types := preload("res://addons/clockgrove/scene_types.gd")
const Decoder := preload("res://addons/clockgrove/scene_decoder.gd")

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

	func send_text(_text: String) -> void:
		pass

	func close() -> void:
		pass


## A clock that never moves: no timer runs.
class FakeTransport:
	extends RefCounted
	var _next_timer := 0

	func now() -> int:
		return 0

	func random() -> float:
		return 0.5

	func schedule(_ms: int, _callback: Callable) -> int:
		_next_timer += 1
		return _next_timer

	func cancel(_id: int) -> void:
		pass


var _failures: Array[String] = []
var _ran := 0
var _current := ""
var _client: Client
var _socket: FakeSocket
var _messages := 0
var _events: Array[Array] = []


func _initialize() -> void:
	var only := OS.get_cmdline_user_args()
	var tests := {
		"physics is typed and signalled when added, changed or removed": _test_physics,
		"physics surfaces are decoded strictly": _test_physics_surfaces,
		"the environment is typed and signalled when it differs": _test_environment,
		"a movement's route, speed and destination are in metres": _test_movement,
		"a cue with a pose is positioned after it is received": _test_cue,
		"to_pose builds a pose the world accepts and to_position reads back": _test_pose,
		"a discarded scene signals nothing and the next projection afresh": _test_discard,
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


func _test_physics() -> void:
	_start()
	_snapshot("1", _projection())
	var added := _only("physics")
	_expect(added.size() == 1 and added[0][1] == "fixture.crate", "the crate's physics, once")
	var physics: Types.Physics = added[0][2] if added.size() == 1 else null
	_expect(physics != null and physics.movable and not physics.breakable, "movable, unbreakable")
	_expect(physics != null and physics.mass_grams == 12000, "the mass in grams")
	_expect(physics != null and physics.material == "oak" and physics.shape == "box", "oak box")
	_expect(physics != null and is_equal_approx(physics.friction, 0.6), "the friction")
	_expect(physics != null and is_equal_approx(physics.restitution, 0.2), "the restitution")
	var surface := physics.physics_material() if physics != null else PhysicsMaterial.new()
	_expect(is_equal_approx(surface.friction, 0.6), "the body's friction")
	_expect(is_equal_approx(surface.bounce, 0.2), "the body's bounce is the restitution")
	_expect(_client.physics("fixture.crate").equals(physics), "physics() reads the same")
	_expect(_client.physics("fixture.keeper") == null, "no physics for an entity without")
	_expect(_client.physics("fixture.nobody") == null, "no physics for an absent entity")

	_patch("1", "2", [{"op": "set_clock", "simulationTime": "79260000"}])
	_expect(_events.is_empty(), "no field signal when no field changed, not %s" % [_events])

	var crate := _crate()
	crate.physics.mass = 9000
	crate.physics.breakable = true
	_patch("2", "3", [{"op": "upsert_entity", "entity": crate}])
	var changed := _only("physics")
	_expect(changed.size() == 1 and changed[0][1] == "fixture.crate", "the changed physics")
	_expect(changed.size() == 1 and changed[0][2].mass_grams == 9000, "the new mass")
	_expect(changed.size() == 1 and changed[0][2].breakable, "now breakable")

	crate.physics.friction = 0.03
	_patch("3", "4", [{"op": "upsert_entity", "entity": crate}])
	changed = _only("physics")
	_expect(changed.size() == 1 and changed[0][1] == "fixture.crate", "friction alone signals")
	_expect(
		changed.size() == 1 and is_equal_approx(changed[0][2].friction, 0.03), "the new friction"
	)

	var keeper := _keeper()
	keeper.physics = {
		"movable": true,
		"breakable": false,
		"mass": 70000,
		"material": "flesh",
		"shape": "capsule",
		"friction": 1,
		"restitution": 0,
	}
	_patch("4", "5", [{"op": "upsert_entity", "entity": keeper}])
	var keeper_added := _only("physics")
	_expect(keeper_added.size() == 1 and keeper_added[0][1] == "fixture.keeper", "added physics")
	_expect(keeper_added.size() == 1 and keeper_added[0][2].shape == "capsule", "a capsule")
	_expect(
		keeper_added.size() == 1 and keeper_added[0][2].friction == 1.0,
		"an integer friction is accepted"
	)

	_patch("5", "6", [{"op": "remove_entity", "objectId": "fixture.crate"}])
	_expect(_only("physics") == [["physics", "fixture.crate", null]], "removed: null")
	_expect(_client.physics("fixture.crate") == null, "physics() is null once removed")


func _test_physics_surfaces() -> void:
	var at := "payload.entities[0].physics"
	var cases := [
		[{"friction": 0.03, "restitution": 0.1}, ""],
		[{"friction": 0, "restitution": 0}, ""],
		[{"friction": 2, "restitution": 1}, ""],
		[{"friction": 2.5}, at + ".friction is out of range"],
		[{"friction": -0.1}, at + ".friction is out of range"],
		[{"restitution": 1.5}, at + ".restitution is out of range"],
		[{"friction": "0.6"}, at + ".friction is not a number"],
		[{"restitution": null}, at + ".restitution is missing"],
		[{"grip": 1}, at + ".grip is not a known field"],
	]
	for case: Array in cases:
		var projection := _projection()
		var physics: Dictionary = projection.entities[0].physics
		physics.merge(case[0], true)
		if case[0].get("restitution", 0) == null:
			physics.erase("restitution")
		var frame := SCOPE.duplicate()
		(
			frame
			. merge(
				{
					"protocolVersion": 1,
					"messageId": "message-surface",
					"sentAt": SENT_AT,
					"lane": "projection",
					"type": "snapshot",
					"payload": projection,
					"projectionRevision": "1",
				}
			)
		)
		var message := Decoder.decode_frame(JSON.stringify(frame), SCOPE)
		if case[1].is_empty():
			_expect(message.kind == "snapshot", "%s decodes, not %s" % [case[0], message])
		else:
			_expect(
				message.kind == "broken" and message.get("error") == case[1],
				"%s: %s, not %s" % [case[0], case[1], message]
			)


func _test_environment() -> void:
	_start()
	_snapshot("1", _projection())
	var first := _only("environment")
	_expect(first.size() == 1, "the environment of the first projection")
	var environment: Types.Weather = first[0][1] if first.size() == 1 else null
	_expect(environment != null and environment.has_cycle, "a day cycle")
	_expect(environment != null and environment.phase == "night", "the phase")
	_expect(environment != null and environment.light_band == "dark", "the light band")
	_expect(environment != null and environment.temperature_band == "cool", "the temperature band")
	_expect(environment != null and environment.rain_intensity == 2500, "the rain in basis points")
	_expect(environment != null and environment.day_length_ms == 86400000, "the day's length")
	_expect(environment != null and environment.time_of_day_ms == 79200000, "the time of day")
	_expect(
		environment != null and is_equal_approx(environment.day_fraction(), 79200.0 / 86400.0),
		"the time of day as a fraction"
	)
	_expect(_client.environment().equals(environment), "environment() reads the same")

	var dawn := {
		"rainIntensity": 0,
		"environment":
		{
			"phase": "dawn",
			"lightBand": "dim",
			"temperatureBand": "mild",
			"dayLengthMs": "86400000",
			"timeOfDayMs": "21600000",
		},
	}
	_patch("1", "2", [{"op": "set_weather", "weather": dawn}])
	var changed := _only("environment")
	_expect(changed.size() == 1, "the changed environment")
	environment = changed[0][1] if changed.size() == 1 else Types.Weather.new()
	_expect(environment.phase == "dawn" and environment.light_band == "dim", "dawn, dim")
	_expect(environment.temperature_band == "mild", "mild")
	_expect(environment.rain_intensity == 0, "no rain")
	_expect(is_equal_approx(environment.day_fraction(), 0.25), "a quarter of the day")

	_patch("2", "3", [{"op": "set_weather", "weather": {"rainIntensity": 4000}}])
	changed = _only("environment")
	_expect(changed.size() == 1, "the environment gone, the rain changed")
	environment = changed[0][1] if changed.size() == 1 else Types.Weather.new()
	_expect(environment.rain_intensity == 4000, "the new rain")
	_expect(not environment.has_cycle and environment.phase.is_empty(), "no day cycle")
	_expect(environment.light_band.is_empty() and environment.temperature_band.is_empty(), "none")
	_expect(environment.time_of_day_ms == 0 and environment.day_fraction() == 0.0, "no time")

	_patch("3", "4", [{"op": "set_weather", "weather": {"rainIntensity": 4000}}])
	_expect(_only("environment").is_empty(), "the same weather again is not signalled")


func _test_movement() -> void:
	_start()
	_snapshot("1", _projection())
	var first := _only("movement")
	_expect(first.size() == 1 and first[0][1] == "fixture.keeper", "the keeper's movement")
	var movement: Types.Movement = first[0][2] if first.size() == 1 else Types.Movement.new()
	_expect(movement.status == "active" and movement.started_at == "79100000", "active, started")
	_expect(movement.ended_at.is_empty(), "not ended")
	_expect(movement.frame_id == "frame.yard", "in the mover's pose frame")
	_expect(
		(
			movement.waypoints.size() == 2
			and movement.waypoints[0].is_equal_approx(Vector3.ZERO)
			and movement.waypoints[1].is_equal_approx(Vector3(10, 0, -5))
		),
		"the route in metres (centimetres with one fractional digit), not %s" % movement.waypoints
	)
	_expect(movement.destination.is_equal_approx(Vector3(10, 0, -5)), "the destination in metres")
	_expect(movement.units_per_second == "1500", "the speed as on the wire")
	_expect(is_equal_approx(movement.speed, 1.5), "the speed in metres per second")
	_expect(_client.movement("fixture.keeper").equals(movement), "movement() reads the same")
	_expect(_client.movement("fixture.crate") == null, "no movement for an entity without")

	var walk := _walk()
	walk.status = "completed"
	walk.endedAt = "79106000"
	_patch("1", "2", [{"op": "set_movements", "movements": [walk]}])
	var changed := _only("movement")
	_expect(changed.size() == 1, "the changed movement")
	movement = changed[0][2] if changed.size() == 1 else Types.Movement.new()
	_expect(movement.status == "completed" and movement.ended_at == "79106000", "completed")

	_patch("2", "3", [{"op": "set_movements", "movements": []}])
	_expect(_only("movement") == [["movement", "fixture.keeper", null]], "removed: null")
	_expect(_client.movement("fixture.keeper") == null, "movement() is null once removed")


func _test_cue() -> void:
	_start()
	_snapshot("1", _projection())
	_events.clear()
	var cue := {
		"kind": "footstep",
		"objectId": "fixture.keeper",
		"reference": "step",
		"expiresAt": "2026-12-02T09:20:46.918Z",
		"dedupeKey": "fixture.keeper:step:1",
		"pose": {"frameId": "frame.hall", "frameVersion": 1, "coordinates": ["1500", "0", "-250"]},
		"sourceEventId": "event-1",
	}
	_cue(cue)
	_expect(_events.size() == 2, "received, then positioned, not %s" % [_events])
	_expect(_events.size() == 2 and _events[0][0] == "cue_received", "received first")
	var positioned: Types.Cue = (
		_events[1][1]
		if _events.size() == 2 and _events[1][0] == "cue_positioned"
		else Types.Cue.new()
	)
	_expect(positioned.kind == "footstep" and positioned.object_id == "fixture.keeper", "the cue")
	_expect(positioned.source_event_id == "event-1", "its source event")
	_expect(positioned.has_position, "a position")
	_expect(positioned.frame_id == "frame.hall" and positioned.frame_version == 1, "its frame")
	_expect(positioned.coordinates == PackedStringArray(["1500", "0", "-250"]), "as on the wire")
	_expect(positioned.position.is_equal_approx(Vector3(1.5, 0, -0.25)), "in metres")
	_expect(positioned.data == _events[0][1], "the cue as received")

	_events.clear()
	cue.dedupeKey = "fixture.keeper:step:2"
	cue.erase("pose")
	cue.erase("sourceEventId")
	_cue(cue)
	_expect(_events.size() == 1 and _events[0][0] == "cue_received", "no pose: only received")

	_events.clear()
	cue.dedupeKey = "fixture.keeper:step:3"
	cue.pose = {"frameId": "frame.gone", "frameVersion": 1, "coordinates": ["1", "2", "3"]}
	_cue(cue)
	_expect(_events.size() == 2, "a pose in a frame not committed is still signalled")
	positioned = _events[1][1] if _events.size() == 2 else Types.Cue.new()
	_expect(not positioned.has_position and positioned.position == Vector3.ZERO, "no position")
	_expect(positioned.frame_id == "frame.gone", "the pose as on the wire")


func _test_pose() -> void:
	var yard := _frame("frame.yard", "centimetre", 1, 3)
	var pose := Types.to_pose(Vector3(1.2344, 0, -0.5), yard)
	_expect(
		pose == {"frameId": "frame.yard", "frameVersion": 1, "coordinates": ["1234", "0", "-500"]},
		"the nearest canonical coordinates, not %s" % pose
	)
	_expect(
		Types.to_position(pose.coordinates, yard).is_equal_approx(Vector3(1.234, 0, -0.5)),
		"read back in metres"
	)
	var map := _frame("frame.map", "metre", 2, 2)
	pose = Types.to_pose(Vector3(3, -1.25, 9), map)
	_expect(pose.coordinates == ["300", "-125"], "one coordinate per dimension, not %s" % pose)
	_expect(
		Types.to_position(pose.coordinates, map).is_equal_approx(Vector3(3, -1.25, 0)),
		"z is 0 in a 2-D frame"
	)
	var mill := _frame("frame.mill", "millimeter", 0, 3)
	_expect(
		Types.to_position(["1500", "-20", "0"], mill).is_equal_approx(Vector3(1.5, -0.02, 0)),
		"millimetres"
	)

	_start()
	_snapshot("1", _projection())
	var crate := _crate()
	crate.pose = Types.to_pose(Vector3(2.5, 0, -1), _client.frame("frame.hall"))
	_patch("1", "2", [{"op": "upsert_entity", "entity": crate}])
	_expect(_client.revision == "2", "the world's patch with that pose is committed")
	var settled: Dictionary = _client.scene.entities[0].pose
	_expect(
		Types.to_position(settled.coordinates, _client.frame("frame.hall")).is_equal_approx(
			Vector3(2.5, 0, -1)
		),
		"at the position it was built from"
	)
	_expect(_client.frame("frame.none").is_empty(), "frame() is empty for an absent frame")


func _test_discard() -> void:
	_start()
	_snapshot("1", _projection())
	_events.clear()
	_client._stream.socket_binary(_socket)
	_expect(_client.status == "unavailable" and _client.scene.is_empty(), "the scene discarded")
	_expect(_events.is_empty(), "no field signal for a discarded scene, not %s" % [_events])
	_expect(_client.environment() == null, "environment() is null with no scene")
	_expect(_client.physics("fixture.crate") == null, "physics() is null with no scene")
	_expect(_client.movement("fixture.keeper") == null, "movement() is null with no scene")
	_client.retry()
	_client._stream.socket_opened(_socket, SUBPROTOCOL)
	_snapshot("1", _projection())
	var names := _events.map(func(event: Array) -> String: return event[0])
	_expect(names.count("physics") == 1, "physics signalled afresh")
	_expect(names.count("environment") == 1, "the environment signalled afresh")
	_expect(names.count("movement") == 1, "the movement signalled afresh")


# --- Helpers ----------------------------------------------------------------------------------


func _start() -> void:
	_events.clear()
	_client = Client.new()
	_client.transport = FakeTransport.new()
	_client.socket_opener = _open
	_client.physics_changed.connect(
		func(id: String, physics: Types.Physics) -> void: _events.append(["physics", id, physics])
	)
	_client.environment_changed.connect(
		func(environment: Types.Weather) -> void: _events.append(["environment", environment])
	)
	_client.movement_changed.connect(
		func(id: String, movement: Types.Movement) -> void:
			_events.append(["movement", id, movement])
	)
	_client.cue_received.connect(
		func(cue: Dictionary) -> void: _events.append(["cue_received", cue])
	)
	_client.cue_positioned.connect(
		func(cue: Types.Cue) -> void: _events.append(["cue_positioned", cue])
	)
	_client.connect_world(ORIGIN, SCOPE, func() -> String: return "token")
	_client._stream.socket_opened(_socket, SUBPROTOCOL)


func _open(_stream: Object, _is_current: Callable) -> Dictionary:
	_socket = FakeSocket.new()
	return {"socket": _socket}


## The recorded events named `name`, which are then forgotten with every other.
func _only(name: String) -> Array[Array]:
	var named := _events.filter(func(event: Array) -> bool: return event[0] == name)
	_events.clear()
	var typed: Array[Array] = []
	typed.assign(named)
	return typed


func _snapshot(revision: String, projection: Dictionary) -> void:
	projection.revision = revision
	_deliver("projection", "snapshot", revision, projection)


func _patch(from: String, to: String, operations: Array) -> void:
	var payload := {
		"fromRevision": from,
		"toRevision": to,
		"operations": operations,
		"sourceEventIds": [],
		"audienceHash": "audience",
	}
	_deliver("projection", "patch", to, payload)


func _cue(payload: Dictionary) -> void:
	_deliver("transient", "cue", "", payload)


func _deliver(lane: String, type: String, revision: String, payload: Dictionary) -> void:
	_messages += 1
	var message := SCOPE.duplicate()
	(
		message
		. merge(
			{
				"protocolVersion": 1,
				"messageId": "message-%d" % _messages,
				"sentAt": SENT_AT,
				"lane": lane,
				"type": type,
				"payload": payload,
			}
		)
	)
	if not revision.is_empty():
		message.projectionRevision = revision
	_client._stream.socket_text(_socket, JSON.stringify(message))
	_expect(_client.status != "unavailable", "%s %s accepted" % [lane, type])


func _projection() -> Dictionary:
	var projection := SCOPE.duplicate()
	(
		projection
		. merge(
			{
				"privacyClass": "public_scene",
				"compatibility": {"projectionVersion": 2, "clientVersion": 1},
				"revision": "1",
				"simulationTime": "79200000",
				"weather":
				{
					"rainIntensity": 2500,
					"environment":
					{
						"phase": "night",
						"lightBand": "dark",
						"temperatureBand": "cool",
						"dayLengthMs": "86400000",
						"timeOfDayMs": "79200000",
					},
				},
				"hierarchy": [{"spaceId": "beacon.hall", "label": "Hall"}],
				"frames":
				[_frame("frame.hall", "metre", 3, 3), _frame("frame.yard", "centimetre", 1, 3)],
				"entities": [_crate(), _keeper()],
				"interactions": [],
				"feedCursor": "cursor-1",
				"audienceHash": "audience",
				"movements": [_walk()],
			}
		)
	)
	return projection


func _frame(frame_id: String, unit: String, digits: int, dimensions: int) -> Dictionary:
	var names := ["x", "y", "z"].slice(0, dimensions)
	var zero := ["0", "0", "0"].slice(0, dimensions)
	return {
		"frameId": frame_id,
		"version": 1,
		"dimensions": dimensions,
		"unit": {"name": unit, "fractionalDigits": digits},
		"axes":
		{
			"axes":
			names.map(
				func(axis: String) -> Dictionary: return {"name": axis, "positiveDirection": axis}
			)
		},
		"origin": zero,
		"gravity": {"kind": "constant-vector", "vector": zero},
	}


func _crate() -> Dictionary:
	return {
		"objectId": "fixture.crate",
		"archetypeId": "crate",
		"pose": {"frameId": "frame.hall", "frameVersion": 1, "coordinates": ["1000", "0", "2500"]},
		"presentation": {"kind": "placeholder", "label": "Crate"},
		"physics":
		{
			"movable": true,
			"breakable": false,
			"mass": 12000,
			"material": "oak",
			"shape": "box",
			"friction": 0.6,
			"restitution": 0.2,
		},
	}


func _keeper() -> Dictionary:
	return {
		"objectId": "fixture.keeper",
		"archetypeId": "keeper",
		"pose": {"frameId": "frame.yard", "frameVersion": 1, "coordinates": ["0", "0", "0"]},
		"presentation": {"kind": "placeholder", "label": "Keeper"},
	}


func _walk() -> Dictionary:
	return {
		"objectId": "fixture.keeper",
		"status": "active",
		"startedAt": "79100000",
		"waypoints": [["0", "0", "0"], ["10000", "0", "-5000"]],
		"destination": ["10000", "0", "-5000"],
		"unitsPerSecond": "1500",
	}


func _expect(condition: bool, what: String) -> void:
	if not condition:
		_failures.append("%s: expected %s" % [_current, what])
