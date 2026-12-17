class_name ClockgroveAccessibilitySettings
extends VBoxContainer
## Switches for a [ClockgroveNarrator]'s captions and speech, for a game's own settings menu.
##
## Set [member narrator]; the switches follow its settings and change them, which saves them.
## [codeblock]
## var settings := ClockgroveAccessibilitySettings.new()
## settings.narrator = narrator
## $SettingsMenu.add_child(settings)
## [/codeblock]

const Narrator := preload("perception_narrator.gd")

## The narrator whose settings the switches show and change.
var narrator: Narrator:
	set = _set_narrator

var _captions := CheckButton.new()
var _speech := CheckButton.new()


func _init() -> void:
	_captions.text = "Captions"
	_speech.text = "Speech"
	_captions.toggled.connect(_on_captions_toggled)
	_speech.toggled.connect(_on_speech_toggled)
	add_child(_captions)
	add_child(_speech)


func _set_narrator(value: Narrator) -> void:
	if narrator != null:
		narrator.settings_changed.disconnect(_sync)
	narrator = value
	if narrator != null:
		narrator.settings_changed.connect(_sync)
	_sync()


func _sync() -> void:
	_captions.disabled = narrator == null
	_speech.disabled = narrator == null
	if narrator != null:
		_captions.set_pressed_no_signal(narrator.captions_enabled)
		_speech.set_pressed_no_signal(narrator.speech_enabled)


func _on_captions_toggled(pressed: bool) -> void:
	if narrator != null:
		narrator.captions_enabled = pressed


func _on_speech_toggled(pressed: bool) -> void:
	if narrator != null:
		narrator.speech_enabled = pressed
