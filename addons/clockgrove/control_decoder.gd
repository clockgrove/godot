## Strict decoding of the scene socket's server controls (frames with no lane): `recovery`,
## `disconnect`, `perception`, `perception_gap` and `space_description`, as the scene protocol's
## "Server controls" section and its JSON Schema state them. It checks values with the scene
## decoder's conventions and reports the first refusal in that decoder's `error`.
extends RefCounted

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
const INCLUSION_REASONS: Array[String] = [
	"direct-target",
	"event-actor",
	"containing-space",
	"space-contents",
	"nearby-peer",
	"ancestor-space",
	"explicit-subscriber",
]
const MODALITIES: Array[String] = [
	"sight", "sound", "smell", "touch", "social", "system", "interpreted"
]
const DETAIL_LEVELS: Array[String] = ["full", "reduced"]
const SPEECH_KINDS: Array[String] = ["say", "emote", "whisper"]
const PERCEPTION_FIELDS: Array[String] = [
	"protocolVersion",
	"type",
	"cursor",
	"resolverVersion",
	"reasonCode",
	"modality",
	"detailLevel",
	"spaceId",
	"simulationTime",
	"description",
]
## A perception's description, in UTF-16 code units.
const MAX_DESCRIPTION_UNITS := 4096
## A perception's spoken words, in UTF-16 code units.
const MAX_SPEECH_UNITS := 512

# Nonblank: one character that is not ECMAScript whitespace, as the protocol's JSON Schema means.
static var _nonblank := RegEx.create_from_string(
	(
		"[^\\t\\n\\x{0B}\\f\\r \\x{A0}\\x{1680}\\x{2000}-\\x{200A}\\x{2028}\\x{2029}\\x{202F}"
		+ "\\x{205F}\\x{3000}\\x{FEFF}]"
	)
)

var _d: Object  # the scene decoder: its value checks, and its `error`


func _init(decoder: Object) -> void:
	_d = decoder


## Answers the decoded control as `scene_decoder.gd`'s `decode_frame` describes it, or an empty
## Dictionary when it is refused.
func decode(value: Dictionary) -> Dictionary:
	match value.get("type"):
		"recovery", "disconnect":
			if not _d._object(value, "control", ["protocolVersion", "type", "reason"], []):
				return {}
			var reasons := RECOVERY_REASONS if value.type == "recovery" else DISCONNECT_REASONS
			if not reasons.has(value.reason):
				return _d._fail("control.reason", "unknown reason")
			return {"kind": value.type, "reason": value.reason}
		"perception":
			return _perception(value)
		"perception_gap":
			if not _d._object(value, "perception_gap", ["protocolVersion", "type"], []):
				return {}
			return {"kind": "perception_gap"}
		"space_description":
			return _space_description(value)
	return _d._fail("control.type", "unknown control type")


# Only a full-detail perception names its actor and target, or carries spoken words.
func _perception(value: Dictionary) -> Dictionary:
	var optional := ["actorId", "targetId", "speech"] if value.get("detailLevel") == "full" else []
	if not (
		_d._object(value, "perception", PERCEPTION_FIELDS, optional)
		and _d._id(value.cursor, "perception.cursor")
		and _d._id(value.resolverVersion, "perception.resolverVersion")
		and _d._one_of(value.reasonCode, "perception.reasonCode", INCLUSION_REASONS)
		and _d._one_of(value.modality, "perception.modality", MODALITIES)
		and _d._one_of(value.detailLevel, "perception.detailLevel", DETAIL_LEVELS)
		and _d._id(value.spaceId, "perception.spaceId")
		and _d._decimal(value.simulationTime, "perception.simulationTime")
		and _text(value.description, "perception.description")
		and _d._optional(value, "actorId", "perception", _d._id)
		and _d._optional(value, "targetId", "perception", _d._id)
		and _d._optional(value, "speech", "perception", _speech)
	):
		return {}
	# Godot strings hold code points; a character beyond the BMP is two UTF-16 units.
	if value.description.to_utf16_buffer().size() > 2 * MAX_DESCRIPTION_UNITS:
		return _d._fail("perception.description", "is over %d UTF-16 units" % MAX_DESCRIPTION_UNITS)
	return {"kind": "perception", "perception": value}


func _speech(value: Variant, path: String) -> bool:
	if not (
		_d._object(value, path, ["kind", "speakerPersonaId", "text"], [])
		and _d._one_of(value.kind, path + ".kind", SPEECH_KINDS)
		and _d._id(value.speakerPersonaId, path + ".speakerPersonaId")
		and _text(value.text, path + ".text")
	):
		return false
	return (
		value.text.to_utf16_buffer().size() <= 2 * MAX_SPEECH_UNITS
		or _d._no(path + ".text", "is over %d UTF-16 units" % MAX_SPEECH_UNITS)
	)


func _space_description(value: Dictionary) -> Dictionary:
	var keys := ["protocolVersion", "type", "spaceId", "name", "description", "exits", "entities"]
	var path := "space_description"
	if not (
		_d._object(value, path, keys, [])
		and _d._id(value.spaceId, path + ".spaceId")
		and _text(value.name, path + ".name")
		and _text(value.description, path + ".description")
		and _d._list(value.exits, path + ".exits", _exit)
		and _d._list(value.entities, path + ".entities", _described_entity)
	):
		return {}
	return {"kind": "space_description", "description": value}


func _exit(value: Variant, path: String) -> bool:
	return (
		_d._object(value, path, ["name", "to"], [])
		and _text(value.name, path + ".name")
		and _d._id(value.to, path + ".to")
	)


func _described_entity(value: Variant, path: String) -> bool:
	return (
		_d._object(value, path, ["id", "name", "description", "visibleState"], [])
		and _d._id(value.id, path + ".id")
		and _text(value.name, path + ".name")
		and _text(value.description, path + ".description")
		and _d._list(value.visibleState, path + ".visibleState", _text)
	)


func _text(value: Variant, path: String) -> bool:
	return value is String and _nonblank.search(value) != null or _d._no(path, "is blank")
