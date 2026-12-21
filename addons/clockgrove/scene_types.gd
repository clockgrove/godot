class_name ClockgroveTypes
extends RefCounted
## Typed views of the scene fields a game simulates and renders: an entity's physical properties,
## the environment, a movement and a positioned cue, as the scene protocol's "Snapshot",
## "Entities", "Movements" and "Transient cue" sections state them.
##
## Positions are in metres, in the frame's own axis order (x, y, z; z is 0 in a 2-D frame), as the
## "Frames and poses" section states: a coordinate [code]c[/code] with [code]fractionalDigits[/code]
## [code]d[/code] is [code]c × 10^-d[/code] of the frame's unit. No axis is reoriented and no
## [code]parentTransform[/code] is applied.


## An entity's physical properties, present only when the world has physics. Projected poses stay
## authoritative; a game may simulate motion locally with these.
class Physics:
	extends RefCounted
	var movable := false
	var breakable := false
	var mass_grams := 0
	## Trimmed, 1 to 512 UTF-16 code units.
	var material := ""
	## [code]box[/code], [code]sphere[/code] or [code]capsule[/code].
	var shape := ""
	## Surface friction, 0 to 2.
	var friction := 0.0
	## Restitution (bounce), 0 to 1.
	var restitution := 0.0

	## Whether [param other] holds the same values.
	func equals(other: Physics) -> bool:
		return (
			other != null
			and movable == other.movable
			and breakable == other.breakable
			and mass_grams == other.mass_grams
			and material == other.material
			and shape == other.shape
			and friction == other.friction
			and restitution == other.restitution
		)

	## The surface a game assigns to a body's [code]physics_material_override[/code]. Godot's
	## [code]bounce[/code] is the protocol's restitution.
	func physics_material() -> PhysicsMaterial:
		var surface := PhysicsMaterial.new()
		surface.friction = friction
		surface.bounce = restitution
		return surface


## The weather, and the environment when the world's pack has one. (Godot's own Environment class
## takes that name.)
class Weather:
	extends RefCounted
	## Rain, in basis points (0 to 10000).
	var rain_intensity := 0
	## The environment's phase, light band and temperature band; empty when there is no environment.
	var phase := ""
	var light_band := ""
	var temperature_band := ""
	## The day's length and the time of day in milliseconds; 0 when there is no environment.
	var day_length_ms := 0
	var time_of_day_ms := 0
	## Whether the world has an environment (a day cycle).
	var has_cycle := false

	## The time of day as a fraction of the day, from 0 up to 1; 0 when there is no environment.
	func day_fraction() -> float:
		if day_length_ms <= 0:
			return 0.0
		return float(time_of_day_ms) / float(day_length_ms)

	## Whether [param other] holds the same values.
	func equals(other: Weather) -> bool:
		return (
			other != null
			and rain_intensity == other.rain_intensity
			and phase == other.phase
			and light_band == other.light_band
			and temperature_band == other.temperature_band
			and day_length_ms == other.day_length_ms
			and time_of_day_ms == other.time_of_day_ms
			and has_cycle == other.has_cycle
		)


## An entity's movement: its route from start to finish, its destination and its speed, in the
## mover's pose frame.
class Movement:
	extends RefCounted
	var object_id := ""
	## [code]active[/code], [code]completed[/code] or [code]interrupted[/code].
	var status := ""
	## Simulated milliseconds, decimal strings; [member ended_at] is empty while active.
	var started_at := ""
	var ended_at := ""
	## The mover's pose frame.
	var frame_id := ""
	## The waypoints from start to finish, in metres; the last is the destination.
	var waypoints := PackedVector3Array()
	## In metres.
	var destination := Vector3.ZERO
	## Fixed-point coordinate units per second, as on the wire.
	var units_per_second := ""
	## Metres per second.
	var speed := 0.0

	## Whether [param other] holds the same values.
	func equals(other: Movement) -> bool:
		return (
			other != null
			and object_id == other.object_id
			and status == other.status
			and started_at == other.started_at
			and ended_at == other.ended_at
			and frame_id == other.frame_id
			and waypoints == other.waypoints
			and destination == other.destination
			and units_per_second == other.units_per_second
			and speed == other.speed
		)


## A transient cue and, when it carries a pose in a projected frame, its position.
class Cue:
	extends RefCounted
	## [code]footstep[/code], [code]splash[/code], [code]sound[/code]...
	var kind := ""
	var object_id := ""
	## The event that caused the cue; empty when absent.
	var source_event_id := ""
	## Whether [member position] holds the cue's position: it carries a pose whose frame and
	## version are in the committed scene.
	var has_position := false
	## The pose as on the wire; empty and 0 when the cue carries none.
	var frame_id := ""
	var frame_version := 0
	var coordinates := PackedStringArray()
	## In metres.
	var position := Vector3.ZERO
	## The cue as it was received.
	var data: Dictionary = {}

	## Whether [param other] holds the same values.
	func equals(other: Cue) -> bool:
		return (
			other != null
			and data == other.data
			and has_position == other.has_position
			and position == other.position
		)


## Converts a pose's or a point's [param coordinates] (signed decimal strings) in
## [param frame] to metres. Answers zero when [param frame] is empty.
static func to_position(coordinates: Array, frame: Dictionary) -> Vector3:
	var position := Vector3.ZERO
	if frame.is_empty():
		return position
	var steps := _steps_per_metre(frame)
	for axis in mini(coordinates.size(), 3):
		position[axis] = str(coordinates[axis]).to_float() / steps
	return position


## The pose of [param position] (metres) in [param frame]: [code]{frameId, frameVersion,
## coordinates}[/code], one canonical decimal string per dimension, each rounded to the nearest
## coordinate. A game builds the settled pose of a body it moved with it.
static func to_pose(position: Vector3, frame: Dictionary) -> Dictionary:
	var steps := _steps_per_metre(frame)
	var coordinates: Array[String] = []
	for axis in int(frame.dimensions):
		coordinates.append(str(int(round(position[axis] * steps))))
	return {
		"frameId": frame.frameId,
		"frameVersion": int(frame.version),
		"coordinates": coordinates,
	}


## An entity's [code]physics[/code].
static func physics_from(value: Dictionary) -> Physics:
	var physics := Physics.new()
	physics.movable = value.movable
	physics.breakable = value.breakable
	physics.mass_grams = int(value.mass)
	physics.material = value.material
	physics.shape = value.shape
	physics.friction = float(value.friction)
	physics.restitution = float(value.restitution)
	return physics


## The projection's [code]weather[/code], with its environment when it has one.
static func environment_from(weather: Dictionary) -> Weather:
	var environment := Weather.new()
	environment.rain_intensity = int(weather.rainIntensity)
	if weather.has("environment"):
		var cycle: Dictionary = weather.environment
		environment.phase = cycle.phase
		environment.light_band = cycle.lightBand
		environment.temperature_band = cycle.temperatureBand
		environment.day_length_ms = String(cycle.dayLengthMs).to_int()
		environment.time_of_day_ms = String(cycle.timeOfDayMs).to_int()
		environment.has_cycle = true
	return environment


## A movement, its points in [param frame], the mover's pose frame. Positions and speed are zero
## when [param frame] is empty.
static func movement_from(value: Dictionary, frame: Dictionary) -> Movement:
	var movement := Movement.new()
	movement.object_id = value.objectId
	movement.status = value.status
	movement.started_at = value.startedAt
	movement.ended_at = value.get("endedAt", "")
	movement.frame_id = frame.get("frameId", "")
	for point: Array in value.waypoints:
		movement.waypoints.append(to_position(point, frame))
	movement.destination = to_position(value.destination, frame)
	movement.units_per_second = value.unitsPerSecond
	if not frame.is_empty():
		movement.speed = String(value.unitsPerSecond).to_float() / _steps_per_metre(frame)
	return movement


## A cue, positioned in [param frame], the committed frame its pose names (empty when none).
static func cue_from(value: Dictionary, frame: Dictionary) -> Cue:
	var cue := Cue.new()
	cue.kind = value.kind
	cue.object_id = value.objectId
	cue.source_event_id = value.get("sourceEventId", "")
	cue.data = value
	if not value.has("pose"):
		return cue
	var pose: Dictionary = value.pose
	cue.frame_id = pose.frameId
	cue.frame_version = int(pose.frameVersion)
	cue.coordinates = PackedStringArray(pose.coordinates)
	cue.has_position = (
		not frame.is_empty()
		and frame.frameId == pose.frameId
		and int(frame.version) == cue.frame_version
	)
	if cue.has_position:
		cue.position = to_position(pose.coordinates, frame)
	return cue


# Fixed-point coordinate steps per metre: 10^fractionalDigits of the frame's unit.
static func _steps_per_metre(frame: Dictionary) -> float:
	var digits := int(frame.unit.fractionalDigits)
	match frame.unit.name:
		"centimetre", "centimeter":
			digits += 2
		"millimetre", "millimeter":
			digits += 3
	return pow(10.0, digits)
