## The client's transport in a running game: WebSocketPeer sockets polled each frame, HTTPRequest
## for commands, Timer nodes for the stream's timers. ClockgroveClient adds it as its child.
extends Node

## The largest frame a socket accepts. The protocol sets no limit, and a whole snapshot is one
## frame.
const INBOUND_BUFFER_BYTES := 16 * 1024 * 1024

var _sockets: Array[Socket] = []
var _timers := {}
var _next_timer := 0
var _rng := RandomNumberGenerator.new()


class Socket:
	extends RefCounted
	var peer := WebSocketPeer.new()
	var stream: Object
	var opened := false

	func send_text(text: String) -> void:
		peer.send_text(text)

	func close() -> void:
		stream = null
		peer.close()


func now() -> int:
	return Time.get_ticks_msec()


func random() -> float:
	return _rng.randf()


func schedule(ms: int, callback: Callable) -> int:
	_next_timer += 1
	var id := _next_timer
	var timer := Timer.new()
	timer.one_shot = true
	timer.wait_time = maxf(ms, 1) / 1000.0
	timer.timeout.connect(
		func() -> void:
			_timers.erase(id)
			timer.queue_free()
			callback.call()
	)
	_timers[id] = timer
	add_child(timer)
	timer.start()
	return id


func cancel(id: int) -> void:
	var timer: Timer = _timers.get(id)
	if timer != null:
		_timers.erase(id)
		timer.queue_free()


func open_socket(url: String, protocols: PackedStringArray, stream: Object) -> Object:
	var socket := Socket.new()
	socket.stream = stream
	socket.peer.supported_protocols = protocols
	socket.peer.inbound_buffer_size = INBOUND_BUFFER_BYTES
	if socket.peer.connect_to_url(url) != OK:
		return null
	_sockets.append(socket)
	return socket


func request(url: String, headers: PackedStringArray, body: String) -> Dictionary:
	var http := HTTPRequest.new()
	add_child(http)
	if http.request(url, headers, HTTPClient.METHOD_POST, body) != OK:
		http.queue_free()
		return {"status": 0, "body": ""}
	var answer: Array = await http.request_completed
	http.queue_free()
	if answer[0] != HTTPRequest.RESULT_SUCCESS:
		return {"status": 0, "body": ""}
	return {"status": answer[1], "body": answer[3].get_string_from_utf8()}


func _process(_delta: float) -> void:
	for socket in _sockets.duplicate():
		_poll(socket)


func _poll(socket: Socket) -> void:
	var peer := socket.peer
	peer.poll()
	var state := peer.get_ready_state()
	if socket.stream == null:
		if state == WebSocketPeer.STATE_CLOSED:
			_sockets.erase(socket)
		return
	if state == WebSocketPeer.STATE_OPEN and not socket.opened:
		socket.opened = true
		socket.stream.socket_opened(socket, peer.get_selected_protocol())
	while socket.stream != null and peer.get_available_packet_count() > 0:
		var packet := peer.get_packet()
		if peer.was_string_packet():
			socket.stream.socket_text(socket, packet.get_string_from_utf8())
		else:
			socket.stream.socket_binary(socket)
	if state == WebSocketPeer.STATE_CLOSED:
		_sockets.erase(socket)
		if socket.stream != null:
			socket.stream.socket_closed(socket)
