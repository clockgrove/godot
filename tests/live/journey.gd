## The live journey's Godot side: connects ClockgroveClient to the local world that run.mjs
## started, waits for `ready` with the fixture world's entities, and round-trips a Say and an
## Influence. Reads the world from CLOCKGROVE_ORIGIN, CLOCKGROVE_SCOPE (JSON) and
## CLOCKGROVE_CREDENTIAL, and never prints the credential. Exits 0 when every check passed.
extends SceneTree

const Client := preload("res://addons/clockgrove/clockgrove_client.gd")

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
const LIMIT_SECONDS := 120.0


func _initialize() -> void:
	create_timer(LIMIT_SECONDS).timeout.connect(_fail.bind("no result within the limit"))
	_run()


func _run() -> void:
	var scope: Variant = JSON.parse_string(OS.get_environment("CLOCKGROVE_SCOPE"))
	var credential := OS.get_environment("CLOCKGROVE_CREDENTIAL")
	var client := Client.new()
	root.add_child(client)
	# A coroutine, as a game's sign-in would be.
	var credentials := func() -> String:
		await process_frame
		return credential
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
	client.disconnect_world()
	quit(0)


func _fail(why: String) -> void:
	printerr("live journey failed: ", why)
	quit(1)
