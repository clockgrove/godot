## Strict decoding of the scene socket's server frames, and patch application, as the scene
## protocol specifies (docs/protocols/scene-protocol.md at the pinned engine commit). Every object
## is closed: an unknown field, a missing field, a wrong type or an empty string is refused. A
## present version field is checked before the shape, so a newer peer gets its stable
## compatibility code.
##
## JSON comes from Godot's JSON parser, which reads every number as a float; integers are checked
## as integral floats within +-(2^53 - 1) and stay floats in the decoded projection.
extends RefCounted

const Revision := preload("revision.gd")

const SCOPE_KEYS: Array[String] = ["tenantId", "worldId", "timelineId", "spaceId"]
const MAX_SAFE_INTEGER := 9007199254740991
const PROJECTION_OPTIONAL_FIELDS: Array[String] = [
	"pack", "routes", "movements", "activities", "surfaces"
]
const OPERATION_FIELDS := {
	"upsert_entity": "entity",
	"remove_entity": "objectId",
	"upsert_frame": "frame",
	"remove_frame": "frameId",
	"set_clock": "simulationTime",
	"set_weather": "weather",
	"upsert_space": "space",
	"remove_space": "spaceId",
	"upsert_interaction": "interaction",
	"remove_interaction": "objectId",
	"set_feed_cursor": "feedCursor",
	"set_compatibility": "compatibility",
	"set_private_cognition": "entries",
	"set_pack": "pack",
	"set_routes": "routes",
	"set_movements": "movements",
	"set_activities": "activities",
	"set_surfaces": "surfaces",
}
const RECOVERY_REASONS: Array[String] = [
	"snapshot_required",
	"revision_unavailable",
	"backpressure",
	"runtime_restarted",
]
const DISCONNECT_REASONS: Array[String] = [
	"malformed_control",
	"unsupported_protocol",
	"unauthorized",
	"stale_authority_epoch",
	"authentication_expired",
	"internal_error",
]
## The snapshot lists a world sends absent rather than empty.
const OPTIONAL_LISTS: Array[String] = ["routes", "movements", "activities"]
const UNIT_NAMES: Array[String] = [
	"metre", "meter", "centimetre", "centimeter", "millimetre", "millimeter"
]
const INTERACTION_MODES: Array[String] = [
	"inspectable", "reactive", "cognitive", "interpreted", "canonical"
]
const ACTION_KINDS: Array[String] = [
	"talk", "observe", "inspect", "remember", "history", "influence", "why"
]
const DISABLED_REASONS: Array[String] = ["command_grant_required", "conversation_not_permitted"]
const CUE_KINDS: Array[String] = [
	"footstep", "splash", "particle", "sound", "emote", "hover_hint", "animation_transition"
]

static var _signed := RegEx.create_from_string("^(0|-?[1-9][0-9]*)$")
static var _timestamp := RegEx.create_from_string(
	"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\\.([0-9]{1,9}))?Z$"
)
# A subprotocol is an HTTP token; a JWT's base64url segments and dots all are.
static var _ticket := RegEx.create_from_string("^[A-Za-z0-9_.-]{1,4096}$")
static var _traceparent := RegEx.create_from_string(
	"^([0-9a-f]{2})-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})$"
)

var error := ""


## Decodes one server text frame received on a socket for `scope`. Answers a Dictionary whose
## `kind` is `snapshot`, `patch`, `cue`, `recovery`, `disconnect`, `compatibility` (with `code` and
## `older`, true for an older server's version) or `broken` (with `error`).
static func decode_frame(text: String, scope: Dictionary) -> Dictionary:
	var value: Variant = JSON.parse_string(text)
	if not value is Dictionary:
		return {"kind": "broken", "error": "the frame is not a JSON object"}
	var decoder := new()
	var compatibility := decoder._compatibility_code(value)
	if not compatibility.is_empty():
		return compatibility
	var decoded := decoder._frame(value, scope)
	if decoded.is_empty():
		return {"kind": "broken", "error": decoder.error}
	return decoded


## Applies a decoded patch to a copy of `projection` and validates the result as a whole snapshot.
## Answers the new projection, or an empty Dictionary when the result is invalid.
static func apply_patch(projection: Dictionary, patch: Dictionary) -> Dictionary:
	var next: Dictionary = projection.duplicate(true)
	for operation: Dictionary in patch.operations:
		var field: String = OPERATION_FIELDS[operation.op]
		var value: Variant = operation[field]
		match operation.op:
			"upsert_entity":
				_upsert(next.entities, "objectId", value)
			"remove_entity":
				_remove(next.entities, "objectId", value)
			"upsert_frame":
				_upsert(next.frames, "frameId", value)
			"remove_frame":
				_remove(next.frames, "frameId", value)
			"set_clock", "set_weather", "set_feed_cursor", "set_compatibility", "set_pack":
				next[field] = value
			"upsert_space":
				_upsert(next.hierarchy, "spaceId", value)
			"remove_space":
				_remove(next.hierarchy, "spaceId", value)
			"upsert_interaction":
				_upsert(next.interactions, "entityId", value)
			"remove_interaction":
				_remove(next.interactions, "entityId", value)
			"set_private_cognition":
				next.privateCognition = value
			"set_routes", "set_movements", "set_activities":
				_set_list(next, field, value)
			"set_surfaces":
				if value == null:
					next.erase("surfaces")
				else:
					next.surfaces = value
	next.revision = patch.to
	_drop_removed_references(next)
	var decoder := new()
	if not decoder._projection(next, "projection"):
		return {}
	return next


static func _upsert(list: Array, key: String, item: Dictionary) -> void:
	for index in list.size():
		if list[index][key] == item[key]:
			list[index] = item
			return
	list.append(item)


static func _remove(list: Array, key: String, id: String) -> void:
	for index in list.size():
		if list[index][key] == id:
			list.remove_at(index)
			return


static func _set_list(projection: Dictionary, field: String, list: Array) -> void:
	if list.is_empty():
		projection.erase(field)
	else:
		projection[field] = list


static func _drop_removed_references(projection: Dictionary) -> void:
	var projected := {}
	for entity: Dictionary in projection.entities:
		projected[entity.objectId] = true
	if projection.has("privateCognition"):
		projection.privateCognition = projection.privateCognition.filter(
			func(entry: Dictionary) -> bool: return projected.has(entry.actorId)
		)
	for field: String in ["movements", "activities"]:
		if projection.has(field):
			_set_list(
				projection,
				field,
				projection[field].filter(
					func(item: Dictionary) -> bool: return projected.has(item.objectId)
				)
			)
	if projection.has("surfaces"):
		var zones: Array = projection.surfaces.zones.filter(
			func(zone: Dictionary) -> bool:
				return zone.host.kind != "object" or projected.has(zone.host.objectId)
		)
		for zone: Dictionary in zones:
			for mark: Dictionary in zone.marks:
				if mark.actorId != null and not projected.has(mark.actorId):
					mark.actorId = null
		projection.surfaces.zones = zones


## A key that orders RFC 3339 UTC timestamps; "" for anything that is not one.
static func timestamp_key(value: Variant) -> String:
	if not value is String:
		return ""
	var m := _timestamp.search(value)
	if m == null:
		return ""
	var year := m.get_string(1).to_int()
	var month := m.get_string(2).to_int()
	var day := m.get_string(3).to_int()
	var days_in_month := [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	if year % 4 == 0 and (year % 100 != 0 or year % 400 == 0):
		days_in_month[1] = 29
	if month < 1 or month > 12 or day < 1 or day > days_in_month[month - 1]:
		return ""
	if m.get_string(4).to_int() > 23 or m.get_string(5).to_int() > 59:
		return ""
	if m.get_string(6).to_int() > 59:
		return ""
	return value.substr(0, 19) + m.get_string(7).rpad(9, "0")


## Milliseconds since the Unix epoch of an RFC 3339 UTC timestamp; only differences between two
## are used (a cue's lifetime). The fraction below a millisecond is dropped.
static func timestamp_ms(value: String) -> int:
	var key := timestamp_key(value)
	var seconds := Time.get_unix_time_from_datetime_string(key.substr(0, 19))
	return seconds * 1000 + key.substr(19, 3).to_int()


## Decodes the answer to `POST /v1/connection-tickets`: exactly `ticket` (an opaque token a
## subprotocol can carry), `expiresAt`, `expiresInMs` and `authenticationExpiresInMs`
## (non-negative integers). Answers it with integer values, or an empty Dictionary.
static func decode_ticket(value: Variant) -> Dictionary:
	var decoder := new()
	var keys := ["ticket", "expiresAt", "expiresInMs", "authenticationExpiresInMs"]
	if not decoder._object(value, "ticket", keys, []):
		return {}
	if not (value.ticket is String and _ticket.search(value.ticket) != null):
		return {}
	for key: String in keys.slice(1):
		if not decoder._integer(value[key], key, 0, MAX_SAFE_INTEGER):
			return {}
	return {
		"ticket": value.ticket,
		"expires_in_ms": int(value.expiresInMs),
		"authentication_expires_in_ms": int(value.authenticationExpiresInMs),
	}


# --- Compatibility, checked before the shape -------------------------------------------------


func _compatibility_code(value: Dictionary) -> Dictionary:
	if value.has("protocolVersion") and not _is_integer_equal(value.protocolVersion, [1]):
		return _incompatible("unsupported_protocol_version", value.protocolVersion)
	if value.get("lane") != "projection" or not value.get("payload") is Dictionary:
		return {}
	var payload: Dictionary = value.payload
	if value.get("type") == "snapshot" and payload.get("compatibility") is Dictionary:
		return _versions(payload.compatibility)
	if value.get("type") == "patch" and payload.get("operations") is Array:
		for operation: Variant in payload.operations:
			if (
				operation is Dictionary
				and operation.get("op") == "set_compatibility"
				and operation.get("compatibility") is Dictionary
			):
				var code := _versions(operation.compatibility)
				if not code.is_empty():
					return code
	return {}


func _versions(compatibility: Dictionary) -> Dictionary:
	if (
		compatibility.has("projectionVersion")
		and not _is_integer_equal(compatibility.projectionVersion, [2])
	):
		return _incompatible("unsupported_projection_version", compatibility.projectionVersion)
	if (
		compatibility.has("clientVersion")
		and not _is_integer_equal(compatibility.clientVersion, [1])
	):
		return _incompatible("unsupported_client_version", null)
	return {}


# An older server sent a version below the lowest this client accepts (protocol 1, projection 1).
func _incompatible(code: String, received: Variant) -> Dictionary:
	var older: bool = (received is float or received is int) and received < 1
	return {"kind": "compatibility", "code": code, "older": older}


static func _is_integer_equal(value: Variant, allowed: Array) -> bool:
	return (value is float or value is int) and allowed.has(int(value)) and value == int(value)


# --- Frames -----------------------------------------------------------------------------------


func _frame(value: Dictionary, scope: Dictionary) -> Dictionary:
	if not value.has("lane"):
		return _control(value)
	var required := (
		SCOPE_KEYS + ["protocolVersion", "messageId", "lane", "type", "sentAt", "payload"]
	)
	if value.get("lane") == "projection":
		required.append("projectionRevision")
	if not _object(value, "envelope", required, ["projectionRevision", "traceparent"]):
		return {}
	for key in SCOPE_KEYS:
		if not _id(value[key], key):
			return {}
		if value[key] != scope.get(key):
			return _fail("envelope", "the scope is not the socket's")
	if not (_id(value.messageId, "messageId") and _timestamp_value(value.sentAt, "sentAt")):
		return {}
	if value.has("traceparent") and not _trace(value.traceparent):
		return {}
	if (
		value.has("projectionRevision")
		and not _revision(value.projectionRevision, "projectionRevision")
	):
		return {}
	var payload: Variant = value.payload
	match [value.lane, value.type]:
		["projection", "snapshot"]:
			return _snapshot(value, payload)
		["projection", "patch"]:
			return _patch(value, payload)
		["transient", "cue"]:
			return _cue(value, payload)
	# The operator lane reaches only a socket that asked for it, and this client never does.
	return _fail("envelope", "lane %s with type %s is not accepted" % [value.lane, value.type])


func _control(value: Dictionary) -> Dictionary:
	if not _object(value, "control", ["protocolVersion", "type", "reason"], []):
		return {}
	match value.type:
		"recovery":
			if RECOVERY_REASONS.has(value.reason):
				return {"kind": "recovery", "reason": value.reason}
		"disconnect":
			if DISCONNECT_REASONS.has(value.reason):
				return {"kind": "disconnect", "reason": value.reason}
		_:
			return _fail("control.type", "unknown control type")
	return _fail("control.reason", "unknown reason")


func _snapshot(envelope: Dictionary, payload: Variant) -> Dictionary:
	# A world sends these lists absent rather than empty; an empty one is accepted as absent.
	if payload is Dictionary:
		for field: String in OPTIONAL_LISTS:
			if payload.get(field) is Array and payload[field].is_empty():
				payload.erase(field)
	if not _projection(payload, "payload"):
		return {}
	for key in SCOPE_KEYS:
		if payload[key] != envelope[key]:
			return _fail("payload", "the scope differs from the envelope")
	if payload.revision != envelope.projectionRevision:
		return _fail("payload.revision", "differs from projectionRevision")
	return {
		"kind": "snapshot",
		"message_id": envelope.messageId,
		"revision": payload.revision,
		"audience_hash": payload.audienceHash,
		"projection": payload,
	}


func _patch(envelope: Dictionary, payload: Variant) -> Dictionary:
	var keys := ["fromRevision", "toRevision", "operations", "sourceEventIds", "audienceHash"]
	if not _object(payload, "payload", keys, []):
		return {}
	if not (
		_revision(payload.fromRevision, "payload.fromRevision")
		and _revision(payload.toRevision, "payload.toRevision")
		and _string(payload.audienceHash, "payload.audienceHash")
		and _list(payload.sourceEventIds, "payload.sourceEventIds", _id)
	):
		return {}
	if Revision.compare(payload.toRevision, payload.fromRevision) <= 0:
		return _fail("payload.toRevision", "is not above fromRevision")
	if payload.toRevision != envelope.projectionRevision:
		return _fail("payload.toRevision", "differs from projectionRevision")
	if not payload.operations is Array:
		return _fail("payload.operations", "is not an array")
	for index in payload.operations.size():
		var operation: Variant = payload.operations[index]
		if not _operation(operation, "payload.operations[%d]" % index):
			return {}
	return {
		"kind": "patch",
		"message_id": envelope.messageId,
		"from": payload.fromRevision,
		"to": payload.toRevision,
		"audience_hash": payload.audienceHash,
		"operations": payload.operations,
	}


func _operation(operation: Variant, path: String) -> bool:
	if not operation is Dictionary or not OPERATION_FIELDS.has(operation.get("op")):
		return _no(path + ".op", "is not a known operation")
	var field: String = OPERATION_FIELDS[operation.op]
	if not _object(operation, path, ["op", field], []):
		return false
	var value: Variant = operation[field]
	if operation.op.begins_with("remove_"):
		return _id(value, path + "." + field)
	if operation.op == "set_surfaces" and value == null:
		return true
	var checks := {
		"upsert_entity": _entity,
		"upsert_frame": _spatial_frame,
		"upsert_space": _space,
		"upsert_interaction": _interaction,
		"set_clock": _decimal,
		"set_weather": _weather,
		"set_feed_cursor": _string,
		"set_compatibility": _compatibility,
		"set_private_cognition": _list.bind(_cognition),
		"set_pack": _pack,
		"set_routes": _list.bind(_route),
		"set_movements": _list.bind(_movement),
		"set_activities": _list.bind(_activity),
		"set_surfaces": _surfaces_shape,
	}
	return checks[operation.op].call(value, path + "." + field)


func _cue(envelope: Dictionary, payload: Variant) -> Dictionary:
	var keys := ["kind", "objectId", "reference", "expiresAt", "dedupeKey"]
	if not (
		_object(payload, "payload", keys, ["pose", "sourceEventId"])
		and _one_of(payload.kind, "payload.kind", CUE_KINDS)
		and _id(payload.objectId, "payload.objectId")
		and _string(payload.reference, "payload.reference")
		and _timestamp_value(payload.expiresAt, "payload.expiresAt")
		and _string(payload.dedupeKey, "payload.dedupeKey")
		and _optional(payload, "pose", "payload", _pose)
		and _optional(payload, "sourceEventId", "payload", _id)
	):
		return {}
	# Validity compares the exact timestamps (to the nanosecond); the lifetime is their difference
	# in whole milliseconds, so a cue that expires later within sentAt's millisecond lives 0 ms.
	if timestamp_key(payload.expiresAt) <= timestamp_key(envelope.sentAt):
		return _fail("payload.expiresAt", "is not after sentAt")
	var lifetime := timestamp_ms(payload.expiresAt) - timestamp_ms(envelope.sentAt)
	return {"kind": "cue", "cue": payload, "lifetime_ms": lifetime}


# --- The projection ---------------------------------------------------------------------------


func _projection(p: Variant, path: String) -> bool:
	var required := (
		SCOPE_KEYS
		+ [
			"privacyClass",
			"compatibility",
			"revision",
			"simulationTime",
			"weather",
			"hierarchy",
			"frames",
			"entities",
			"interactions",
			"feedCursor",
			"audienceHash",
		]
	)
	var optional := ["privateCognition"] + PROJECTION_OPTIONAL_FIELDS
	if not _object(p, path, required, optional):
		return false
	for key in SCOPE_KEYS:
		if not _id(p[key], path + "." + key):
			return false
	if p.privacyClass != "public_scene":
		return _no(path + ".privacyClass", "is not public_scene")
	if not (
		_compatibility(p.compatibility, path + ".compatibility")
		and _revision(p.revision, path + ".revision")
		and _decimal(p.simulationTime, path + ".simulationTime")
		and _weather(p.weather, path + ".weather")
		and _string(p.feedCursor, path + ".feedCursor")
		and _string(p.audienceHash, path + ".audienceHash")
		and _list(p.hierarchy, path + ".hierarchy", _space)
		and _list(p.frames, path + ".frames", _spatial_frame)
		and _list(p.entities, path + ".entities", _entity)
		and _list(p.interactions, path + ".interactions", _interaction)
		and _optional(p, "privateCognition", path, _list.bind(_cognition))
		and _optional(p, "pack", path, _pack)
		and _optional(p, "routes", path, _list.bind(_route))
		and _optional(p, "movements", path, _list.bind(_movement))
		and _optional(p, "activities", path, _list.bind(_activity))
		and _optional(p, "surfaces", path, _surfaces_shape)
	):
		return false
	return _consistent(p, path)


func _consistent(p: Dictionary, path: String) -> bool:
	var spaces := _index(p.hierarchy, "spaceId", path + ".hierarchy")
	var frames := _index(p.frames, "frameId", path + ".frames")
	var entities := _index(p.entities, "objectId", path + ".entities")
	if spaces == null or frames == null or entities == null:
		return false
	if not spaces.has(p.spaceId):
		return _no(path + ".hierarchy", "does not hold the projected space")
	for space: Dictionary in p.hierarchy:
		var seen := {}
		var at: Variant = space
		while at.has("parentSpaceId"):
			if seen.has(at.spaceId) or not spaces.has(at.parentSpaceId):
				return _no(path + ".hierarchy", "a parent chain does not reach a root")
			seen[at.spaceId] = true
			at = spaces[at.parentSpaceId]
	for frame: Dictionary in p.frames:
		if frame.has("parentFrameId") and frame.parentFrameId == frame.frameId:
			return _no(path + ".frames", "a frame is its own parent")
	for entity: Dictionary in p.entities:
		var pose: Dictionary = entity.pose
		if not _in_frame(frames, pose.frameId, pose.frameVersion, [pose.coordinates]):
			return _no(path + ".entities", "a pose does not name a supplied frame")
	if not _refer(p.interactions, "entityId", entities, path + ".interactions", true):
		return false
	if p.has("privateCognition"):
		if not _refer(p.privateCognition, "actorId", entities, path + ".privateCognition", false):
			return false
		if _index(p.privateCognition, "ref", path + ".privateCognition") == null:
			return false
	for field in ["movements", "activities"]:
		if p.has(field) and not _refer(p[field], "objectId", entities, path + "." + field, true):
			return false
	for movement: Dictionary in p.get("movements", []):
		var pose: Dictionary = entities[movement.objectId].pose
		var points: Array = movement.waypoints + [movement.destination]
		if not _in_frame(frames, pose.frameId, pose.frameVersion, points):
			return _no(path + ".movements", "a point does not fit the mover's frame")
		if movement.destination != movement.waypoints.back():
			return _no(path + ".movements", "destination is not the last waypoint")
	if p.has("routes"):
		for route: Dictionary in p.routes:
			if not _in_frame(frames, route.frameId, route.frameVersion, [route.from, route.to]):
				return _no(path + ".routes", "a route does not name a projected frame")
	if p.has("surfaces"):
		return _surfaces_consistent(p.surfaces, entities, path + ".surfaces")
	return true


func _surfaces_consistent(surfaces: Dictionary, entities: Dictionary, path: String) -> bool:
	if _index(surfaces.zones, "zoneId", path + ".zones") == null:
		return false
	for zone: Dictionary in surfaces.zones:
		var host: Dictionary = zone.host
		if host.kind == "object" and not entities.has(host.objectId):
			return _no(path + ".zones", "a zone's host object is not projected")
		for mark: Dictionary in zone.marks:
			if mark.actorId != null and not entities.has(mark.actorId):
				return _no(path + ".zones", "a mark's actor is not projected")
	return true


func _in_frame(frames: Dictionary, frame_id: String, version: float, points: Array) -> bool:
	if not frames.has(frame_id):
		return false
	var frame: Dictionary = frames[frame_id]
	if frame.version != version:
		return false
	for point: Array in points:
		if point.size() != int(frame.dimensions):
			return false
	return true


# Maps each item's `key` to the item; null when two items share it.
func _index(list: Array, key: String, path: String) -> Variant:
	var index := {}
	for item: Dictionary in list:
		if index.has(item[key]):
			_no(path, "%s %s is not distinct" % [key, item[key]])
			return null
		index[item[key]] = item
	return index


func _refer(list: Array, key: String, entities: Dictionary, path: String, distinct: bool) -> bool:
	var seen := {}
	for item: Dictionary in list:
		if not entities.has(item[key]):
			return _no(path, "%s refers to an entity that is not projected" % item[key])
		if distinct and seen.has(item[key]):
			return _no(path, "%s is not distinct" % item[key])
		seen[item[key]] = true
	return true


# --- Projection members -----------------------------------------------------------------------


func _compatibility(value: Variant, path: String) -> bool:
	var keys := ["projectionVersion", "clientVersion"]
	return (
		_object(value, path, keys, [])
		and _version(value.projectionVersion, path + ".projectionVersion", [2])
		and _version(value.clientVersion, path + ".clientVersion", [1])
	)


func _version(value: Variant, path: String, allowed: Array) -> bool:
	return _is_integer_equal(value, allowed) or _no(path, "is not a supported version")


func _weather(value: Variant, path: String) -> bool:
	return (
		_object(value, path, ["rainIntensity"], ["environment"])
		and _integer(value.rainIntensity, path + ".rainIntensity", 0, 10000)
		and _optional(value, "environment", path, _environment)
	)


func _environment(value: Variant, path: String) -> bool:
	var keys := ["phase", "lightBand", "temperatureBand", "dayLengthMs", "timeOfDayMs"]
	return (
		_object(value, path, keys, [])
		and _id(value.phase, path + ".phase")
		and _id(value.lightBand, path + ".lightBand")
		and _id(value.temperatureBand, path + ".temperatureBand")
		and _positive(value.dayLengthMs, path + ".dayLengthMs")
		and _decimal(value.timeOfDayMs, path + ".timeOfDayMs")
		and (Revision.compare(value.timeOfDayMs, value.dayLengthMs) < 0 or _no(path, "is past day"))
	)


func _space(value: Variant, path: String) -> bool:
	return (
		_object(value, path, ["spaceId", "label"], ["parentSpaceId"])
		and _optional(value, "parentSpaceId", path, _id)
		and _id(value.spaceId, path + ".spaceId")
		and _string(value.label, path + ".label")
	)


func _spatial_frame(value: Variant, path: String) -> bool:
	var required := ["frameId", "version", "dimensions", "unit", "axes", "origin", "gravity"]
	if not _object(value, path, required, ["parentFrameId", "parentTransform"]):
		return false
	if value.has("parentFrameId") != value.has("parentTransform"):
		return _no(path, "parentFrameId and parentTransform go together")
	if not (
		_id(value.frameId, path + ".frameId")
		and _integer(value.version, path + ".version", 1, MAX_SAFE_INTEGER)
		and _integer(value.dimensions, path + ".dimensions", 2, 3)
		and _object(value.unit, path + ".unit", ["name", "fractionalDigits"], [])
		and _one_of(value.unit.name, path + ".unit.name", UNIT_NAMES)
		and _integer(value.unit.fractionalDigits, path + ".unit.fractionalDigits", 0, 18)
		and _object(value.axes, path + ".axes", ["axes"], [])
		and _object(value.gravity, path + ".gravity", ["kind", "vector"], [])
	):
		return false
	var dimensions := int(value.dimensions)
	if not (
		_list(value.axes.axes, path + ".axes.axes", _axis)
		and value.axes.axes.size() == dimensions
		and _index(value.axes.axes, "name", path + ".axes.axes") != null
	):
		return _no(path + ".axes", "needs one distinct axis per dimension")
	if value.gravity.kind != "constant-vector":
		return _no(path + ".gravity.kind", "is not constant-vector")
	if not (
		_coordinates(value.origin, path + ".origin", dimensions)
		and _coordinates(value.gravity.vector, path + ".gravity.vector", dimensions)
	):
		return false
	if value.has("parentFrameId"):
		var transform: Variant = value.parentTransform
		var at := path + ".parentTransform"
		if not (
			_id(value.parentFrameId, path + ".parentFrameId")
			and _object(transform, at, ["version", "translation", "basis"], [])
			and _integer(transform.version, at + ".version", 1, MAX_SAFE_INTEGER)
			and _coordinates(transform.translation, at + ".translation", dimensions)
		):
			return false
		if not transform.basis is Array or transform.basis.size() != dimensions:
			return _no(at + ".basis", "is not a square basis")
		for row: Variant in transform.basis:
			if not _coordinates(row, at + ".basis", dimensions):
				return false
	return true


func _axis(value: Variant, path: String) -> bool:
	return (
		_object(value, path, ["name", "positiveDirection"], [])
		and _string(value.name, path + ".name")
		and _string(value.positiveDirection, path + ".positiveDirection")
	)


func _entity(value: Variant, path: String) -> bool:
	if not _object(value, path, ["objectId", "archetypeId", "pose", "presentation"], ["physics"]):
		return false
	var presentation: Variant = value.presentation
	return (
		_id(value.objectId, path + ".objectId")
		and _string(value.archetypeId, path + ".archetypeId")
		and _pose(value.pose, path + ".pose")
		and _object(presentation, path + ".presentation", ["kind", "label"], [])
		and _one_of(presentation.kind, path + ".presentation.kind", ["placeholder"])
		and _string(presentation.label, path + ".presentation.label")
		and _optional(value, "physics", path, _physics)
	)


func _physics(value: Variant, path: String) -> bool:
	if not (
		_object(value, path, ["movable", "mass", "material", "shape", "breakable"], [])
		and _integer(value.mass, path + ".mass", 1, MAX_SAFE_INTEGER)
		and _id(value.material, path + ".material")
		and _one_of(value.shape, path + ".shape", ["box", "sphere", "capsule"])
		and (value.movable is bool and value.breakable is bool or _no(path, "has a non-bool"))
	):
		return false
	# The limit counts UTF-16 code units; a String's length counts code points.
	var units: int = value.material.to_utf16_buffer().size() / 2
	return units <= 512 or _no(path + ".material", "is longer than 512 UTF-16 code units")


func _pose(value: Variant, path: String) -> bool:
	return (
		_object(value, path, ["frameId", "frameVersion", "coordinates"], [])
		and _id(value.frameId, path + ".frameId")
		and _integer(value.frameVersion, path + ".frameVersion", 1, MAX_SAFE_INTEGER)
		and _list(value.coordinates, path + ".coordinates", _signed_decimal)
	)


func _interaction(value: Variant, path: String) -> bool:
	if not (
		_object(value, path, ["entityId", "mode", "actions"], [])
		and _id(value.entityId, path + ".entityId")
		and _one_of(value.mode, path + ".mode", INTERACTION_MODES)
		and _list(value.actions, path + ".actions", _action)
	):
		return false
	return _index(value.actions, "kind", path + ".actions") != null


func _action(value: Variant, path: String) -> bool:
	if not value is Dictionary:
		return _no(path, "is not an object")
	if value.get("availability") == "disabled":
		return (
			_object(value, path, ["kind", "availability", "reason"], [])
			and _one_of(value.kind, path + ".kind", ACTION_KINDS)
			and _one_of(value.reason, path + ".reason", DISABLED_REASONS)
		)
	return (
		_object(value, path, ["kind", "availability"], [])
		and _one_of(value.kind, path + ".kind", ACTION_KINDS)
		and _one_of(value.availability, path + ".availability", ["enabled"])
	)


func _cognition(value: Variant, path: String) -> bool:
	return (
		_object(value, path, ["ref", "kind", "actorId", "targetObjectId", "value"], [])
		and _string(value.ref, path + ".ref")
		and _one_of(value.kind, path + ".kind", ["belief", "memory"])
		and _id(value.actorId, path + ".actorId")
		and _id(value.targetObjectId, path + ".targetObjectId")
		and _integer(value.value, path + ".value", -MAX_SAFE_INTEGER, MAX_SAFE_INTEGER)
	)


func _pack(value: Variant, path: String) -> bool:
	return (
		_object(value, path, ["id", "version"], [])
		and _string(value.id, path + ".id")
		and _string(value.version, path + ".version")
	)


func _route(value: Variant, path: String) -> bool:
	return (
		_object(value, path, ["frameId", "frameVersion", "from", "to"], [])
		and _id(value.frameId, path + ".frameId")
		and _integer(value.frameVersion, path + ".frameVersion", 1, MAX_SAFE_INTEGER)
		and _list(value.from, path + ".from", _signed_decimal)
		and _list(value.to, path + ".to", _signed_decimal)
	)


func _movement(value: Variant, path: String) -> bool:
	var keys := ["objectId", "status", "startedAt", "waypoints", "destination", "unitsPerSecond"]
	if not (
		_object(value, path, keys, ["endedAt"])
		and _id(value.objectId, path + ".objectId")
		and _one_of(value.status, path + ".status", ["active", "completed", "interrupted"])
		and _decimal(value.startedAt, path + ".startedAt")
		and _list(value.waypoints, path + ".waypoints", _list.bind(_signed_decimal))
		and _list(value.destination, path + ".destination", _signed_decimal)
		and _positive(value.unitsPerSecond, path + ".unitsPerSecond")
		and (value.waypoints.size() in range(1, 67) or _no(path, "needs 1 to 66 waypoints"))
	):
		return false
	if value.has("endedAt") != (value.status != "active"):
		return _no(path + ".endedAt", "is present exactly when the movement is not active")
	return _optional(value, "endedAt", path, _decimal)


func _activity(value: Variant, path: String) -> bool:
	if not (
		_object(value, path, ["objectId", "action"], ["atTarget"])
		and _id(value.objectId, path + ".objectId")
		and _string(value.action, path + ".action")
	):
		return false
	return (
		not value.has("atTarget")
		or value.atTarget is bool and value.atTarget
		or _no(path + ".atTarget", "is present only as true")
	)


func _surfaces_shape(value: Variant, path: String) -> bool:
	if not _object(value, path, ["zones"], ["hold"]):
		return false
	if value.has("hold"):
		var hold: Variant = value.hold
		if not (
			_object(hold, path + ".hold", ["rainIntensity", "until"], [])
			and _integer(hold.rainIntensity, path + ".hold.rainIntensity", 0, 10000)
			and _decimal(hold.until, path + ".hold.until")
		):
			return false
	return _list(value.zones, path + ".zones", _zone)


func _zone(value: Variant, path: String) -> bool:
	var keys := ["zoneId", "host", "channels", "markCapacity", "marks"]
	if not (
		_object(value, path, keys, [])
		and _id(value.zoneId, path + ".zoneId")
		and _host(value.host, path + ".host")
		and _list(value.channels, path + ".channels", _channel)
		and _integer(value.markCapacity, path + ".markCapacity", 0, 256)
		and _list(value.marks, path + ".marks", _mark)
	):
		return false
	return (
		value.marks.size() <= int(value.markCapacity)
		or _no(path + ".marks", "exceeds markCapacity")
	)


func _host(value: Variant, path: String) -> bool:
	if not value is Dictionary:
		return _no(path, "is not an object")
	if value.get("kind") == "object":
		return (
			_object(value, path, ["kind", "objectId"], [])
			and _id(value.objectId, path + ".objectId")
		)
	var keys := ["kind", "regionId", "frameId", "frameVersion", "min", "max"]
	return (
		_object(value, path, keys, [])
		and _one_of(value.kind, path + ".kind", ["region"])
		and _id(value.regionId, path + ".regionId")
		and _id(value.frameId, path + ".frameId")
		and _integer(value.frameVersion, path + ".frameVersion", 1, MAX_SAFE_INTEGER)
		and _coordinates(value.min, path + ".min", 2)
		and _coordinates(value.max, path + ".max", 2)
	)


func _channel(value: Variant, path: String) -> bool:
	if not (
		_object(value, path, ["channel", "value", "max", "bands"], [])
		and _string(value.channel, path + ".channel")
		and _integer(value.max, path + ".max", 1, 1000000)
		and _list(value.bands, path + ".bands", _string)
	):
		return false
	return _integer(value.value, path + ".value", 0, int(value.max))


func _mark(value: Variant, path: String) -> bool:
	if not (
		_object(value, path, ["actorId", "at", "intensity", "point"], [])
		and (value.actorId == null or _id(value.actorId, path + ".actorId"))
		and _decimal(value.at, path + ".at")
		and _integer(value.intensity, path + ".intensity", 1, 10000)
		and _object(value.point, path + ".point", ["u", "v"], [])
	):
		return false
	return (
		_integer(value.point.u, path + ".point.u", 0, 10000)
		and _integer(value.point.v, path + ".point.v", 0, 10000)
	)


# --- Value conventions ------------------------------------------------------------------------


func _object(value: Variant, path: String, required: Array, optional: Array) -> bool:
	if not value is Dictionary:
		return _no(path, "is not an object")
	for key: String in required:
		if not value.has(key):
			return _no(path + "." + key, "is missing")
	for key: Variant in value:
		if not required.has(key) and not optional.has(key):
			return _no(path + "." + str(key), "is not a known field")
	return true


func _string(value: Variant, path: String) -> bool:
	if not value is String or value.is_empty():
		return _no(path, "is not a non-empty string")
	return true


func _id(value: Variant, path: String) -> bool:
	if not _string(value, path):
		return false
	return value == value.strip_edges() or _no(path, "has outer whitespace")


func _revision(value: Variant, path: String) -> bool:
	return Revision.is_revision(value) or _no(path, "is not a revision")


# Simulation time and other unsigned decimals share the revision's canonical form.
func _decimal(value: Variant, path: String) -> bool:
	return Revision.is_revision(value) or _no(path, "is not an unsigned decimal")


func _signed_decimal(value: Variant, path: String) -> bool:
	return value is String and _signed.search(value) != null or _no(path, "is not a signed decimal")


func _positive(value: Variant, path: String) -> bool:
	return _decimal(value, path) and (value != "0" or _no(path, "is not positive"))


func _optional(holder: Dictionary, key: String, path: String, check: Callable) -> bool:
	return not holder.has(key) or check.call(holder[key], path + "." + key)


func _coordinates(value: Variant, path: String, dimensions: int) -> bool:
	if not _list(value, path, _signed_decimal):
		return false
	return value.size() == dimensions or _no(path, "needs one value per dimension")


func _integer(value: Variant, path: String, low: int, high: int) -> bool:
	if not (value is float or value is int) or value != floor(value):
		return _no(path, "is not an integer")
	if value < low or value > high:
		return _no(path, "is out of range")
	return true


func _timestamp_value(value: Variant, path: String) -> bool:
	return not timestamp_key(value).is_empty() or _no(path, "is not an RFC 3339 UTC timestamp")


func _trace(value: Variant) -> bool:
	var m := _traceparent.search(value) if value is String else null
	if (
		m == null
		or m.get_string(1) == "ff"
		or m.get_string(2) == "0".repeat(32)
		or m.get_string(3) == "0".repeat(16)
	):
		return _no("traceparent", "is not a W3C traceparent")
	return true


func _one_of(value: Variant, path: String, allowed: Array) -> bool:
	return value is String and allowed.has(value) or _no(path, "is not one of %s" % [allowed])


func _list(value: Variant, path: String, item: Callable) -> bool:
	if not value is Array:
		return _no(path, "is not an array")
	for index in value.size():
		if not item.call(value[index], "%s[%d]" % [path, index]):
			return false
	return true


func _no(path: String, why: String) -> bool:
	if error.is_empty():
		error = "%s %s" % [path, why]
	return false


func _fail(path: String, why: String) -> Dictionary:
	_no(path, why)
	return {}
