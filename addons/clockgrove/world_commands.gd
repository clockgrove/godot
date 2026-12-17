## Say and Influence over HTTP, as the scene protocol's "HTTP commands" section states them. Each
## command answers `{"receipt": <decoded receipt>}` or `{"refused": <code>}`, plus
## `"unauthorized": true` on a 401 that refused the token. The code is the server's error code when
## it answered an error status with a string `error`; otherwise one of the protocol's client result
## codes: `not_signed_in` when the credentials callable gave no token (nothing is sent),
## `runtime_unavailable` when the request got no answer, `invalid_answer` when the answer does not
## decode (a 200 that is not the receipt, an error status without a string `error`).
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
	return await _post("/v1/runtime/say", body, _say_receipt)


## POST /v1/runtime/influence: offers one unit of `object_id`'s `resource_kind`, against the
## projection revision the caller saw.
func influence(object_id: String, resource_kind: String, expected_revision: String) -> Dictionary:
	var body := _scoped()
	body.intentId = _uuid()
	body.objectId = object_id
	body.resourceKind = resource_kind
	body.expectedRevision = expected_revision
	return await _post("/v1/runtime/influence", body, _influence_receipt)


func _scoped() -> Dictionary:
	var body := {"version": 1}
	for key in Decoder.SCOPE_KEYS:
		body[key] = _scope[key]
	return body


func _post(path: String, body: Dictionary, receipt: Callable) -> Dictionary:
	var credential: Variant = await _credentials.call()
	if not credential is String or credential.is_empty():
		return {"refused": "not_signed_in"}
	var headers := PackedStringArray(
		["authorization: Bearer " + credential, "content-type: application/json"]
	)
	var answer: Dictionary = await _transport.request(_origin + path, headers, JSON.stringify(body))
	var status: int = answer.status
	if status == 0:
		return {"refused": "runtime_unavailable"}
	var text: String = answer.body
	var value: Variant = JSON.parse_string(text) if not text.is_empty() else null
	if receipt.call(value, status):
		return {"receipt": value}
	var result := {"refused": "invalid_answer"}
	if status != 200 and value is Dictionary and value.get("error") is String and value.error != "":
		result.refused = value.error
	if status == 401 and not (value is Dictionary and value.get("reason") == ISSUER_UNAVAILABLE):
		result.unauthorized = true
		unauthorized.emit()
	return result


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
