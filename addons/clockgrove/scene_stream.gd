## The scene feed of one scope: the committed projection and its revision, the patch buffer, the
## backfill and snapshot requests, the reconnect schedule and the client status, as the scene
## protocol's "Ordering and convergence", "Reconnect and recovery" and "Client status" sections
## state them.
##
## It has no socket, clock or credential of its own. A transport (ClockgroveClient's Godot
## transport, or the conformance adapter's fake) provides `now()`, `schedule(ms, callback)`,
## `cancel(id)`, `random()` and `open_socket(url, protocols, stream)`, and calls `socket_opened`,
## `socket_text`, `socket_binary` and `socket_closed` back on this stream.
extends RefCounted

## Reported each time the status changes, with each newly committed projection, and with each
## `recovering`. `scene` is the committed projection, empty when there is none.
signal changed(status: String, scene: Dictionary)
## A transient cue, once per dedupe key while it has not expired.
signal cue(cue: Dictionary)

enum { UNCHANGED, COMMITTED, BROKEN }

const Decoder := preload("scene_decoder.gd")
const Revision := preload("revision.gd")

const PROTOCOL_VERSION := 1
const ASSET_MANIFEST_VERSION := 3
const SCENE_SUBPROTOCOL := "clockgrove.scene.v1"
const BEARER_PREFIX := "clockgrove.bearer."
## SCENE_RECOVERY: buffered patches, the largest revision gap, the gap wait and request lifetime.
const MAX_BUFFERED := 4
const MAX_REVISION_GAP := 64
const GAP_WAIT_MS := 1000
const REQUEST_LIFETIME_MS := 30000
## SCENE_RECONNECT: the first delay, the attempts, and the delay cap.
const FIRST_DELAY_MS := 1000
const RECONNECT_ATTEMPTS := 5
const MAX_DELAY_MS := 16000

var status := ""
## The committed projection, empty when there is none.
var scene: Dictionary = {}

var _origin: String
var _scope: Dictionary
var _credentials: Callable
var _transport: Object

var _final := false
var _stopped := true
var _socket: Object = null
var _socket_open := false
var _generation := 0
var _connection_version := 0
var _delivered: Array[String] = []
var _delivered_since_resume := false
var _ready_on_socket := false
var _buffer: Array[Dictionary] = []
var _outstanding := ""  # "", "backfill" or "snapshot"
var _needed := ""  # the highest revision seen and discarded; "" for none
var _reconnects := 0
var _older_server := false
var _reconnect_timer := -1
var _gap_timer := -1
var _request_timer := -1
var _delivery_timer := -1
var _cue_keys := {}


func _init(origin: String, scope: Dictionary, credentials: Callable, transport: Object) -> void:
	_origin = origin
	_scope = scope
	_credentials = credentials
	_transport = transport


## The committed revision, "" when there is no projection.
func revision() -> String:
	return scene.get("revision", "")


## Opens the scene socket, retiring any previous one. Also the manual retry after a final status.
func start() -> void:
	_retire()
	_final = false
	_stopped = false
	_reconnects = 0
	_older_server = false
	_open()


## Retires the socket and stops every timer. Nothing is reported after it.
func stop() -> void:
	_stopped = true
	_retire()


# --- Socket events ----------------------------------------------------------------------------


func socket_opened(socket: Object, selected_protocol: String) -> void:
	if socket != _socket or _final:
		return
	if selected_protocol != SCENE_SUBPROTOCOL:
		_finish("unavailable")
		return
	_socket_open = true
	_send_resume()
	_cancel(_delivery_timer)
	_delivery_timer = _transport.schedule(REQUEST_LIFETIME_MS, _on_delivery_timeout)
	_report(false)


func socket_text(socket: Object, text: String) -> void:
	if socket != _socket or _final:
		return
	var message := Decoder.decode_frame(text, _scope)
	match message.kind:
		"broken":
			push_warning("Clockgrove scene stream broken: %s" % message.error)
			_finish("unavailable")
		"compatibility":
			if message.older:
				_older_server = true
				_discard_scene()
				_reconnect()
			else:
				_finish(message.code)
		"recovery":
			_on_recovery(message.reason)
		"disconnect":
			_on_disconnect(message.reason)
		"cue":
			_on_cue(message.cue)
		"snapshot", "patch":
			_on_projection(message)


func socket_binary(socket: Object) -> void:
	if socket == _socket and not _final:
		_finish("unavailable")


func socket_closed(socket: Object) -> void:
	if socket == _socket and not _final:
		_reconnect()


# --- Controls ---------------------------------------------------------------------------------


func _on_recovery(reason: String) -> void:
	match reason:
		"snapshot_required":
			# The server will send a snapshot on this socket: keep the socket and the scene.
			_outstanding = "snapshot"
			_delivered_since_resume = false
			_cancel(_gap_timer)
			_gap_timer = -1
			_report(false)
		"asset_manifest_changed":
			_finish("unavailable")
		_:
			_reconnect()


func _on_disconnect(reason: String) -> void:
	match reason:
		"unauthorized":
			_finish("authorization_lost")
		"stale_authority_epoch":
			_reconnect()
		_:
			_finish("unavailable")


func _on_cue(payload: Dictionary) -> void:
	var now_key := Decoder.timestamp_key(Time.get_datetime_string_from_system(true) + "Z")
	for key: String in _cue_keys.keys():
		if _cue_keys[key] <= now_key:
			_cue_keys.erase(key)
	if _cue_keys.has(payload.dedupeKey):
		return
	_cue_keys[payload.dedupeKey] = Decoder.timestamp_key(payload.expiresAt)
	cue.emit(payload)


# --- Projection messages ----------------------------------------------------------------------


func _on_projection(message: Dictionary) -> void:
	var revision_delivered: String = message.revision if message.kind == "snapshot" else message.to
	_delivered.append(revision_delivered)
	if _delivered.size() > 4:
		_delivered.remove_at(0)
	var committed := false
	if not scene.is_empty() and message.audience_hash != scene.audienceHash:
		# Nothing from the old audience may survive.
		_discard_scene()
		if message.kind == "patch":
			_needed = Revision.later(_needed, message.to)
			_request_snapshot()
	if message.kind == "snapshot":
		committed = _take_snapshot(message)
	elif scene.is_empty():
		_needed = Revision.later(_needed, message.to)
		_request_snapshot()
	else:
		_take_patch(message)
	var outcome := _apply_buffer(committed)
	if outcome == BROKEN:
		return
	_acknowledge()
	_report(outcome == COMMITTED)


func _take_snapshot(message: Dictionary) -> bool:
	var current := revision()
	var order := 1 if current.is_empty() else Revision.compare(message.revision, current)
	if order < 0 or order == 0 and _outstanding != "snapshot":
		return false
	scene = message.projection
	_buffer = _buffer.filter(
		func(patch: Dictionary) -> bool: return Revision.compare(patch.to, scene.revision) > 0
	)
	return true


func _take_patch(message: Dictionary) -> void:
	var current := revision()
	if Revision.compare(message.to, current) <= 0:
		return  # stale
	if Revision.compare(message.from, current) < 0:
		_needed = Revision.later(_needed, message.to)
		_request_snapshot()  # overlaps the committed revision
		return
	for patch in _buffer:
		if patch.message_id == message.message_id:
			return  # duplicate
	if Revision.gap_exceeds(current, message.from, MAX_REVISION_GAP):
		_needed = Revision.later(_needed, message.to)
		_request_snapshot()  # beyond what the runtime can backfill: never buffered
		return
	_buffer.append(message)


## Commits every buffered patch that continues the committed revision, then enforces the buffer's
## limits and the gap wait. Answers COMMITTED when a projection was committed (`committed` says a
## snapshot already was), BROKEN when a patch broke the stream, or UNCHANGED.
func _apply_buffer(committed: bool) -> int:
	_buffer.sort_custom(_patch_before)
	var applied := true
	while applied and not scene.is_empty():
		applied = false
		for index in _buffer.size():
			var patch: Dictionary = _buffer[index]
			if patch.from != scene.revision:
				continue
			_buffer.remove_at(index)
			var next := Decoder.apply_patch(scene, patch)
			if next.is_empty():
				push_warning("Clockgrove scene stream broken: patch %s is invalid" % patch.to)
				_finish("unavailable")
				return BROKEN
			scene = next
			committed = true
			applied = true
			break
	if not scene.is_empty():
		_buffer = _buffer.filter(
			func(patch: Dictionary) -> bool: return Revision.compare(patch.to, scene.revision) > 0
		)
	if _buffer.size() > MAX_BUFFERED:
		for patch in _buffer.slice(MAX_BUFFERED):
			_needed = Revision.later(_needed, patch.to)
		_buffer.resize(MAX_BUFFERED)
		_request_snapshot()
	if committed:
		_on_commit()
	if _buffer.is_empty():
		_cancel(_gap_timer)
		_gap_timer = -1
	elif _gap_timer == -1 and _outstanding.is_empty():
		_gap_timer = _transport.schedule(GAP_WAIT_MS, _on_gap_timeout)
	return COMMITTED if committed else UNCHANGED


static func _patch_before(a: Dictionary, b: Dictionary) -> bool:
	var order := Revision.compare(a.from, b.from)
	if order == 0:
		order = Revision.compare(a.to, b.to)
	if order == 0:
		return a.message_id < b.message_id
	return order < 0


func _on_commit() -> void:
	_reconnects = 0
	_older_server = false
	_delivered_since_resume = true
	_cancel(_delivery_timer)
	_delivery_timer = -1
	if _outstanding.is_empty():
		return
	if _buffer.is_empty() and (_needed.is_empty() or Revision.compare(revision(), _needed) >= 0):
		_outstanding = ""
		_needed = ""
		_cancel(_request_timer)
		_request_timer = -1
	else:
		_restart_request_timer()  # progress


## Sends `ack` for the committed revision when it was delivered on this connection version and
## not yet acknowledged, and forgets the delivered revisions up to it.
func _acknowledge() -> void:
	var current := revision()
	if current.is_empty() or not _delivered.has(current) or not _socket_open:
		return
	_delivered = _delivered.filter(
		func(delivered: String) -> bool: return Revision.compare(delivered, current) > 0
	)
	_send(
		{
			"protocolVersion": PROTOCOL_VERSION,
			"type": "ack",
			"revision": current,
			"connectionVersion": _connection_version,
		}
	)


# --- Requests ---------------------------------------------------------------------------------


func _send_resume() -> void:
	_connection_version += 1
	_delivered.clear()
	_delivered_since_resume = false
	var last: Variant = null
	if scene.is_empty():
		_outstanding = "snapshot"
	elif _outstanding != "snapshot":
		last = scene.revision
	_send(
		{
			"protocolVersion": PROTOCOL_VERSION,
			"type": "resume",
			"lastAppliedRevision": last,
			"assetManifestVersion": ASSET_MANIFEST_VERSION,
		}
	)


func _request_snapshot() -> void:
	if _outstanding == "snapshot":
		return
	_outstanding = "snapshot"
	_cancel(_gap_timer)
	_gap_timer = -1
	if _socket_open:
		_send_resume()
		_restart_request_timer()


func _on_gap_timeout() -> void:
	_gap_timer = -1
	if _buffer.is_empty() or not _outstanding.is_empty() or not _socket_open:
		return
	_outstanding = "backfill"
	_send_resume()
	_restart_request_timer()
	_report(false)


func _restart_request_timer() -> void:
	_cancel(_request_timer)
	_request_timer = _transport.schedule(REQUEST_LIFETIME_MS, _on_request_timeout)


## A request with no progress escalates: a backfill to a snapshot request, a snapshot request to a
## reconnect.
func _on_request_timeout() -> void:
	_request_timer = -1
	if _outstanding == "backfill":
		_outstanding = ""
		_request_snapshot()
		_report(false)
	elif _outstanding == "snapshot":
		_reconnect()


func _on_delivery_timeout() -> void:
	_delivery_timer = -1
	_reconnect()


# --- Sockets and reconnects -------------------------------------------------------------------


func _open() -> void:
	_generation += 1
	var generation := _generation
	_connection_version = 0
	_socket_open = false
	_ready_on_socket = false
	_delivered_since_resume = false
	_report(false)
	var credential: Variant = await _credentials.call()
	if generation != _generation or _final or _stopped:
		return
	if not credential is String or credential.is_empty():
		push_warning("Clockgrove: the credentials callable gave no credential")
		_finish("unavailable")
		return
	var protocols := PackedStringArray([SCENE_SUBPROTOCOL, BEARER_PREFIX + credential])
	_socket = _transport.open_socket(_socket_url(), protocols, self)
	if _socket == null:
		_finish("unavailable")
		return
	# A socket that never opens is a loss too. The protocol bounds only the wait after `resume`,
	# so the same request lifetime bounds the opening.
	_delivery_timer = _transport.schedule(REQUEST_LIFETIME_MS, _on_delivery_timeout)


func _socket_url() -> String:
	var url := _origin.trim_suffix("/")
	if url.begins_with("https://"):
		url = "wss://" + url.trim_prefix("https://")
	elif url.begins_with("http://"):
		url = "ws://" + url.trim_prefix("http://")
	var query := PackedStringArray()
	for key in ["tenantId", "worldId", "timelineId", "spaceId"]:
		query.append("%s=%s" % [key, String(_scope[key]).uri_encode()])
	return url + "/v1/projection?" + "&".join(query)


## Schedules a reconnect with jittered exponential backoff, keeping the committed scene. The sixth
## loss in a row is final, except while an older server is waited out.
func _reconnect() -> void:
	_retire()
	if _outstanding == "backfill":
		_outstanding = ""  # the new socket's resume carries the committed revision
	if not _older_server and _reconnects >= RECONNECT_ATTEMPTS:
		_finish("unavailable")
		return
	var delay := mini(FIRST_DELAY_MS * (1 << mini(_reconnects, 4)), MAX_DELAY_MS)
	var jitter: float = _transport.random()
	_reconnects += 1
	_reconnect_timer = _transport.schedule(int(delay * (1.0 - jitter / 2.0)), _on_reconnect_due)
	_report(true)


func _on_reconnect_due() -> void:
	_reconnect_timer = -1
	_open()


func _retire() -> void:
	_generation += 1
	if _socket != null:
		_socket.close()
	_socket = null
	_socket_open = false
	for timer in [_reconnect_timer, _gap_timer, _request_timer, _delivery_timer]:
		_cancel(timer)
	_reconnect_timer = -1
	_gap_timer = -1
	_request_timer = -1
	_delivery_timer = -1


func _discard_scene() -> void:
	scene = {}
	_buffer.clear()


func _finish(final_status: String) -> void:
	_retire()
	_final = true
	_discard_scene()
	_outstanding = ""
	_needed = ""
	status = final_status
	changed.emit(status, scene)


func _send(control: Dictionary) -> void:
	_socket.send_text(JSON.stringify(control))


func _cancel(timer: int) -> void:
	if timer != -1:
		_transport.cancel(timer)


# --- Status -----------------------------------------------------------------------------------


func _current_status() -> String:
	if _reconnect_timer != -1:
		return "recovering"
	if (
		_socket_open
		and not scene.is_empty()
		and _delivered_since_resume
		and _buffer.is_empty()
		and _outstanding.is_empty()
	):
		_ready_on_socket = true
		return "ready"
	return "recovering" if _ready_on_socket else "connecting"


func _report(force: bool) -> void:
	if _final or _stopped:
		return
	var next := _current_status()
	if next != status or force or next == "recovering":
		status = next
		changed.emit(status, scene)
