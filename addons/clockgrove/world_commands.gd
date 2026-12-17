## Say and Influence over HTTP, as the scene protocol's "HTTP commands" section states them, and the
## settled move (`object.move_within_space`) through the engine's runtime world commands route. Each
## command answers `{"receipt": <decoded receipt>}` or `{"refused": <code>}`, plus
## `"unauthorized": true` on a 401 that refused the token. The code is the server's error code when
## it answered an error status with a string `error`; otherwise one of the protocol's client result
## codes: `not_signed_in` when the credentials callable gave no token (nothing is sent),
## `runtime_unavailable` when the request got no answer, `invalid_answer` when the answer does not
## decode (a 200 that is not the receipt, an error status without a string `error`).
##
## The settled move's refusals also carry a `"reason"`: the kernel refusal's reason, check or path
## (409), the denial's reason code (403), the error answer's `reason`, `kind` or `mode`, or else the
## code itself.
extends RefCounted

## A command was answered 401: the token is invalid or expired.
signal unauthorized

## The 401 reason that is the token issuer's outage, not a lost credential.
const ISSUER_UNAVAILABLE := "issuer-unavailable"
## Why a Say audience's observer hears the line, and the detail it perceives.
const AUDIENCE_REASONS: Array[String] = [
	"direct-target",
	"event-actor",
	"containing-space",
	"space-contents",
	"nearby-peer",
	"ancestor-space",
	"explicit-subscriber",
]
const DETAIL_LEVELS: Array[String] = ["full", "reduced"]

const Decoder := preload("scene_decoder.gd")
const Revision := preload("revision.gd")


## A bigint for [method encode_node]: its decimal digits.
class BigInt:
	extends RefCounted
	var digits: String

	func _init(value: String) -> void:
		digits = value


var _origin: String
var _scope: Dictionary
var _credentials: Callable
var _transport: Object


func _init(origin: String, scope: Dictionary, credentials: Callable, transport: Object) -> void:
	_origin = origin.trim_suffix("/")
	_scope = scope
	_credentials = credentials
	_transport = transport


## POST /v1/runtime/say: makes `actor_id` speak its scripted public line.
func say(actor_id: String, text: String) -> Dictionary:
	var body := _scoped()
	body.messageId = _uuid()
	body.actorId = actor_id
	body.text = text
	return await _post("/v1/runtime/say", body, _receipt.bind(_say_receipt))


## POST /v1/runtime/influence: offers one unit of `object_id`'s `resource_kind`, against the
## projection revision the caller saw.
func influence(object_id: String, resource_kind: String, expected_revision: String) -> Dictionary:
	var body := _scoped()
	body.intentId = _uuid()
	body.objectId = object_id
	body.resourceKind = resource_kind
	body.expectedRevision = expected_revision
	return await _post("/v1/runtime/influence", body, _receipt.bind(_influence_receipt))


## POST /v1/runtime/commands with `object.move_within_space`: settles movable `object_id` at
## `pose` (`{frameId, frameVersion, coordinates}`), against the partition revision the caller saw
## and the partition's routing and authority epochs. Answers `{"receipt": <decoded
## WorldCommandResult>}` when committed, else `{"refused": <code>, "reason": <why>}`.
func move_object(
	object_id: String,
	pose: Dictionary,
	expected_revision: String,
	routing_epoch := "0",
	authority_epoch := "0",
) -> Dictionary:
	var sent_pose := pose.duplicate()
	if sent_pose.has("frameVersion"):
		sent_pose.frameVersion = int(sent_pose.frameVersion)
	var command := {
		"schemaVersion": 1,
		"commandId": _uuid(),
		"type": "object.move_within_space",
		"target":
		{
			"version": 1,
			"tenantId": _scope.tenantId,
			"worldId": _scope.worldId,
			"timelineId": _scope.timelineId,
			"kind": "world",
			"id": _scope.worldId,
		},
		"expected": {"partitionRevision": BigInt.new(expected_revision)},
		"issuedAt": _now_iso(),
		"context": {"version": 1, "correlationId": _uuid(), "requestId": _uuid()},
		"attribution":
		{"effectiveActorId": "clockgrove-godot", "causalRootActionId": "action-" + _uuid()},
		"payload": {"schemaVersion": 1, "objectId": object_id, "pose": sent_pose},
	}
	var body := {"schemaVersion": 1}
	for key in Decoder.SCOPE_KEYS:
		body[key] = _scope[key]
	body.routingEpoch = routing_epoch
	body.authorityEpoch = authority_epoch
	body.command = encode_node(command)
	return await _post("/v1/runtime/commands", body, _move_answer, true)


## The engine's canonical node of `value`: null, bool, String, int ("integer"), [BigInt],
## Array and Dictionary (a record, its keys in code-point order, which is UTF-16 code-unit order
## for every key outside U+E000 to U+FFFF).
static func encode_node(value: Variant) -> Array:
	if value == null:
		return ["null"]
	if value is bool:
		return ["boolean", value]
	if value is String or value is StringName:
		return ["string", str(value)]
	if value is int:
		return ["integer", str(value)]
	if value is BigInt:
		return ["bigint", value.digits]
	if value is Array:
		var items := []
		for item: Variant in value:
			items.append(encode_node(item))
		return ["array", items]
	if value is Dictionary:
		var keys: Array = value.keys().map(func(key: Variant) -> String: return str(key))
		keys.sort()
		var entries := []
		for key: String in keys:
			entries.append([key, encode_node(value[key])])
		return ["record", entries]
	push_error("Clockgrove: no canonical node for %s" % [value])
	return ["null"]


## Decodes a canonical node: `[value]`, or `[]` when it is not one. Records decode to Dictionary,
## arrays and sets to Array, maps to an Array of `[key, value]`, integers and bigints to their
## decimal String.
static func decode_node(node: Variant) -> Array:
	if not (node is Array and not node.is_empty() and node[0] is String):
		return []
	var tag: String = node[0]
	if tag == "null":
		return [null] if node.size() == 1 else []
	if node.size() != 2:
		return []
	var item: Variant = node[1]
	match tag:
		"boolean":
			return [item] if item is bool else []
		"string":
			return [item] if item is String else []
		"integer", "bigint":
			return [item] if item is String and _is_decimal(item) else []
		"array", "set":
			return _decode_items(item)
		"record":
			if not item is Array:
				return []
			var record := {}
			for entry: Variant in item:
				if not (entry is Array and entry.size() == 2 and entry[0] is String):
					return []
				var decoded := decode_node(entry[1])
				if decoded.is_empty() or record.has(entry[0]):
					return []
				record[entry[0]] = decoded[0]
			return [record]
		"map":
			if not item is Array:
				return []
			var entries := []
			for entry: Variant in item:
				if not (entry is Array and entry.size() == 2):
					return []
				var pair := _decode_items(entry)
				if pair.is_empty():
					return []
				entries.append(pair[0])
			return [entries]
	return []


static func _decode_items(items: Variant) -> Array:
	if not items is Array:
		return []
	var values := []
	for item: Variant in items:
		var decoded := decode_node(item)
		if decoded.is_empty():
			return []
		values.append(decoded[0])
	return [values]


static func _is_decimal(text: String) -> bool:
	var digits := text.trim_prefix("-")
	return (
		not digits.is_empty()
		and digits.lstrip("0123456789").is_empty()
		and (digits == "0" or not digits.begins_with("0"))
		and text != "-0"
	)


## Now, in UTC, as ISO-8601 with milliseconds.
static func _now_iso() -> String:
	var ms := int(Time.get_unix_time_from_system() * 1000.0)
	return Time.get_datetime_string_from_unix_time(int(ms / 1000.0)) + ".%03dZ" % (ms % 1000)


func _move_answer(value: Variant, status: int) -> Dictionary:
	var decoded := decode_node(value)
	if decoded.is_empty() or not decoded[0] is Dictionary:
		return {}
	var result: Dictionary = decoded[0]
	var outcome: Variant = result.get("value")
	if not (result.get("commandId") is String and outcome is Dictionary):
		return {}
	match [status, outcome.get("status")]:
		[200, "committed"]:
			if result.get("outcome") == "committed":
				return {"receipt": result}
		[409, "refused"]:
			var refusal: Variant = outcome.get("refusal")
			if refusal is Dictionary and refusal.get("code") is String:
				for key in ["reason", "check", "path"]:
					if refusal.get(key) is String:
						return {"refused": refusal.code, "reason": refusal[key]}
		[403, "denied"]:
			if outcome.get("reasonCode") is String:
				return {"refused": "denied", "reason": outcome.reasonCode}
	return {}


func _scoped() -> Dictionary:
	var body := {"version": 1}
	for key in Decoder.SCOPE_KEYS:
		body[key] = _scope[key]
	return body


func _receipt(value: Variant, status: int, valid: Callable) -> Dictionary:
	return {"receipt": value} if valid.call(value, status) else {}


## Sends `body`; `answer` turns a decoded answer it understands into the result, else `{}`.
## `reasons` adds the refusal's `"reason"`.
func _post(path: String, body: Dictionary, answer: Callable, reasons := false) -> Dictionary:
	var credential: Variant = await _credentials.call()
	if not credential is String or credential.is_empty():
		return _refused("not_signed_in", reasons)
	var headers := PackedStringArray(
		["authorization: Bearer " + credential, "content-type: application/json"]
	)
	var sent: Dictionary = await _transport.request(_origin + path, headers, JSON.stringify(body))
	var status: int = sent.status
	if status == 0:
		return _refused("runtime_unavailable", reasons)
	var text: String = sent.body
	var value: Variant = JSON.parse_string(text) if not text.is_empty() else null
	var understood: Dictionary = answer.call(value, status)
	if not understood.is_empty():
		return understood
	var result := _refused("invalid_answer", reasons)
	if status != 200 and value is Dictionary and value.get("error") is String and value.error != "":
		result = _refused(value.error, reasons)
		if reasons:
			for key in ["reason", "kind", "mode"]:
				if value.get(key) is String:
					result.reason = value[key]
					break
	if status == 401 and not (value is Dictionary and value.get("reason") == ISSUER_UNAVAILABLE):
		result.unauthorized = true
		unauthorized.emit()
	return result


static func _refused(code: String, reasons: bool) -> Dictionary:
	return {"refused": code, "reason": code} if reasons else {"refused": code}


func _say_receipt(value: Variant, status: int) -> bool:
	var d := Decoder.new()
	if (
		status != 200
		or not d._object(value, "receipt", ["type", "speech", "attribution"], ["audience"])
	):
		return false
	var speech: Variant = value.speech
	var keys := ["type", "messageId", "scope", "speakerId", "text", "sentAt"]
	if not (
		value.type == "public_say"
		and d._object(speech, "speech", keys, [])
		and speech.type == "public_speech"
		and d._string(speech.messageId, "speech.messageId")
		and d._object(speech.scope, "speech.scope", Decoder.SCOPE_KEYS, [])
		and d._id(speech.speakerId, "speech.speakerId")
		and d._string(speech.text, "speech.text")
		and d._timestamp_value(speech.sentAt, "speech.sentAt")
		and _attribution(d, value.attribution)
	):
		return false
	for key in Decoder.SCOPE_KEYS:
		if speech.scope[key] != _scope[key]:
			return false
	if not value.has("audience"):
		return true
	return (
		d._object(value.audience, "audience", ["resolverVersion", "observers"], [])
		and d._string(value.audience.resolverVersion, "audience.resolverVersion")
		and d._list(value.audience.observers, "audience.observers", _observer.bind(d))
	)


func _observer(value: Variant, path: String, d: Object) -> bool:
	return (
		d._object(value, path, ["observerId", "reason", "detailLevel"], [])
		and d._id(value.observerId, path + ".observerId")
		and d._one_of(value.reason, path + ".reason", AUDIENCE_REASONS)
		and d._one_of(value.detailLevel, path + ".detailLevel", DETAIL_LEVELS)
	)


func _influence_receipt(value: Variant, status: int) -> bool:
	var d := Decoder.new()
	var common := ["intentId", "commandId", "objectId", "attribution", "audience", "status"]
	if not value is Dictionary:
		return false
	var committed: bool = value.get("status") == "committed"
	if committed and status == 200:
		if not (
			d._object(value, "receipt", common + ["revision", "consequences"], [])
			and Revision.is_revision(value.revision)
			and d._list(value.consequences, "consequences", _consequence.bind(d))
		):
			return false
	elif value.get("status") == "rejected" and (status == 403 or status == 409):
		if not (
			d._object(value, "receipt", common + ["reason"], [])
			and d._string(value.reason, "reason")
		):
			return false
	else:
		return false
	return (
		d._string(value.intentId, "intentId")
		and d._id(value.commandId, "commandId")
		and d._id(value.objectId, "objectId")
		and _attribution(d, value.attribution)
		and d._object(value.audience, "audience", ["kind", "objectId"], [])
		and value.audience.kind == "influence"
		and d._id(value.audience.objectId, "audience.objectId")
	)


func _consequence(value: Variant, path: String, d: Object) -> bool:
	return (
		d._object(value, path, ["eventId", "type"], [])
		and d._id(value.eventId, path + ".eventId")
		and d._string(value.type, path + ".type")
	)


func _attribution(d: Object, value: Variant) -> bool:
	return (
		d._object(value, "attribution", ["principalId", "personaId"], [])
		and d._id(value.principalId, "attribution.principalId")
		and (value.personaId == null or d._id(value.personaId, "attribution.personaId"))
	)


## A random (version 4) UUID.
static func _uuid() -> String:
	var bytes := Crypto.new().generate_random_bytes(16)
	bytes[6] = (bytes[6] & 0x0f) | 0x40
	bytes[8] = (bytes[8] & 0x3f) | 0x80
	var hex := bytes.hex_encode()
	return (
		"%s-%s-%s-%s-%s"
		% [hex.substr(0, 8), hex.substr(8, 4), hex.substr(12, 4), hex.substr(16, 4), hex.substr(20)]
	)
