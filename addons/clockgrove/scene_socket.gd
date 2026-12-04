## Opens the scene socket of one scope as the scene protocol's "Connecting" section states it: it
## exchanges a fresh token from the game's credentials callable for a connection ticket
## (`POST /v1/connection-tickets`), then opens `/v1/projection` with the subprotocols
## `clockgrove.scene.v1` and `clockgrove.ticket.<ticket>`. The token goes only in the exchange's
## `authorization` header: never in the socket's URL or its subprotocols.
##
## The exchange retries as the specification states: a transport failure, a 429, a 5xx or a 401
## `issuer-unavailable` twice, after 1 s and then 2 s; any other 401 once, with a fresh token,
## except `membership-banned`. A 401 after that retry, a 401 `membership-banned` or a 403 is
## `authorization_lost`; an exchange that still fails is a lost connection, reconnected like a
## closed socket. Any other answer (400 `invalid_scene_scope`, a client bug) is not retried: it
## is final `unavailable`. A ticket with 5 s or less left, measured on the monotonic clock from
## when the exchange was sent, is exchanged again at once.
##
## [method open] is the scene stream's opener: it answers `{"socket": socket, "renew_at": ms}`,
## where `renew_at` is the transport clock's reading 5 s before the token's authentication expires,
## when the stream replaces the socket with one opened with a fresh token and ticket; or
## `{"failure": reason}`, `reason` being `authorization_lost`, `unavailable` (the socket could not
## be created), `lost` or `abandoned` (the connect was retired meanwhile).
extends RefCounted

const Decoder := preload("scene_decoder.gd")

const TICKET_ROUTE := "/v1/connection-tickets"
const SCENE_ROUTE := "/v1/projection"
const SCENE_SUBPROTOCOL := "clockgrove.scene.v1"
const TICKET_PREFIX := "clockgrove.ticket."
## TICKET_RENEW_MARGIN_MS: a ticket with this much or less left is not used, and a socket is renewed
## this long before its token's authentication expires.
const RENEW_MARGIN_MS := 5000
## The exchange's retry delays: the reconnect schedule's first two steps.
const RETRY_DELAYS_MS: Array[int] = [1000, 2000]
## A banned membership is refused whatever the token: a fresh one cannot change the answer.
const MEMBERSHIP_BANNED := "membership-banned"
## The token's issuer's keys could not be fetched: an outage, retried like a 503.
const ISSUER_UNAVAILABLE := "issuer-unavailable"

var _origin: String
var _scope: Dictionary
var _credentials: Callable
var _transport: Object


## A wait on the transport's clock.
class Pause:
	extends RefCounted
	signal elapsed


func _init(origin: String, scope: Dictionary, credentials: Callable, transport: Object) -> void:
	_origin = origin.trim_suffix("/")
	_scope = scope
	_credentials = credentials
	_transport = transport


## Exchanges a ticket, then opens the socket for `stream`. `current` answers whether the connect
## this serves is still wanted; once it is not, nothing more is sent and no socket is opened.
func open(stream: Object, current: Callable) -> Dictionary:
	var ticket: Dictionary = await exchange(current)
	if ticket.has("failure"):
		return ticket
	var protocols := PackedStringArray([SCENE_SUBPROTOCOL, TICKET_PREFIX + ticket.ticket])
	var socket: Object = _transport.open_socket(socket_url(), protocols, stream)
	if socket == null:
		return {"failure": "unavailable"}
	var renew_at: int = ticket.sent_at + ticket.authentication_expires_in_ms - RENEW_MARGIN_MS
	return {"socket": socket, "renew_at": renew_at}


## Exchanges a fresh token for a connection ticket of the scope. Answers the decoded ticket with
## `sent_at`, the transport clock's reading when the exchange that issued it was sent, or
## `{"failure": reason}`.
func exchange(current: Callable) -> Dictionary:
	var refreshed := false
	var retry := 0
	while current.call():
		var token: Variant = await _credentials.call()
		if not current.call():
			break
		if not token is String or token.is_empty():
			push_warning("Clockgrove: the credentials callable gave no token")
			return {"failure": "authorization_lost"}
		var headers := PackedStringArray(
			["authorization: Bearer " + token, "content-type: application/json"]
		)
		var body := {}
		for key in Decoder.SCOPE_KEYS:
			body[key] = _scope[key]
		var sent_at: int = _transport.now()
		var answer: Dictionary = await _transport.request(
			_origin + TICKET_ROUTE, headers, JSON.stringify(body)
		)
		if not current.call():
			break
		var status: int = answer.status
		var text: String = answer.body
		var value: Variant = JSON.parse_string(text) if not text.is_empty() else null
		var reason := ""
		var wait := true
		if status == 200:
			var ticket := Decoder.decode_ticket(value)
			if ticket.is_empty():
				status = 503  # an answer that does not decode: the server decided nothing
			elif ticket.expires_in_ms - (_transport.now() - sent_at) > RENEW_MARGIN_MS:
				ticket.sent_at = sent_at
				return ticket
			else:
				status = 503  # too little left: a fresh token yields a fresh ticket at once
				wait = false
		elif status == 0:
			status = 503  # a transport failure
		elif value is Dictionary:
			if value.get("reason") is String:
				reason = value.reason
			elif value.get("error") is String:
				reason = value.error
			if status == 401 and reason == ISSUER_UNAVAILABLE:
				status = 503
		if status == 401 and not refreshed and reason != MEMBERSHIP_BANNED:
			refreshed = true
			continue
		if status == 401 or status == 403:
			return {"failure": "authorization_lost"}
		if status != 429 and status < 500:
			return {"failure": "unavailable"}  # 400 invalid_scene_scope: a client bug, not retried
		if retry >= RETRY_DELAYS_MS.size():
			return {"failure": "lost"}
		if wait:
			var pause := Pause.new()
			_transport.schedule(RETRY_DELAYS_MS[retry], pause.elapsed.emit)
			await pause.elapsed
		retry += 1
	return {"failure": "abandoned"}


## The scene socket's URL: the scope as query parameters, `ws` or `wss` as the origin is `http` or
## `https`. It carries no credential and no ticket.
func socket_url() -> String:
	var url := _origin
	if url.begins_with("https://"):
		url = "wss://" + url.trim_prefix("https://")
	elif url.begins_with("http://"):
		url = "ws://" + url.trim_prefix("http://")
	var query := PackedStringArray()
	for key in Decoder.SCOPE_KEYS:
		query.append("%s=%s" % [key, String(_scope[key]).uri_encode()])
	return url + SCENE_ROUTE + "?" + "&".join(query)
