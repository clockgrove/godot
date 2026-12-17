## The settled move (`object.move_within_space`) as ClockgroveClient sends it through the runtime
## world commands route, and how it reports the answer: the committed result, or a refusal with its
## reason. These drive the real client and `world_commands.gd` with a fake transport that records
## each request and answers it from a script. Run from the repository root (any further arguments
## name the tests to run; `bash scripts/gdscript-check.sh` runs them all):
##
##   bash scripts/godot.sh --headless --no-header --path . \
##     --script res://tests/unit/settled_move_test.gd
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")
const WorldCommands := preload("res://addons/clockgrove/world_commands.gd")

const ORIGIN := "https://world.example"
const SCOPE := {
	"tenantId": "tenantid_test",
	"worldId": "worldid_test",
	"timelineId": "timelineid_test",
	"spaceId": "beacon.hall",
}
const POSE := {"frameId": "frame-grove", "frameVersion": 1.0, "coordinates": ["12500", "11000"]}
const COMMAND_ID := "command-1"


class FakeSocket:
	extends RefCounted

	func send_text(_text: String) -> void:
		pass

	func close() -> void:
		pass


## Records each request and answers it from `answers` in order; a clock that never moves.
class FakeTransport:
	extends RefCounted
	var answers: Array[Dictionary] = []
	var requests: Array[Dictionary] = []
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

	func request(url: String, headers: PackedStringArray, body: String) -> Dictionary:
		requests.append({"url": url, "headers": headers, "body": body})
		return answers.pop_front()


var _failures: Array[String] = []
var _ran := 0
var _current := ""
var _client: Client
var _transport: FakeTransport
var _unauthorized := 0


func _initialize() -> void:
	var only := OS.get_cmdline_user_args()
	var tests := {
		"the move is sent as a canonical world command": _test_request,
		"a committed move answers its result": _test_committed,
		"a kernel refusal answers its code and check": _test_kernel_refusal,
		"a denial answers its reason code": _test_denied,
		"an error answer gives its kind as the reason": _test_conflict,
		"a 401 is unauthorized": _test_unauthorized,
		"no token sends nothing": _test_not_signed_in,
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


func _test_request() -> void:
	var committed := _result(200, {"status": "committed", "eventCount": 1})
	_start([committed, committed])
	await _client.move_object("fixture.trash-can", POSE, "41")
	if not _expect(_transport.requests.size() == 1, "one request"):
		return
	var sent: Dictionary = _transport.requests[0]
	_expect(sent.url == ORIGIN + "/v1/runtime/commands", "the commands route, not %s" % sent.url)
	_expect(
		(
			sent.headers.has("authorization: Bearer token")
			and sent.headers.has("content-type: application/json")
		),
		"the bearer token and a JSON body, not %s" % [sent.headers]
	)
	var body: Dictionary = JSON.parse_string(sent.body)
	var keys := ["schemaVersion", "routingEpoch", "authorityEpoch", "command"]
	keys.append_array(SCOPE.keys())
	_expect(_same_keys(body, keys), "exactly the envelope's fields, not %s" % [body.keys()])
	_expect(body.schemaVersion == 1, "envelope schemaVersion 1")
	for key: String in SCOPE:
		_expect(body.get(key) == SCOPE[key], "the scope's %s" % key)
	_expect(body.routingEpoch == "0" and body.authorityEpoch == "0", 'both epochs default to "0"')
	var nodes: Dictionary = body.command[1].reduce(
		func(acc: Dictionary, entry: Array) -> Dictionary:
			acc[entry[0]] = entry[1]
			return acc,
		{}
	)
	_expect(
		nodes.expected == ["record", [["partitionRevision", ["bigint", "41"]]]],
		"the expected revision as a bigint, not %s" % [nodes.expected]
	)
	_expect(nodes.schemaVersion == ["integer", "1"], "schemaVersion as an integer")
	var record_keys: Array = body.command[1].map(func(entry: Array) -> String: return entry[0])
	var sorted := record_keys.duplicate()
	sorted.sort()
	_expect(record_keys == sorted, "record keys in order, not %s" % [record_keys])
	var decoded := WorldCommands.decode_node(body.command)
	if not _expect(decoded.size() == 1, "a command that decodes"):
		return
	var command: Dictionary = decoded[0]
	_expect(command.type == "object.move_within_space", "the settled move, not %s" % command.type)
	_expect(
		(
			command.target
			== {
				"version": "1",
				"tenantId": SCOPE.tenantId,
				"worldId": SCOPE.worldId,
				"timelineId": SCOPE.timelineId,
				"kind": "world",
				"id": SCOPE.worldId,
			}
		),
		"the world as target, not %s" % [command.target]
	)
	_expect(
		(
			command.payload
			== {
				"schemaVersion": "1",
				"objectId": "fixture.trash-can",
				"pose":
				{"frameId": "frame-grove", "frameVersion": "1", "coordinates": ["12500", "11000"]},
			}
		),
		"the object and pose, not %s" % [command.payload]
	)
	var pose: Array = nodes.payload[1].filter(func(entry: Array) -> bool: return entry[0] == "pose")
	_expect(
		pose[0][1][1].has(["frameVersion", ["integer", "1"]]),
		"frameVersion as an integer, not %s" % [pose]
	)
	_expect(
		pose[0][1][1].has(["coordinates", ["array", [["string", "12500"], ["string", "11000"]]]]),
		"coordinates as decimal strings, not %s" % [pose]
	)
	var issued: String = command.issuedAt
	_expect(
		(
			(
				RegEx
				. create_from_string("^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d\\.\\d{3}Z$")
				. search(issued)
			)
			!= null
		),
		"issuedAt in UTC with milliseconds, not %s" % issued
	)
	_expect(command.attribution.effectiveActorId == "clockgrove-godot", "the add-on as actor")
	_expect(command.commandId is String and not command.commandId.is_empty(), "a command ID")
	await _client.move_object("fixture.trash-can", POSE, "41", "3", "4")
	if _expect(_transport.requests.size() == 2, "a second request"):
		body = JSON.parse_string(_transport.requests[1].body)
		_expect(body.routingEpoch == "3" and body.authorityEpoch == "4", "the given epochs")


func _test_committed() -> void:
	_start([_result(200, {"status": "committed", "eventCount": 1})])
	var answer: Dictionary = await _client.move_object("fixture.trash-can", POSE, "41")
	_expect(answer.keys() == ["receipt"], "a receipt, not %s" % [answer])
	if answer.has("receipt"):
		_expect(answer.receipt.commandId == COMMAND_ID, "the result's command ID")
		_expect(answer.receipt.value.eventCount == "1", "the decoded value, not %s" % [answer])


func _test_kernel_refusal() -> void:
	var refusal := {
		"status": "refused",
		"refusal":
		{
			"code": "precondition-failed",
			"path": "payload.objectId",
			"check": "physics.settlement@1"
		},
	}
	_start([_result(409, refusal, "rejected")])
	var answer: Dictionary = await _client.move_object("fixture.cedar", POSE, "41")
	_expect(
		answer == {"refused": "precondition-failed", "reason": "physics.settlement@1"},
		"the refusal and its check, not %s" % [answer]
	)


func _test_denied() -> void:
	_start([_result(403, {"status": "denied", "reasonCode": "runtime-grant-missing"}, "rejected")])
	var answer: Dictionary = await _client.move_object("fixture.trash-can", POSE, "41")
	_expect(
		answer == {"refused": "denied", "reason": "runtime-grant-missing"},
		"the denial and its reason code, not %s" % [answer]
	)


func _test_conflict() -> void:
	_start([_answer(409, {"error": "world_command_conflict", "kind": "revision"})])
	var answer: Dictionary = await _client.move_object("fixture.trash-can", POSE, "40")
	_expect(
		answer == {"refused": "world_command_conflict", "reason": "revision"},
		"the conflict and its kind, not %s" % [answer]
	)


func _test_unauthorized() -> void:
	_start([_answer(401, {"error": "authentication_refused"})])
	var answer: Dictionary = await _client.move_object("fixture.trash-can", POSE, "41")
	_expect(
		(
			answer
			== {
				"refused": "authentication_refused",
				"reason": "authentication_refused",
				"unauthorized": true,
			}
		),
		"an unauthorized refusal, not %s" % [answer]
	)
	_expect(_unauthorized == 1, "unauthorized emitted once, not %d times" % _unauthorized)


func _test_not_signed_in() -> void:
	_start([], func() -> String: return "")
	var answer: Dictionary = await _client.move_object("fixture.trash-can", POSE, "41")
	_expect(
		answer == {"refused": "not_signed_in", "reason": "not_signed_in"},
		"not_signed_in, not %s" % [answer]
	)
	_expect(_transport.requests.is_empty(), "nothing sent")


# --- Helpers ----------------------------------------------------------------------------------


func _start(answers: Array[Dictionary], token := func() -> String: return "token") -> void:
	_unauthorized = 0
	_transport = FakeTransport.new()
	_transport.answers = answers
	_client = Client.new()
	_client.transport = _transport
	_client.socket_opener = func(_stream: Object, _current: Callable) -> Dictionary:
		return {"socket": FakeSocket.new()}
	_client.unauthorized.connect(func() -> void: _unauthorized += 1)
	_client.connect_world(ORIGIN, SCOPE, token)


func _answer(status: int, body: Variant) -> Dictionary:
	return {"status": status, "body": JSON.stringify(body)}


## A canonical WorldCommandResult answer carrying `value`.
func _result(status: int, value: Dictionary, outcome := "committed") -> Dictionary:
	var result := {"commandId": COMMAND_ID, "outcome": outcome, "value": value, "events": []}
	if value.has("eventCount"):
		value.eventCount = 1
	return _answer(status, WorldCommands.encode_node(result))


func _same_keys(value: Dictionary, keys: Array) -> bool:
	var have := value.keys()
	have.sort()
	var want := keys.duplicate()
	want.sort()
	return have == want


func _expect(condition: bool, what: String) -> bool:
	if not condition:
		_failures.append("%s: expected %s" % [_current, what])
	return condition
