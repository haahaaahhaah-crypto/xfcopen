class_name SimBall
extends RefCounted
## Ball physics: gravity, drag, rolling friction, goals, frame and nets.
## The pitch is open: crossing a touchline or goal line stops play for a restart.

var pos := Vector3(0, C.BALL_R, 0)
var vel := Vector3.ZERO
var owner: int = -1          # index of the player in possession, -1 = loose
var last_touch: int = -1
var in_goal: int = 0         # 0 = no, +1 = ball inside the +x goal, -1 = inside the -x goal
var spin: float = 0.0        # visual only
var in_box := false          # entered a goal through the mouth (only then can be a goal)
var out_of_play := false
var out_axis := ""           # "touchline" or "goal_line"
var out_side := 0.0          # crossed toward + or - x/z
var out_at := Vector2.ZERO   # crossing point projected onto the painted boundary


func reset(at: Vector2) -> void:
	pos = Vector3(at.x, C.BALL_R, at.y)
	vel = Vector3.ZERO
	owner = -1
	last_touch = -1
	in_goal = 0
	in_box = false
	out_of_play = false
	out_axis = ""
	out_side = 0.0
	out_at = Vector2.ZERO
	spin = 0.0


func on_ground() -> bool:
	return pos.y <= C.BALL_R + 0.02 and absf(vel.y) < 0.6


func ground_speed() -> float:
	return Vector2(vel.x, vel.z).length()


## Advances the ball by dt. Returns collision event names, or "out" once it leaves play.
## Fast balls are integrated in sub-steps so they cannot tunnel through a post or bar.
const MAX_STEP := 0.1


func step(dt: float, collision_callback: Callable = Callable()) -> Array:
	var ev: Array = []
	if owner >= 0 or out_of_play:
		return ev
	var sp := vel.length()
	if sp > C.BALL_MAX_SPEED:
		vel = vel / sp * C.BALL_MAX_SPEED
		sp = C.BALL_MAX_SPEED
	var n := maxi(1, ceili(sp * dt / MAX_STEP))
	var h := dt / n
	for i in n:
		_sub_step(h, ev, collision_callback)
		if in_goal != 0 or out_of_play or owner >= 0:
			break
	return ev


func _sub_step(dt: float, ev: Array, collision_callback: Callable = Callable()) -> void:
	var previous_pos := pos
	vel.y -= C.GRAVITY * dt
	vel *= 1.0 - C.BALL_AIR_DRAG * dt
	pos += vel * dt
	# floor
	if pos.y < C.BALL_R:
		pos.y = C.BALL_R
		if vel.y < -1.5:
			vel.y = -vel.y * C.BALL_FLOOR_REST
			vel.x *= 0.92
			vel.z *= 0.92
			if not ev.has("bounce"):
				ev.append("bounce")
		else:
			vel.y = 0.0
	if pos.y <= C.BALL_R + 0.001 and vel.y == 0.0:
		var hv := Vector2(vel.x, vel.z)
		var s := hv.length()
		if s > 0.0:
			var ns := maxf(0.0, s - C.BALL_ROLL_DECEL * dt)
			hv = hv / s * ns
			vel.x = hv.x
			vel.z = hv.y
	if collision_callback.is_valid():
		collision_callback.call(previous_pos)
		if owner >= 0:
			return
	spin += ground_speed() * dt / C.BALL_R
	_collide_arena(ev, previous_pos)


func _reflect(n: Vector3, rest: float) -> void:
	var vn := vel.dot(n)
	if vn < 0.0:
		vel -= n * vn * (1.0 + rest)
		# tangential damping
		vel *= 0.96


func _collide_arena(ev: Array, previous_pos: Vector3) -> void:
	var r := C.BALL_R
	var ax := absf(pos.x)
	var sx := signf(pos.x) if pos.x != 0.0 else 1.0
	# --- goal frame and nets ---
	var mouth := absf(pos.z) < C.GOAL_HW - r and pos.y < C.GOAL_H - r
	if ax < C.HX - r:
		in_box = false
	elif mouth:
		in_box = true
	if ax > C.HX - r and in_box:
		# inside or entering the goal box
		if ax > C.HX + C.GOAL_DEPTH - r:
			pos.x = sx * (C.HX + C.GOAL_DEPTH - r)
			_reflect(Vector3(-sx, 0, 0), C.BALL_NET_REST)
			ev.append("net")
		# sloping back net: from the roof edge (NET_TOP_DEPTH, GOAL_H) down to (GOAL_DEPTH, 0)
		var run := C.GOAL_DEPTH - C.NET_TOP_DEPTH
		var a := absf(pos.x) - C.HX - C.NET_TOP_DEPTH
		if a > -r:
			var n2 := Vector2(C.GOAL_H, run).normalized()
			var dist := (a * C.GOAL_H + pos.y * run - C.GOAL_H * run) / Vector2(C.GOAL_H, run).length()
			if dist > -r:
				var push := dist + r
				pos.x -= sx * n2.x * push
				pos.y -= n2.y * push
				_reflect(Vector3(-sx * n2.x, -n2.y, 0), C.BALL_NET_REST)
				pos.y = maxf(pos.y, r)
				ev.append("net")
		if ax > C.HX:
			if absf(pos.z) > C.GOAL_HW - r:
				var sz := signf(pos.z)
				pos.z = sz * (C.GOAL_HW - r)
				_reflect(Vector3(0, 0, -sz), C.BALL_NET_REST)
				ev.append("net")
			if pos.y > C.GOAL_H - r:
				pos.y = C.GOAL_H - r
				_reflect(Vector3(0, -1, 0), C.BALL_NET_REST)
				ev.append("net")
		if absf(pos.x) > C.HX + r:
			in_goal = int(sx)
	# posts (vertical cylinders at the mouth edges)
	if pos.y < C.GOAL_H + C.POST_R * 2.0 + r:
		for pz: float in [-C.GOAL_POST_CENTER_Z, C.GOAL_POST_CENTER_Z]:
			var d := Vector2(pos.x - sx * C.HX, pos.z - pz)
			var mind := r + C.POST_R
			if d.length_squared() < mind * mind and d.length_squared() > 0.000001:
				var dl := d.length()
				var n2 := d / dl
				pos.x = sx * C.HX + n2.x * mind
				pos.z = pz + n2.y * mind
				_reflect(Vector3(n2.x, 0, n2.y), C.BALL_WALL_REST)
				ev.append("post")
	# crossbar (horizontal cylinder along z)
	if absf(pos.z) < C.GOAL_HW + C.POST_R * 2.0 + r:
		var d2 := Vector2(pos.x - sx * C.HX, pos.y - C.GOAL_BAR_Y)
		var mind2 := r + C.POST_R
		if d2.length_squared() < mind2 * mind2 and d2.length_squared() > 0.000001:
			var dl2 := d2.length()
			var n3 := d2 / dl2
			pos.x = sx * C.HX + n3.x * mind2
			pos.y = C.GOAL_BAR_Y + n3.y * mind2
			_reflect(Vector3(n3.x, n3.y, 0), C.BALL_WALL_REST)
			ev.append("post")
	if in_goal == 0:
		_mark_out(previous_pos, ev)


func mark_out(previous_pos: Vector3) -> bool:
	## Checks a ball moved by its owner against the same whole-ball boundary rule.
	var ev: Array = []
	return _mark_out(previous_pos, ev)


func _mark_out(previous_pos: Vector3, ev: Array) -> bool:
	## The whole ball must cross a line before it is out; choose whichever boundary it reaches first.
	var tx := INF
	var tz := INF
	var sx := signf(pos.x)
	var sz := signf(pos.z)
	var x_limit := sx * (C.HX + C.BALL_R)
	var z_limit := sz * (C.HZ + C.BALL_R)
	if absf(pos.x) > C.HX + C.BALL_R:
		if absf(previous_pos.x) > C.HX + C.BALL_R:
			tx = 0.0
		elif absf(pos.x - previous_pos.x) > 0.000001:
			tx = clampf((x_limit - previous_pos.x) / (pos.x - previous_pos.x), 0.0, 1.0)
	if absf(pos.z) > C.HZ + C.BALL_R:
		if absf(previous_pos.z) > C.HZ + C.BALL_R:
			tz = 0.0
		elif absf(pos.z - previous_pos.z) > 0.000001:
			tz = clampf((z_limit - previous_pos.z) / (pos.z - previous_pos.z), 0.0, 1.0)
	if tx == INF and tz == INF:
		return false
	var crossing_t := 0.0
	if tx < tz:
		out_axis = "goal_line"
		out_side = sx
		crossing_t = tx
	else:
		out_axis = "touchline"
		out_side = sz
		crossing_t = tz
	var crossing := previous_pos.lerp(pos, crossing_t)
	if out_axis == "goal_line":
		out_at = Vector2(out_side * C.HX, clampf(crossing.z, -C.HZ, C.HZ))
	else:
		out_at = Vector2(clampf(crossing.x, -C.HX, C.HX), out_side * C.HZ)
	out_of_play = true
	ev.append("out")
	return true


## Predicted ground-plane positions for the next n samples (ignores goals and out lines).
func predict(n: int, dt: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	var p := pos
	var v := vel
	for i in n:
		v.y -= C.GRAVITY * dt
		v *= 1.0 - C.BALL_AIR_DRAG * dt
		p += v * dt
		if p.y < C.BALL_R:
			p.y = C.BALL_R
			if v.y < -1.5:
				v.y = -v.y * C.BALL_FLOOR_REST
			else:
				v.y = 0.0
		if p.y <= C.BALL_R + 0.001 and v.y == 0.0:
			var h := Vector2(v.x, v.z)
			var s := h.length()
			if s > 0.0:
				var ns := maxf(0.0, s - C.BALL_ROLL_DECEL * dt)
				h = h / s * ns
				v.x = h.x
				v.z = h.y
		# Clamp predicted points to the field so chasers do not follow the ball beyond a line.
		p.x = clampf(p.x, -C.HX + 0.3, C.HX - 0.3)
		p.z = clampf(p.z, -C.HZ + 0.3, C.HZ - 0.3)
		out.append(p)
	return out
