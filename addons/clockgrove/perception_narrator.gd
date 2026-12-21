class_name ClockgroveNarrator
extends Node
## Captions, screen-reader announcements and optional speech for what a [ClockgroveClient]'s
## persona or view perceives.
##
## Add it to the tree and set [member client]. Each [signal ClockgroveClient.perceived] becomes a
## caption at the bottom of the screen (the latest three, each for five seconds), with the
## direction it came from relative to the current camera when the perception names an entity whose
## pose is in the scene. Each one is also announced through Godot's accessibility support (a
## polite live region), at most once every [constant ANNOUNCE_INTERVAL_MS], the ones in between
## grouped; a perception addressed to the viewer (its [code]reasonCode[/code] is
## [code]direct-target[/code]) is never dropped from the group. With [member speech_enabled] each
## announcement is also spoken with Godot's text-to-speech, which needs the project setting
## [code]audio/general/text_to_speech[/code]. The [constant DESCRIBE_ACTION] input action (F2
## unless the game binds it) reads where the viewer is.
## [member captions_enabled] and [member speech_enabled] persist in [member settings_path];
## [ClockgroveAccessibilitySettings] offers both as switches for a game's settings menu.
## [codeblock]
## var narrator := ClockgroveNarrator.new()
## narrator.client = client
## add_child(narrator)
## [/codeblock]

## A caption was shown: a perception, a gap or a location description. Emitted only while
## [member captions_enabled].
signal captioned(text: String)
## [param text] was announced to screen readers, rate-limited except for location descriptions.
signal announced(text: String)
## [param text] is to be spoken: emitted for each announcement while [member speech_enabled],
## whether or not the platform has a text-to-speech voice.
signal speech_requested(text: String)
## [member captions_enabled] or [member speech_enabled] changed, or was loaded.
signal settings_changed

## The input action that reads the description of where the viewer is. [method Node._ready] adds
## it, bound to F2, when the game has not defined it.
const DESCRIBE_ACTION := "clockgrove_describe_location"
## The shortest time between two rate-limited announcements, in milliseconds.
const ANNOUNCE_INTERVAL_MS := 1500
## How many waiting announcements other than those addressed to the viewer are kept; older ones
## are dropped. A perception whose [code]reasonCode[/code] is [code]direct-target[/code] is never
## dropped.
const MAX_PENDING := 3
## How many captions are shown at once.
const CAPTION_LINES := 3
## How long a caption stays, in milliseconds.
const CAPTION_MS := 5000
## The caption for [signal ClockgroveClient.perception_gap].
const GAP_TEXT := "Some events were missed."
const Client := preload("clockgrove_client.gd")
const GodotTransport := preload("godot_transport.gd")
const Types := preload("scene_types.gd")

## The client whose perceptions and space descriptions are narrated.
var client: Client:
	set = _set_client

## The clock and timers: [code]now()[/code], [code]schedule(ms, callback)[/code] and
## [code]cancel(id)[/code]. Left null, [method Node._ready] adds a Godot transport as a child. A
## test may set its own.
var transport: Object

## Where [member captions_enabled] and [member speech_enabled] are saved.
var settings_path := "user://clockgrove_accessibility.cfg"

## Shows captions. On by default; saved on change.
var captions_enabled := true:
	set = _set_captions_enabled

## Speaks each announcement with Godot's text-to-speech. Off by default; saved on change.
var speech_enabled := false:
	set = _set_speech_enabled

var _loading := false
var _layer: CanvasLayer
var _caption_label: Label
var _live_label: Label
var _lines: Array[Dictionary] = []
var _next_line := 0
var _last_announced := -1
var _pending: Array[Dictionary] = []
var _timer := -1


func _init() -> void:
	_layer = CanvasLayer.new()
	_caption_label = Label.new()
	_caption_label.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	_caption_label.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_caption_label.offset_top = -120
	_caption_label.offset_bottom = -16
	_caption_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_caption_label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	_caption_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_caption_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(_caption_label)
	_live_label = Label.new()
	_live_label.accessibility_live = AccessibilityServer.LIVE_POLITE
	_live_label.self_modulate = Color.TRANSPARENT
	_live_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(_live_label)
	add_child(_layer)


func _ready() -> void:
	if transport == null:
		transport = GodotTransport.new()
		add_child(transport)
	if not InputMap.has_action(DESCRIBE_ACTION):
		InputMap.add_action(DESCRIBE_ACTION)
		var key := InputEventKey.new()
		key.physical_keycode = KEY_F2
		InputMap.action_add_event(DESCRIBE_ACTION, key)
	load_settings()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(DESCRIBE_ACTION):
		describe_location()
		get_viewport().set_input_as_handled()


## Reads [member captions_enabled] and [member speech_enabled] from [member settings_path]; a
## missing or unreadable file keeps the current values.
func load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(settings_path) == OK:
		_loading = true
		captions_enabled = config.get_value("accessibility", "captions", captions_enabled)
		speech_enabled = config.get_value("accessibility", "speech", speech_enabled)
		_loading = false
	_caption_label.visible = captions_enabled
	settings_changed.emit()


## Writes [member captions_enabled] and [member speech_enabled] to [member settings_path].
func save_settings() -> void:
	var config := ConfigFile.new()
	config.set_value("accessibility", "captions", captions_enabled)
	config.set_value("accessibility", "speech", speech_enabled)
	config.save(settings_path)


## Asks the world for the description of where the viewer is; [signal announced] reads it.
## Answers false when there is no client or its scene socket is not open.
func describe_location() -> bool:
	return client != null and client.describe_space()


## The caption of [param perception]: its description, with the direction it came from relative to
## the current camera when it names an entity whose pose is in the scene, as in
## [code]A loud thud from the desk, to your left.[/code] When it carries speech, the words follow
## in double quotes unless the description already holds them, as in
## [code]A visitor whispers to you. "Meet me at dawn."[/code]
func caption_for(perception: Dictionary) -> String:
	var description := str(perception.get("description", ""))
	var caption := description
	var direction := _direction_to(str(perception.get("actorId", perception.get("targetId", ""))))
	if not direction.is_empty():
		var punctuation := "."
		if description.right(1) in [".", "!", "?"]:
			punctuation = description.right(1)
			description = description.left(-1)
		caption = "%s, %s%s" % [description, direction, punctuation]
	var speech: Variant = perception.get("speech")
	if speech is Dictionary:
		var words := str(speech.get("text", ""))
		if not words.is_empty() and not caption.contains(words):
			caption = '%s "%s"' % [caption, words] if not caption.is_empty() else '"%s"' % words
	return caption


## The direction of [param local], a position in a 3D camera's own space: [code]ahead[/code]
## within 45 degrees of where it looks, [code]behind[/code] within 45 degrees of the opposite,
## otherwise [code]to your right[/code] or [code]to your left[/code].
static func direction_of(local: Vector3) -> String:
	var angle := absf(rad_to_deg(atan2(local.x, -local.z)))
	if angle <= 45.0:
		return "ahead"
	if angle >= 135.0:
		return "behind"
	return "to your right" if local.x > 0.0 else "to your left"


func _set_client(value: Client) -> void:
	if client != null:
		client.perceived.disconnect(_on_perceived)
		client.perception_gap.disconnect(_on_perception_gap)
		client.space_described.disconnect(_on_space_described)
	client = value
	if client != null:
		client.perceived.connect(_on_perceived)
		client.perception_gap.connect(_on_perception_gap)
		client.space_described.connect(_on_space_described)


func _set_captions_enabled(value: bool) -> void:
	captions_enabled = value
	_caption_label.visible = value
	if not _loading:
		save_settings()
		settings_changed.emit()


func _set_speech_enabled(value: bool) -> void:
	speech_enabled = value
	if not _loading:
		save_settings()
		settings_changed.emit()


func _on_perceived(perception: Dictionary) -> void:
	_narrate(caption_for(perception), perception.get("reasonCode") == "direct-target")


func _on_perception_gap() -> void:
	_narrate(GAP_TEXT)


func _on_space_described(description: Dictionary) -> void:
	var text := "%s. %s" % [description.get("name", ""), description.get("description", "")]
	var exits: PackedStringArray = []
	for exit: Dictionary in description.get("exits", []):
		exits.append(str(exit.get("name", "")))
	if not exits.is_empty():
		text += " Exits: %s." % ", ".join(exits)
	var entities: PackedStringArray = []
	for entity: Dictionary in description.get("entities", []):
		entities.append(str(entity.get("name", "")))
	if not entities.is_empty():
		text += " You see: %s." % ", ".join(entities)
	_caption(text)
	_announce(text, true)
	if _timer != -1:
		transport.cancel(_timer)
		_timer = transport.schedule(ANNOUNCE_INTERVAL_MS, _flush)


## [param keep] marks an announcement addressed to the viewer, which waiting never drops.
func _narrate(text: String, keep := false) -> void:
	_caption(text)
	var now: int = transport.now()
	if _timer == -1 and (_last_announced < 0 or now - _last_announced >= ANNOUNCE_INTERVAL_MS):
		_announce(text, false)
		return
	_pending.append({"text": text, "keep": keep})
	var other := func(entry: Dictionary) -> bool: return not entry.keep
	if _pending.filter(other).size() > MAX_PENDING:
		_pending.remove_at(_pending.find_custom(other))
	if _timer == -1:
		_timer = transport.schedule(_last_announced + ANNOUNCE_INTERVAL_MS - now, _flush)


func _flush() -> void:
	_timer = -1
	if _pending.is_empty():
		return
	var texts: PackedStringArray = []
	for entry in _pending:
		texts.append(entry.text)
	var text := " ".join(texts)
	_pending.clear()
	_announce(text, false)


func _announce(text: String, interrupt: bool) -> void:
	_last_announced = transport.now()
	_live_label.text = text
	announced.emit(text)
	if speech_enabled:
		speech_requested.emit(text)
		_speak(text, interrupt)


func _speak(text: String, interrupt: bool) -> void:
	if not ProjectSettings.get_setting("audio/general/text_to_speech", false):
		return
	if not DisplayServer.has_feature(DisplayServer.FEATURE_TEXT_TO_SPEECH):
		return
	var voice := ""
	var voices := DisplayServer.tts_get_voices_for_language(OS.get_locale_language())
	if not voices.is_empty():
		voice = voices[0]
	else:
		var all := DisplayServer.tts_get_voices()
		if all.is_empty():
			return
		voice = str(all[0].get("id", ""))
	DisplayServer.tts_speak(text, voice, 50, 1.0, 1.0, 0, interrupt)


func _caption(text: String) -> void:
	if not captions_enabled:
		return
	_next_line += 1
	var id := _next_line
	_lines.append({"id": id, "text": text})
	if _lines.size() > CAPTION_LINES:
		_lines = _lines.slice(-CAPTION_LINES)
	_show_lines()
	transport.schedule(CAPTION_MS, _expire.bind(id))
	captioned.emit(text)


func _expire(id: int) -> void:
	_lines = _lines.filter(func(line: Dictionary) -> bool: return line.id != id)
	_show_lines()


func _show_lines() -> void:
	var texts: PackedStringArray = []
	for line in _lines:
		texts.append(line.text)
	_caption_label.text = "\n".join(texts)


func _direction_to(object_id: String) -> String:
	if object_id.is_empty() or client == null or not is_inside_tree():
		return ""
	var pose := {}
	for entity: Dictionary in client.scene.get("entities", []):
		if entity.get("objectId") == object_id:
			pose = entity.get("pose", {})
	if pose.is_empty():
		return ""
	var frame := client.frame(str(pose.get("frameId", "")))
	if frame.is_empty():
		return ""
	var position := Types.to_position(pose.get("coordinates", []), frame)
	var camera_3d := get_viewport().get_camera_3d()
	if camera_3d != null:
		return direction_of(camera_3d.global_transform.affine_inverse() * position)
	var camera_2d := get_viewport().get_camera_2d()
	if camera_2d != null:
		if position.x > camera_2d.global_position.x:
			return "to your right"
		if position.x < camera_2d.global_position.x:
			return "to your left"
	return ""
