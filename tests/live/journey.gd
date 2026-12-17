## The live journey's Godot side: connects ClockgroveClient to the local world that run.mjs
## started, waits for `ready` with the fixture world's entities, asks the world to describe the
## player's space and checks the description is of the scope's space, and round-trips a Say and an
## Influence. Then it prints one marker line, a JSON object with `"journey": "ready"` and the
## client's revision and simulation time, and waits while run.mjs advances the paused clock with
## the owner credential: run.mjs writes the advanced revision as `{"revision": "<decimal>"}` to
## the file at CLOCKGROVE_ADVANCED_FILE. It passes when the client converges to that revision
## through at least one patch while staying `ready`, and the perception feed (collected from the
## start; the advanced day is the scripted event) has delivered at least one perception, every one
## of the scope's space with a description. Last, a second client whose credentials give a token
## the world refuses must ask for a fresh token once and end `authorization_lost`. Reads the
## world from CLOCKGROVE_ORIGIN, CLOCKGROVE_SCOPE (JSON) and CLOCKGROVE_CREDENTIAL (the player's),
## and never prints the credential. Exits 0 when every check passed.
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")
const Revision := preload("res://addons/clockgrove/revision.gd")

## The entities the fixture world's first space projects at seed godot-ci.
const EXPECTED_ENTITIES: Array[String] = [
	"fixture.cedar",
	"fixture.cedar-hollow",
	"fixture.companion",
	"fixture.den",
	"fixture.den-stash",
	"fixture.dependent",
	"fixture.fence-gate",
	"fixture.herb",
	"fixture.keeper",
	"fixture.pantry-bin",
	"fixture.porch",
	"fixture.sky",
	"fixture.snack-dish",
	"fixture.trash-can",
	"fixture.water-bowl",
]
const SAY_ACTOR := "fixture.keeper"
const INFLUENCE_OBJECT := "fixture.water-bowl"
const LIMIT_SECONDS := 180.0

## Every status_changed emission after the marker, as [status, revision] pairs.
var _emissions: Array[Array] = []
## Every perception the client received, in order.
var _perceptions: Array[Dictionary] = []
var _client: Client


func _initialize() -> void:
	create_timer(LIMIT_SECONDS).timeout.connect(_fail.bind("no result within the limit"))
	_run()


func _run() -> void:
	var scope: Variant = JSON.parse_string(OS.get_environment("CLOCKGROVE_SCOPE"))
	var credential := OS.get_environment("CLOCKGROVE_CREDENTIAL")
	var client := Client.new()
	_client = client
	root.add_child(client)
	# A coroutine, as a game's sign-in would be.
	var credentials := func() -> String:
		await process_frame
		return credential
	client.perceived.connect(func(perception: Dictionary) -> void: _perceptions.append(perception))
	client.connect_world(OS.get_environment("CLOCKGROVE_ORIGIN"), scope, credentials)
	while client.status != "ready":
		await client.status_changed
		if client.status not in ["connecting", "ready", "recovering"]:
			_fail("the scene ended %s" % client.status)
			return
	var entities: Array = client.scene.entities.map(
		func(entity: Dictionary) -> String: return entity.objectId
	)
	entities.sort()
	print("ready at revision %s with %s" % [client.revision, entities])
	if entities != EXPECTED_ENTITIES:
		_fail("expected the entities %s" % [EXPECTED_ENTITIES])
		return
	if not client.describe_space():
		_fail("describe_space was not sent")
		return
	var room: Dictionary = await client.space_described
	if room.spaceId != scope.spaceId or str(room.description).strip_edges().is_empty():
		_fail("the space description is not of %s or is blank" % scope.spaceId)
		return
	print("room: %s, %d exits, %d entities" % [room.name, room.exits.size(), room.entities.size()])
	var result := await client.say(SAY_ACTOR, "Good evening")
	if not result.has("receipt"):
		_fail("Say was refused: %s" % result)
		return
	var speech: Dictionary = result.receipt.speech
	if result.receipt.type != "public_say" or speech.speakerId != SAY_ACTOR:
		_fail("unexpected Say receipt")
		return
	print('Say receipt: %s says "%s"' % [speech.speakerId, speech.text])
	# The bowl starts empty, so the world rejects the offer: still a receipt, the world's answer.
	var offer := await client.influence(INFLUENCE_OBJECT, "water", client.revision)
	if not offer.has("receipt") or offer.receipt.objectId != INFLUENCE_OBJECT:
		_fail("Influence got no receipt: %s" % offer)
		return
	print("Influence receipt: %s" % offer.receipt.status)
	var converged: bool = await _converge_after_advance()
	if not converged:
		return
	if not await _perceived_in(scope):
		return
	client.disconnect_world()
	if not await _refused_exchange_is_final(scope):
		return
	quit(0)


## Waits for at least one perception (the limit timer bounds it) and checks every one is of the
## scope's space with a description. False after a failure was reported.
func _perceived_in(scope: Variant) -> bool:
	while _perceptions.is_empty():
		await process_frame
	for perception in _perceptions:
		if (
			perception.spaceId != scope.spaceId
			or str(perception.description).strip_edges().is_empty()
		):
			_fail("a perception is not of %s or has no description" % scope.spaceId)
			return false
	print("perceived %d: %s" % [_perceptions.size(), _perceptions[0].description])
	return true


## A token the world refuses (401) is exchanged once more with a fresh token; the second 401 is
## `authorization_lost`, final, with nothing reconnected. False after a failure was reported.
func _refused_exchange_is_final(scope: Variant) -> bool:
	var refused := Client.new()
	root.add_child(refused)
	var calls := [0]
	var credentials := func() -> String:
		calls[0] += 1
		return "not-a-token"
	refused.connect_world(OS.get_environment("CLOCKGROVE_ORIGIN"), scope, credentials)
	while refused.status in ["connecting", "recovering"]:
		await refused.status_changed
	if refused.status != "authorization_lost" or calls[0] != 2:
		_fail(
			(
				"a refused token ended %s after %d tokens; expected authorization_lost after 2"
				% [refused.status, calls[0]]
			)
		)
		return false
	print("a refused token: authorization_lost after %d tokens" % calls[0])
	refused.disconnect_world()
	return true


## Prints the marker, then waits until the client reaches the revision run.mjs advanced the clock
## to. False after a failure was reported.
func _converge_after_advance() -> bool:
	# Connected before the marker is printed, so no emission after it is missed.
	_client.status_changed.connect(_on_status_changed)
	var marker_revision := _client.revision
	var marker := {
		"journey": "ready",
		"revision": marker_revision,
		"simulationTime": str(_client.scene.get("simulationTime", "")),
	}
	print(JSON.stringify(marker))
	var advanced_file := OS.get_environment("CLOCKGROVE_ADVANCED_FILE")
	var target := ""
	var patches := 0
	var seen := 0
	while true:
		await process_frame
		# On one socket, after the first snapshot only patches commit, so every emission above the
		# marker's revision is a patch the client received and applied.
		while seen < _emissions.size():
			var emission: Array = _emissions[seen]
			seen += 1
			var status: String = emission[0]
			var revision: String = emission[1]
			if status != "ready":
				_fail("the scene went %s while the clock advanced" % status)
				return false
			if Revision.compare(revision, marker_revision) > 0:
				patches += 1
		if target.is_empty() and FileAccess.file_exists(advanced_file):
			var advanced: Variant = JSON.parse_string(FileAccess.get_file_as_string(advanced_file))
			if not (advanced is Dictionary) or not Revision.is_revision(advanced.get("revision")):
				_fail("the advanced revision file holds no revision")
				return false
			target = str(advanced.revision)
		if target.is_empty():
			continue
		var order := Revision.compare(_client.revision, target)
		if order > 0:
			_fail(
				"the client went past the advanced revision %s to %s" % [target, _client.revision]
			)
			return false
		if order == 0 and patches > 0:
			print("converged at revision %s after %d patches" % [target, patches])
			return true
	return false


func _on_status_changed(status: String, _scene: Dictionary) -> void:
	_emissions.append([status, _client.revision])


func _fail(why: String) -> void:
	printerr("live journey failed: ", why)
	quit(1)
