class_name MatchSim
extends RefCounted
## The match engine. Pure logic, fixed step (C.TICK), seeded RNG: the same
## setup + the same inputs give the same match. Rendering reads its state.

# Aerial kinds (SimPlayer.anim while ST_AERIAL)
enum { AER_VOLLEY, AER_HEADER, AER_BICYCLE }

var teams: Array = []          # [TeamData, TeamData]
var players: Array = []        # Array[SimPlayer], 22 entries (11 per team)
var ball := SimBall.new()
var rng := RandomNumberGenerator.new()

var phase: int = C.PH_KICKOFF
var phase_t: float = 0.0
var clock: float = 180.0       # seconds of play left (<= 0 and length <= 0 = untimed)
var length: float = 180.0
var fatigue_duration_factor: float = 1.0 # configured match seconds / a 90-minute reference match
var overtime := false
var needs_winner := false
var ended_after_goal := false
var score := [0, 0]
var kickoff_team := 0
var difficulty := [1, 1]       # 0 easy .. 3 pro, per team
var practice := false
var roleplay := false
var auto_switch := true
var fouls_on := true
var cards := {}                # player index -> yellow cards
var offside_enabled := true
var offside_candidates := {}    # player index -> position when their team last played the ball
var offside_exempt_touch_pending := false
var pending_foul := {}          # foul details held briefly while advantage is played
var sp_team := -1              # restart: team taking it
var sp_type: int = C.RESTART_FREE_KICK
var sp_spot := Vector2.ZERO
var sp_penalty := false
var sp_taker := -1
var penalty_lock := false      # during a penalty only taker and keeper move until the kick
var throw_in_pending := false  # throw-in taker must release the ball before play continues
var corner_pending := false    # corner taker may choose a short pass or charged cross
var sp_anchor := Vector2.ZERO  # original restart spot (thrower may adjust along the touchline)
var humans: Array = []         # [{id, team, player, input, switch_cd}]
var events: Array = []         # cleared every tick: [{type: String, ...}]
var tick_n: int = 0
var time_played: float = 0.0

var stats: Array = []          # per team {shots, on_target, tackles, saves, poss}
var pstats: Array = []         # per player {goals, assists, shots, tackles, saves}
var goals_log: Array = []      # [{team, scorer, assist, own, time}]

var pass_target: int = -1
var pass_from: int = -1
var pass_t: float = 0.0
var shot_id: int = 0
var touch_id: int = 0          # bumps on every touch; a keeper gets one try per touch
var shot_by: int = -1
var shot_live: bool = false
var ball_path := PackedVector3Array()
var chase_order: Array = [[], []]

# Replay ring buffer
const REPLAY_TICKS := int(C.REPLAY_SECONDS * 60.0) + 120
var replay_buf: Array = []
var replay_head: int = 0

const PATH_N := 40
const PATH_DT := 0.05
# Match-duration normalization follows the source tuning's five-to-ninety-minute range.
const FATIGUE_REFERENCE_DURATION_SECONDS := 90.0 * 60.0
const FATIGUE_MIN_DURATION_SECONDS := 5.0 * 60.0

const DIFF := [
	{"react": 0.50, "shoot": 0.35, "tackle": 0.35, "aim": 1.6, "steal": 0.6, "gk": -0.10, "onetouch": 0.1, "pace": 0.88},
	{"react": 0.33, "shoot": 0.55, "tackle": 0.8, "aim": 1.15, "steal": 0.85, "gk": 0.0, "onetouch": 0.25, "pace": 0.95},
	{"react": 0.22, "shoot": 0.75, "tackle": 1.3, "aim": 0.9, "steal": 1.05, "gk": 0.04, "onetouch": 0.4, "pace": 1.0},
	{"react": 0.14, "shoot": 0.9, "tackle": 1.9, "aim": 0.75, "steal": 1.2, "gk": 0.08, "onetouch": 0.55, "pace": 1.0},
]


# ------------------------------------------------------------------ setup

func setup(t0: TeamData, t1: TeamData, opts: Dictionary = {}) -> void:
	teams = [t0, t1]
	rng.seed = int(opts.get("seed", 12345))
	length = float(opts.get("length", 180.0))
	clock = length
	fatigue_duration_factor = 1.0
	if length > 0.0:
		fatigue_duration_factor = maxf(length, FATIGUE_MIN_DURATION_SECONDS) / FATIGUE_REFERENCE_DURATION_SECONDS
	needs_winner = bool(opts.get("needs_winner", false))
	difficulty = opts.get("difficulty", [1, 1]).duplicate()
	practice = bool(opts.get("practice", false))
	roleplay = bool(opts.get("roleplay", false))
	auto_switch = bool(opts.get("auto_switch", true))
	fouls_on = bool(opts.get("fouls", true)) and not practice
	offside_enabled = bool(opts.get("offside", true)) and not practice
	cards.clear()
	offside_candidates.clear()
	offside_exempt_touch_pending = false
	pending_foul.clear()
	penalty_lock = false
	throw_in_pending = false
	corner_pending = false
	sp_anchor = Vector2.ZERO
	sp_type = C.RESTART_FREE_KICK
	sp_taker = -1
	players.clear()
	pstats.clear()
	for t in 2:
		for s in C.PLAYERS_PER_TEAM:
			var p := SimPlayer.new()
			p.index = players.size()
			p.team = t
			p.slot = s
			p.data = teams[t].players[s]
			p.role = teams[t].role_of(s)
			if practice and t == 1 and s != 0:
				p.active = false
				p.pos = Vector2(0, 99)
			players.append(p)
			pstats.append({"goals": 0, "assists": 0, "shots": 0, "tackles": 0, "saves": 0})
	stats = []
	for t in 2:
		stats.append({"shots": 0, "on_target": 0, "tackles": 0, "saves": 0, "poss": 0, "fouls": 0, "offsides": 0, "yellow": 0, "red": 0})
	humans.clear()
	for h in opts.get("humans", []):
		humans.append({"id": int(h["id"]), "team": int(h["team"]), "player": -1, "input": InputFrame.new(), "switch_cd": 0.0})
	replay_buf.clear()
	replay_head = 0
	start_kickoff(int(opts.get("kickoff", 0)))


func attack_dir(team: int) -> float:
	return 1.0 if team == 0 else -1.0


func goal_pos(team: int) -> Vector2:
	## The goal `team` attacks.
	return Vector2(attack_dir(team) * C.HX, 0.0)


func own_goal(team: int) -> Vector2:
	return Vector2(-attack_dir(team) * C.HX, 0.0)


func ball_flat() -> Vector2:
	return Vector2(ball.pos.x, ball.pos.z)


func level(team: int) -> Dictionary:
	return DIFF[clampi(int(difficulty[team]), 0, 3)]


func team_has_human(team: int) -> bool:
	for h in humans:
		if h["team"] == team:
			return true
	return false


func human_of(id: int) -> Dictionary:
	for h in humans:
		if h["id"] == id:
			return h
	return {}


func possession_team() -> int:
	if ball.owner < 0:
		return -1
	return (players[ball.owner] as SimPlayer).team


func team_players(team: int, outfield_only: bool = false) -> Array:
	var out: Array = []
	for p in players:
		var sp := p as SimPlayer
		if sp.team == team and sp.active and (not outfield_only or not sp.is_gk()):
			out.append(sp)
	return out


func keeper(team: int) -> SimPlayer:
	return players[team * C.PLAYERS_PER_TEAM]


# ------------------------------------------------------------------ kickoff / positions

func formation_spot(p: SimPlayer, kickoff: bool) -> Vector2:
	var dirx := attack_dir(p.team)
	if p.is_gk():
		return own_goal(p.team) + Vector2(dirx * C.GK_LINE_OFFSET, 0)
	var s: Array = teams[p.team].slots()[p.slot - 1]
	var depth: float = s[1]
	var width: float = s[2]
	if kickoff:
		depth = minf(depth * 0.85, -0.1)
	return Vector2(dirx * depth * C.HX, width * C.HZ * 0.7)


func start_kickoff(team: int) -> void:
	kickoff_team = team
	offside_candidates.clear()
	offside_exempt_touch_pending = false
	pending_foul.clear()
	phase = C.PH_KICKOFF
	phase_t = C.KICKOFF_DELAY
	throw_in_pending = false
	corner_pending = false
	sp_taker = -1
	ball.reset(Vector2.ZERO)
	pass_target = -1
	pass_from = -1
	shot_live = false
	var kicker: SimPlayer = null
	var best_depth := -99.0
	for p in players:
		var sp := p as SimPlayer
		if not sp.active:
			continue
		sp.vel = Vector2.ZERO
		sp.set_state(C.ST_RUN, 0.0)
		sp.buf_action = C.ACT_NONE
		sp.charge_t = -1.0
		sp.touch_cd = 0.0
		sp.pos = formation_spot(sp, true)
		sp.facing = Vector2(attack_dir(sp.team), 0)
		if sp.team == team and not sp.is_gk():
			var d: float = teams[team].slots()[sp.slot - 1][1]
			if d > best_depth:
				best_depth = d
				kicker = sp
		if sp.team != team and sp.pos.length() < 3.5:
			sp.pos = sp.pos.normalized() * 3.5 if sp.pos.length() > 0.01 else Vector2(-attack_dir(team) * 3.5, 0)
	if kicker != null:
		kicker.pos = Vector2(-attack_dir(team) * C.DRIBBLE_OFFSET, 0)
		ball.owner = kicker.index
		ball.last_touch = kicker.index
		kicker.steal_guard = 1.0
	_assign_humans_kickoff(kicker)
	events.append({"type": "whistle"})


func _assign_humans_kickoff(kicker: SimPlayer) -> void:
	for p in players:
		(p as SimPlayer).human = -1
	for h in humans:
		h["player"] = -1
	for h in humans:
		var team: int = h["team"]
		var choice: SimPlayer = null
		if kicker != null and kicker.team == team and kicker.human < 0:
			choice = kicker
		else:
			choice = _nearest_free_outfield(team, ball_flat())
		if choice != null:
			_give_control(h, choice)


func _nearest_free_outfield(team: int, at: Vector2) -> SimPlayer:
	var best: SimPlayer = null
	var bd := INF
	for sp in team_players(team, true):
		var p := sp as SimPlayer
		if p.human >= 0:
			continue
		var d := p.pos.distance_squared_to(at)
		if d < bd:
			bd = d
			best = p
	return best


func _give_control(h: Dictionary, p: SimPlayer) -> void:
	var cur: int = h["player"]
	if cur >= 0:
		(players[cur] as SimPlayer).human = -1
	h["player"] = p.index
	p.human = h["id"]
	p.charge_t = -1.0


# ------------------------------------------------------------------ main tick

func tick(inputs: Dictionary = {}) -> void:
	events.clear()
	tick_n += 1
	var dt := C.TICK
	for h in humans:
		if inputs.has(h["id"]):
			h["input"] = inputs[h["id"]]
	match phase:
		C.PH_KICKOFF:
			phase_t -= dt
			_keep_ball_with_owner()
			if phase_t <= 0.0:
				phase = C.PH_PLAY
		C.PH_PLAY:
			_play_tick(dt)
			time_played += dt
			if not overtime and length > 0.0:
				clock -= dt
				if clock <= 0.0 and phase == C.PH_PLAY:
					clock = 0.0
					if needs_winner and score[0] == score[1]:
						overtime = true
						events.append({"type": "overtime"})
					else:
						_full_time()
		C.PH_GOAL:
			phase_t -= dt
			_goal_tick(dt)
			if phase_t <= 0.0:
				if ended_after_goal:
					_full_time()
				else:
					var conceding := 1 if goals_log.back()["team"] == 0 else 0
					start_kickoff(conceding)
		C.PH_FULLTIME:
			for p in players:
				(p as SimPlayer).vel *= 0.9
		C.PH_SETPIECE:
			phase_t -= dt
			for p in players:
				(p as SimPlayer).vel = Vector2.ZERO
			_keep_ball_with_owner()
			if phase_t <= 0.0:
				phase = C.PH_PLAY
				penalty_lock = sp_type == C.RESTART_PENALTY
				throw_in_pending = sp_type == C.RESTART_THROW_IN
				events.append({"type": "whistle", "restart": sp_type})
	if phase != C.PH_FULLTIME:
		_record()


func _full_time() -> void:
	_finish_pending_advantage()
	phase = C.PH_FULLTIME
	events.append({"type": "fulltime"})


func winner() -> int:
	if score[0] > score[1]:
		return 0
	if score[1] > score[0]:
		return 1
	return -1


func _play_tick(dt: float) -> void:
	for p in players:
		var sp := p as SimPlayer
		if not sp.active:
			continue
		sp.touch_cd = maxf(0.0, sp.touch_cd - dt)
		sp.steal_guard = maxf(0.0, sp.steal_guard - dt)
		if sp.buf_action != C.ACT_NONE:
			sp.buf_t -= dt
			if sp.buf_t <= 0.0:
				sp.buf_action = C.ACT_NONE
	pass_t -= dt
	if pass_t <= 0.0:
		pass_target = -1
	if ball.owner < 0:
		ball_path = ball.predict(PATH_N, PATH_DT)
	_compute_chase_order()
	for h in humans:
		h["switch_cd"] = maxf(0.0, h["switch_cd"] - dt)
		if penalty_lock and h["player"] != sp_taker:
			continue
		_human_control(h, dt)
		if phase != C.PH_PLAY:
			return
	for p in players:
		var sp := p as SimPlayer
		if not sp.active:
			continue
		if penalty_lock and sp.index != sp_taker and not sp.is_gk():
			sp.vel = Vector2.ZERO
			continue
		if sp.is_gk():
			_keeper_ai(sp, dt)
		elif sp.human < 0:
			TeamAI.think(self, sp, dt)
		if phase != C.PH_PLAY:
			return
	for p in players:
		var sp := p as SimPlayer
		if sp.active:
			_update_state(sp, dt)
			if phase != C.PH_PLAY:
				return
	_integrate_players(dt)
	# ball
	if ball.owner >= 0:
		_keep_ball_with_owner()
	else:
		for e in ball.step(dt, Callable(self, "_resolve_player_ball_contact")):
			if e == "out":
				events.append({"type": "out", "axis": ball.out_axis, "at": ball.out_at})
				_ball_out()
				break
			events.append({"type": e, "speed": ball.vel.length()})
	if phase != C.PH_PLAY:
		return
	if ball.in_goal != 0:
		_goal_scored(0 if ball.in_goal > 0 else 1)
		return
	_aerials()
	if phase != C.PH_PLAY:
		return
	_slides()
	if phase != C.PH_PLAY:
		return
	_keeper_saves()
	if phase != C.PH_PLAY:
		return
	_acquire()
	if phase != C.PH_PLAY:
		return
	_steals(dt)
	if phase != C.PH_PLAY:
		return
	_resolve_advantage(dt)
	if phase != C.PH_PLAY:
		return
	var pt := possession_team()
	if pt >= 0:
		stats[pt]["poss"] += 1
	_auto_switch()


func _record_offside_candidates(kicker: SimPlayer) -> void:
	if not offside_enabled or phase != C.PH_PLAY:
		return
	var team := kicker.team
	var forward := attack_dir(team)
	var defenders: Array = []
	for so in team_players(1 - team):
		var defender := so as SimPlayer
		defenders.append(defender.pos.x * forward)
	var ball_progress := ball.pos.x * forward
	# In stripped-down practice/test setups with fewer than two defenders, use the goal line.
	var defender_line := LeagueSoccerRules.second_last_defender_progress(defenders, C.HX)
	var offside_line := maxf(ball_progress, defender_line)
	for so in team_players(team):
		var attacker := so as SimPlayer
		if attacker.index == kicker.index:
			continue
		var progress := attacker.pos.x * forward
		if LeagueSoccerRules.is_offside_position(progress, ball_progress, offside_line):
			offside_candidates[attacker.index] = attacker.pos


func _register_ball_touch(p: SimPlayer) -> bool:
	## Evaluate a receiver against the last teammate's pass, then set the next offside line.
	var has_offside_candidate := offside_enabled and phase == C.PH_PLAY and offside_candidates.has(p.index)
	var offside_spot: Vector2 = offside_candidates.get(p.index, p.pos)
	offside_candidates.clear()
	ball.last_touch = p.index
	if has_offside_candidate:
		if not pending_foul.is_empty():
			_recall_pending_foul()
			return true
		stats[p.team]["offsides"] += 1
		events.append({"type": "offside", "by": p.index, "team": 1 - p.team, "spot": offside_spot})
		events.append({"type": "whistle"})
		start_restart(1 - p.team, offside_spot, C.RESTART_FREE_KICK)
		return true
	if offside_exempt_touch_pending:
		offside_exempt_touch_pending = false
		return false
	_record_offside_candidates(p)
	return false


func _ball_out() -> void:
	## Convert a boundary crossing into the correct football restart.
	var last_team := -1
	if ball.last_touch >= 0 and ball.last_touch < players.size():
		last_team = (players[ball.last_touch] as SimPlayer).team
	var restart_team := 0
	var restart_type := C.RESTART_THROW_IN
	var spot := Vector2.ZERO
	if ball.out_axis == "touchline":
		restart_team = 1 - last_team if last_team >= 0 else 0
		spot = Vector2(clampf(ball.out_at.x, -C.HX + 0.8, C.HX - 0.8), ball.out_side * (C.HZ - 0.15))
	elif ball.out_axis == "goal_line":
		var defending := 0 if ball.out_side < 0.0 else 1
		var attacking := 1 - defending
		if last_team == defending:
			restart_team = attacking
			restart_type = C.RESTART_CORNER
			spot = Vector2(ball.out_side * (C.HX - 0.7), signf(ball.out_at.y) * (C.HZ - 0.7))
		else:
			restart_team = defending
			restart_type = C.RESTART_GOAL_KICK
			spot = Vector2(own_goal(defending).x + attack_dir(defending) * (C.GOAL_AREA_DEPTH * 0.5), 0.0)
	if not pending_foul.is_empty():
		if restart_team == int(pending_foul["team"]):
			_finish_pending_advantage()
		else:
			_recall_pending_foul()
			return
	start_restart(restart_team, spot, restart_type)


var presser := [-1, -1]          # per team: the one player who goes for the ball
var cover := [-1, -1]            # per team: the one player who covers behind the presser


func _compute_chase_order() -> void:
	for t in 2:
		var arr: Array = []
		for sp in team_players(t, true):
			var p := sp as SimPlayer
			if p.state == C.ST_DOWN or p.state == C.ST_RECOVER:
				arr.append([99.0 + p.pos.distance_to(ball_flat()), p.index])
			else:
				arr.append([intercept_time(p), p.index])
		arr.sort_custom(func(a, b): return a[0] < b[0])
		var order: Array = []
		var times := {}
		for a in arr:
			order.append(a[1])
			times[a[1]] = a[0]
		chase_order[t] = order
		_pick_presser(t, order, times)


func _pick_presser(t: int, order: Array, times: Dictionary) -> void:
	## Select one primary presser. A nearby second player may support on a loose ball.
	## A human-controlled player close to the best team-mate becomes the primary presser,
	## and a sticky choice prevents players from swapping roles every tick.
	if order.is_empty():
		presser[t] = -1
		cover[t] = -1
		return
	var best: int = order[0]
	for h in humans:
		if h["team"] == t and h["player"] >= 0 and times.has(h["player"]):
			if float(times[h["player"]]) <= float(times[best]) + 0.6:
				best = h["player"]
	var cur: int = presser[t]
	if cur >= 0 and times.has(cur) and cur != best and (players[best] as SimPlayer).human < 0:
		if float(times[cur]) <= float(times[best]) + 0.35 and (players[cur] as SimPlayer).can_act():
			best = cur
	presser[t] = best
	# cover: the next quickest defender or midfielder, if he is reasonably near
	cover[t] = -1
	for idx in order:
		if idx == best:
			continue
		var q := players[idx] as SimPlayer
		if q.role != "FWD" and q.human < 0:
			cover[t] = idx
			break


func chase_rank(p: SimPlayer) -> int:
	return chase_order[p.team].find(p.index)


func _control_radius(p: SimPlayer) -> float:
	return C.CONTROL_DIST + (C.HUMAN_CONTROL_ASSIST if p.human >= 0 else 0.0)


func intercept_time(p: SimPlayer) -> float:
	if ball.owner >= 0:
		return p.pos.distance_to(ball_flat()) / p.max_speed()
	var sp := p.max_speed()
	var top := _reach_y(p)
	var control := _control_radius(p)
	for k in ball_path.size():
		var t := (k + 1) * PATH_DT
		var bp := ball_path[k]
		if bp.y > top:
			continue
		if Vector2(bp.x, bp.z).distance_to(p.pos) <= sp * t + control:
			return t
	return PATH_N * PATH_DT + p.pos.distance_to(ball_flat()) / sp


func _reach_y(p: SimPlayer) -> float:
	## Highest ball a player plans to meet: the receiver of a lob goes where it drops to
	## his chest, everyone else also counts balls he could head.
	return C.CHEST_MAX_Y - 0.1 if p.index == pass_target else 2.0


func intercept_point(p: SimPlayer) -> Vector2:
	if ball.owner >= 0:
		# go for the ball in front of the carrier, not his back
		var o := players[ball.owner] as SimPlayer
		return ball_flat() + o.vel * 0.3
	var sp := p.max_speed()
	var top := _reach_y(p)
	for k in ball_path.size():
		var t := (k + 1) * PATH_DT
		var bp := ball_path[k]
		if bp.y > top:
			continue
		var f := Vector2(bp.x, bp.z)
		if f.distance_to(p.pos) <= sp * t + _control_radius(p):
			return f
	if ball_path.size() > 0:
		var last := ball_path[ball_path.size() - 1]
		return Vector2(last.x, last.z)
	return ball_flat()


# ------------------------------------------------------------------ humans

func _shot_height_mode(inp: InputFrame) -> int:
	if inp.lob_held:
		return 1
	if inp.pass_held:
		return -1
	return 0


func _assisted_human_move(p: SimPlayer, move: Vector2) -> Vector2:
	## A small chase magnet corrects a near-ball run without overriding an opposite stick.
	if ball.owner >= 0:
		return move
	var to_ball := intercept_point(p) - p.pos
	var distance := to_ball.length()
	if distance < 0.05 or distance > C.HUMAN_CHASE_ASSIST_DIST:
		return move
	var chase := to_ball / distance
	if move.length() < 0.12:
		return chase * 0.7 if distance <= C.HUMAN_CHASE_AUTO_DIST else Vector2.ZERO
	var input_dir := move.normalized()
	var alignment := input_dir.dot(chase)
	if alignment < -0.15:
		return move
	var strength := clampf((C.HUMAN_CHASE_ASSIST_DIST - distance) / C.HUMAN_CHASE_ASSIST_DIST, 0.0, 1.0) * 0.45
	strength *= 1.0 - maxf(alignment, 0.0) * 0.35
	return input_dir.lerp(chase, strength).normalized() * move.length()


func _human_control(h: Dictionary, dt: float) -> void:
	var idx: int = h["player"]
	if idx < 0:
		return
	var p := players[idx] as SimPlayer
	var inp: InputFrame = h["input"]
	if not p.can_act() or p.state == C.ST_HOLD:
		p.charge_t = -1.0
		return
	var has_ball := ball.owner == p.index
	var mv := inp.move.limit_length(1.0)
	if throw_in_pending and has_ball and p.index == sp_taker:
		p.vel = Vector2.ZERO
		var along_line := clampf(mv.x, -1.0, 1.0)
		sp_spot.x = clampf(sp_spot.x + along_line * 2.0 * dt, maxf(-C.HX + 1.0, sp_anchor.x - 2.0), minf(C.HX - 1.0, sp_anchor.x + 2.0))
		p.pos = Vector2(sp_spot.x, signf(sp_spot.y) * (C.HZ - C.PLAYER_R))
		if inp.pass_pressed or inp.lob_pressed:
			take_throw_in(p, inp.lob_pressed, mv)
		return
	if corner_pending and has_ball and p.index == sp_taker:
		p.steer(Vector2.ZERO, dt)
		if p.charge_t >= 0.0:
			if inp.lob_held:
				p.charge_t += dt
			if not inp.lob_held or p.charge_t >= C.SETPIECE_CHARGE_TIME:
				var power := minf(p.charge_t / C.SETPIECE_CHARGE_TIME, 1.0)
				take_corner(p, true, mv, power)
				p.charge_t = -1.0
			return
		if inp.pass_pressed:
			take_corner(p, false, mv)
		elif inp.lob_pressed:
			p.charge_t = 0.0
		return
	var movement := _assisted_human_move(p, mv) if not has_ball and ball.owner < 0 else mv
	var mul := C.CARRY_SPEED_MUL if has_ball else 1.0
	p.steer(movement * p.max_speed() * mul, dt)
	var dir := mv.normalized() if mv.length() > 0.2 else p.facing
	if has_ball:
		if inp.shoot_pressed and p.charge_t < 0.0:
			p.charge_t = 0.0
			p.charge_height = _shot_height_mode(inp)
		if p.charge_t >= 0.0 and ball.owner == p.index:
			if inp.lob_held:
				p.charge_height = 1
			elif inp.pass_held:
				p.charge_height = -1
			p.charge_t += dt
			if not inp.shoot_held or p.charge_t >= C.SHOT_CHARGE_TIME:
				shoot(p, mv, minf(p.charge_t / C.SHOT_CHARGE_TIME, 1.0), 999.0, false, p.charge_height)
				p.charge_t = -1.0
			return
		if inp.pass_pressed:
			var t := choose_pass_target(p, dir)
			if t >= 0:
				pass_to(p, players[t])
			else:
				kick(p, C.v3(dir * 18.0, 0.3), "pass")
		elif inp.lob_pressed:
			var lt := choose_pass_target(p, dir, true)
			if lt >= 0:
				lob_to(p, (players[lt] as SimPlayer).pos + (players[lt] as SimPlayer).vel * 0.6, lt)
			else:
				lob_to(p, p.pos + dir * 28.0, -1)
		elif inp.aerial_pressed:
			flick_up(p, dir)
		return
	p.charge_t = -1.0
	var bf := ball_flat()
	var near := p.pos.distance_to(bf)
	var loose := ball.owner < 0
	var airborne := loose and ball.pos.y > C.AERIAL_MIN_Y
	var to_me := p.pos - bf
	var incoming := loose and (pass_target == p.index or (near < 7.0 and Vector2(ball.vel.x, ball.vel.z).dot(to_me) > 0.0))
	var opp_has := ball.owner >= 0 and (players[ball.owner] as SimPlayer).team != p.team
	if inp.aerial_pressed or ((inp.shoot_pressed or inp.lob_pressed) and airborne and near < 4.0):
		if airborne and near < 5.0:
			p.buffer(C.ACT_AERIAL, dir)
		else:
			_start_aerial_anim(p, dir)
	elif inp.shoot_pressed:
		if incoming and not opp_has:
			p.buffer(C.ACT_SHOOT, mv)
			p.buf_height = _shot_height_mode(inp)
		elif not (ball.owner >= 0 and not opp_has):
			start_slide(p, dir)
	elif inp.pass_pressed:
		if incoming:
			p.buffer(C.ACT_PASS, dir)
		elif not roleplay:
			_switch_to_nearest(h)
	elif inp.lob_pressed:
		if incoming:
			p.buffer(C.ACT_LOB, dir)
	if inp.switch_pressed and not roleplay:
		_switch_to_nearest(h)


func _switch_to_nearest(h: Dictionary) -> void:
	var team: int = h["team"]
	var best: SimPlayer = null
	var bd := INF
	var bf := ball_flat()
	for sp in team_players(team, true):
		var p := sp as SimPlayer
		if p.human >= 0 and p.index != h["player"]:
			continue
		if p.index == h["player"]:
			continue
		var d := intercept_time(p)
		if d < bd:
			bd = d
			best = p
	if best != null:
		_give_control(h, best)
		h["switch_cd"] = 0.4
		events.append({"type": "switch", "human": h["id"]})


func _auto_switch() -> void:
	if roleplay:
		return
	for h in humans:
		var idx: int = h["player"]
		if idx < 0:
			continue
		var p := players[idx] as SimPlayer
		var team: int = h["team"]
		# control follows the ball when a team-mate receives it
		if ball.owner >= 0 and ball.owner != idx:
			var o := players[ball.owner] as SimPlayer
			if o.team == team and o.human < 0 and not o.is_gk():
				_give_control(h, o)
				continue
		if not auto_switch or h["switch_cd"] > 0.0:
			continue
		# defending: hand control to whoever is clearly first to the ball
		if possession_team() != team and ball.owner != idx:
			var first: int = chase_order[team][0] if chase_order[team].size() > 0 else -1
			if first >= 0 and first != idx:
				var f := players[first] as SimPlayer
				if f.human < 0 and intercept_time(f) + 0.6 < intercept_time(p):
					_give_control(h, f)
					h["switch_cd"] = 0.9


# ------------------------------------------------------------------ actions

func take_throw_in(p: SimPlayer, high: bool = false, hint: Vector2 = Vector2.ZERO) -> void:
	## PASS chooses a close option; LOB aims for a more distant receiver.
	if not throw_in_pending or p.index != sp_taker or ball.owner != p.index:
		return
	var inward := Vector2(0.0, -signf(sp_spot.y))
	var dir := hint.normalized() if hint.length() > 0.2 else p.facing
	if dir.dot(inward) < -0.2:
		dir = (dir + inward * 1.5).normalized()
	var receiver := choose_pass_target(p, dir, high)
	var at: Vector2
	if receiver >= 0:
		var q := players[receiver] as SimPlayer
		var lead := p.pos.distance_to(q.pos) / (13.0 if high else 16.0)
		at = q.pos + q.vel * lead * 0.6
	else:
		var fallback_dir := (dir + inward).normalized()
		at = sp_spot + fallback_dir * (24.0 if high else 9.0) + Vector2(attack_dir(p.team) * (5.0 if high else 0.0), 0.0)
	at.x = clampf(at.x, -C.HX + 1.0, C.HX - 1.0)
	at.y = clampf(at.y, -C.HZ + 1.0, C.HZ - 1.0)
	if _register_ball_touch(p):
		return
	var launch := sp_spot + inward * 0.45
	launch.x = clampf(launch.x, -C.HX + 0.5, C.HX - 0.5)
	launch.y = clampf(launch.y, -C.HZ + 0.5, C.HZ - 0.5)
	var delta := at - launch
	var dist := maxf(delta.length(), 1.0)
	var flight := clampf(dist / (14.0 if high else 16.0), 0.75, 1.35)
	var speed := dist / flight
	var vy := (0.7 - 1.8 + 0.5 * C.GRAVITY * flight * flight) / flight
	vy = clampf(vy, 2.4, 7.5)
	ball.owner = -1
	ball.pos = Vector3(launch.x, 1.8, launch.y)
	ball.vel = Vector3(delta.x / dist * speed, vy, delta.y / dist * speed)
	ball.last_touch = p.index
	ball.out_of_play = false
	touch_id += 1
	p.touch_cd = C.TOUCH_COOLDOWN
	p.set_state(C.ST_KICK, 0.3)
	p.buf_action = C.ACT_NONE
	throw_in_pending = false
	penalty_lock = false
	pass_target = receiver
	pass_from = -1
	pass_t = flight + 1.0
	shot_live = false
	events.append({"type": "kick", "kind": "throw_in_long" if high else "throw_in_short", "power": ball.vel.length(), "by": p.index})
	events.append({"type": "throw_in_taken", "by": p.index})


func take_corner(p: SimPlayer, high: bool = true, hint: Vector2 = Vector2.ZERO, power01: float = 0.65) -> void:
	## A short corner is a ground pass; a charged LOB delivers an aimed cross into the box.
	if not corner_pending or sp_type != C.RESTART_CORNER or p.index != sp_taker or ball.owner != p.index:
		return
	if not high:
		var receiver := choose_pass_target(p, hint, false) if hint.length() > 0.2 else choose_pass_target(p, Vector2.ZERO, false)
		if receiver < 0:
			receiver = choose_pass_target(p, Vector2.ZERO, false)
		corner_pending = false
		if receiver >= 0:
			pass_to(p, players[receiver])
		else:
			var inward := Vector2(-attack_dir(p.team), -signf(sp_spot.y)).normalized()
			kick(p, C.v3(inward * 11.0, 0.35), "corner_short")
			events.append({"type": "corner_short", "by": p.index})
		return
	var dirx := attack_dir(p.team)
	var goal := goal_pos(p.team)
	var target := Vector2(goal.x - dirx * 7.5, signf(sp_spot.y) * (C.GOAL_HW + 1.3))
	if hint.length() > 0.2:
		var aimed := sp_spot + hint.normalized() * 32.0
		var x_a := goal.x - dirx * (C.BOX_DEPTH - 0.5)
		var x_b := goal.x - dirx * 3.0
		target.x = clampf(aimed.x, minf(x_a, x_b), maxf(x_a, x_b))
		target.y = clampf(aimed.y, -C.BOX_HW + 1.0, C.BOX_HW - 1.0)
	var launch := sp_spot + Vector2(-dirx, -signf(sp_spot.y)).normalized() * 0.4
	var delta := target - launch
	var dist := maxf(delta.length(), 1.0)
	var power := clampf(power01, 0.0, 1.0)
	var planned_speed := lerpf(17.0, 25.0, power)
	var flight := clampf(dist / planned_speed, 0.9, 1.8)
	var horizontal_speed := dist / flight * (1.0 + C.BALL_AIR_DRAG * flight * 0.5)
	var target_height := 1.45 + power * 0.25
	var vy := (target_height - ball.pos.y + 0.5 * C.GRAVITY * flight * flight) / flight
	var sigma := lerpf(7.0, 2.0, C.stat01(p.data.stat("pas")))
	var shot_dir := _noise_dir(delta.normalized(), sigma)
	var receiver := _nearest_corner_receiver(p, target)
	corner_pending = false
	kick(p, Vector3(shot_dir.x * horizontal_speed, vy, shot_dir.y * horizontal_speed), "corner_cross")
	pass_target = receiver
	pass_from = p.index
	pass_t = flight + 1.5
	events.append({"type": "corner_cross", "by": p.index, "target": target, "power": power})


func _nearest_corner_receiver(taker: SimPlayer, target: Vector2) -> int:
	var best := -1
	var best_score := INF
	for so in team_players(taker.team, true):
		var p := so as SimPlayer
		if p.index == taker.index or p.state == C.ST_DOWN or p.state == C.ST_RECOVER:
			continue
		var score := p.pos.distance_to(target)
		var goal := goal_pos(taker.team)
		if absf(p.pos.x - goal.x) < C.BOX_DEPTH and absf(p.pos.y) < C.BOX_HW:
			score -= 5.0
		if score < best_score:
			best_score = score
			best = p.index
	return best


var _instant_kick := false     # first-time actions skip the wind-up


func kick(p: SimPlayer, v: Vector3, kind: String) -> void:
	## A kick from the feet has a short wind-up: the ball stays at the foot until the
	## kicking leg reaches it, so the animation and the ball leaving agree.
	if ball.owner == p.index and p.state == C.ST_RUN and kind != "flick" and not _instant_kick:
		p.set_state(C.ST_KICK, C.KICK_WINDUP + 0.22)
		p.kick_t = C.KICK_WINDUP
		p.pending_v = v
		p.pending_kind = kind
		p.buf_action = C.ACT_NONE
		if kind != "shot":
			shot_live = false
		events.append({"type": "windup", "kind": kind, "by": p.index})
		return
	_release_kick(p, v, kind)


func _release_kick(p: SimPlayer, v: Vector3, kind: String) -> void:
	ball.owner = -1
	if not _instant_kick and _register_ball_touch(p):
		return
	if v.length() > C.BALL_MAX_SPEED:
		v = v.normalized() * C.BALL_MAX_SPEED
	ball.vel = v
	ball.pos.y = maxf(ball.pos.y, C.BALL_R)
	ball.last_touch = p.index
	touch_id += 1
	penalty_lock = false
	throw_in_pending = false
	p.touch_cd = C.TOUCH_COOLDOWN
	p.buf_action = C.ACT_NONE
	p.kick_t = 0.0
	if p.state == C.ST_RUN or p.state == C.ST_HOLD:
		p.set_state(C.ST_KICK, 0.22)
	if kind != "shot":
		shot_live = false
	events.append({"type": "kick", "kind": kind, "power": v.length(), "by": p.index})


func _noise_dir(d: Vector2, sigma_deg: float) -> Vector2:
	return d.rotated(deg_to_rad(rng.randfn(0.0, sigma_deg)))


func shoot(p: SimPlayer, hint: Vector2, power01: float, aim_z: float = 999.0, first_time: bool = false, height_mode: int = 0) -> void:
	## Horizontal aim follows the stick to a point inside the goal; automatic aim chooses
	## the side away from the keeper. PASS+SHOOT is driven, LOB+SHOOT adds loft.
	var g := goal_pos(p.team)
	var from := ball_flat()
	if aim_z > 100.0:
		var aimed := hint.normalized() if hint.length() > 0.3 else Vector2.ZERO
		var forward := aimed.x * attack_dir(p.team)
		if absf(aimed.y) > 0.2:
			if forward > 0.15:
				aim_z = from.y + aimed.y / forward * absf(g.x - from.x)
			else:
				aim_z = from.y + signf(aimed.y) * (C.GOAL_HW - 0.45)
		else:
			var gk := keeper(1 - p.team)
			var side := -signf(gk.pos.y - from.y * 0.3)
			if side == 0.0:
				side = 1.0 if rng.randf() < 0.5 else -1.0
			aim_z = side * C.GOAL_HW * 0.7
	aim_z = clampf(aim_z, -C.GOAL_HW + 0.4, C.GOAL_HW - 0.4)
	var target := Vector2(g.x, aim_z)
	var d := target - from
	var dist := maxf(d.length(), 0.1)
	var s01 := C.stat01(p.data.stat("sht"))
	var power := clampf(power01, 0.0, 1.0)
	var speed := lerpf(C.SHOT_MIN, C.SHOT_MAX, s01 * 0.55 + power * 0.45)
	var sigma := lerpf(7.0, 2.0, s01) * (1.0 + dist / 30.0)
	if p.human < 0:
		sigma *= level(p.team)["aim"]
	if first_time:
		sigma *= 1.15
		speed *= 1.05
	var dir := _noise_dir(d.normalized(), sigma)
	var flight := dist / speed
	var vy: float
	if height_mode < 0:
		vy = -0.35
	else:
		var target_height := 1.55 + power * 0.35 if height_mode > 0 else rng.randf_range(0.35, 1.35) + power * 0.25
		vy = (target_height - ball.pos.y + 0.5 * C.GRAVITY * flight * flight) / maxf(flight, 0.05)
		var vertical_error := lerpf(0.85, 0.22, s01) if height_mode == 0 else lerpf(0.28, 0.08, s01)
		vy += rng.randfn(0.0, vertical_error)
	kick(p, Vector3(dir.x * speed, vy, dir.y * speed), "shot")
	_register_shot(p)


func _register_shot(p: SimPlayer) -> void:
	pass_target = -1
	pass_t = 0.0
	shot_id += 1
	shot_by = p.index
	shot_live = true
	stats[p.team]["shots"] += 1
	pstats[p.index]["shots"] += 1
	if p.anim == 0 and p.state == C.ST_KICK:
		p.anim = 1


func pass_to(p: SimPlayer, q: SimPlayer, first_time: bool = false) -> void:
	var from := ball_flat()
	var lead_t := from.distance_to(q.pos) / 15.0
	var aim := q.pos + q.vel * lead_t * 0.85
	aim.x = clampf(aim.x, -C.HX + 0.6, C.HX - 0.6)
	aim.y = clampf(aim.y, -C.HZ + 0.6, C.HZ - 0.6)
	var d := aim - from
	var dist := d.length()
	var speed := clampf(C.PASS_MIN + dist * 0.75, C.PASS_MIN, C.PASS_MAX)
	var sigma := lerpf(7.0, 1.4, C.stat01(p.data.stat("pas")))
	if first_time:
		sigma *= 1.2
	var dir := _noise_dir(d.normalized(), sigma)
	kick(p, Vector3(dir.x * speed, 0.4, dir.y * speed), "pass")
	pass_target = q.index
	pass_from = p.index
	pass_t = 3.0


func lob_to(p: SimPlayer, at: Vector2, receiver: int) -> void:
	at.x = clampf(at.x, -C.HX + 1.0, C.HX - 1.0)
	at.y = clampf(at.y, -C.HZ + 1.0, C.HZ - 1.0)
	var from := ball_flat()
	var d := at - from
	var dist := maxf(d.length(), 2.0)
	var t := clampf(dist / C.LOB_SPEED_H, 0.75, 1.6)
	var vh := dist / t * (1.0 + C.BALL_AIR_DRAG * t * 0.5)
	var vy := (C.LOB_ARRIVE_Y - ball.pos.y) / t + 0.5 * C.GRAVITY * t
	var sigma := lerpf(8.0, 2.0, C.stat01(p.data.stat("pas")))
	var dir := _noise_dir(d.normalized(), sigma)
	vh *= 1.0 + rng.randfn(0.0, 0.05)
	kick(p, Vector3(dir.x * vh, vy, dir.y * vh), "lob")
	if receiver >= 0:
		pass_target = receiver
		pass_from = p.index
		pass_t = t + 1.5


func flick_up(p: SimPlayer, dir: Vector2) -> void:
	## Pops the ball up in front of the carrier: sets up a volley or a bicycle kick.
	kick(p, C.v3(dir * 1.6 + p.vel * 0.5, 5.2), "flick")
	p.touch_cd = 0.2


func start_slide(p: SimPlayer, dir: Vector2) -> void:
	p.facing = dir.normalized() if dir.length() > 0.1 else p.facing
	p.set_state(C.ST_SLIDE, C.SLIDE_TIME)
	p.slide_done = false
	p.vel = p.facing * C.SLIDE_SPEED
	events.append({"type": "slide", "by": p.index})


func _start_aerial_anim(p: SimPlayer, dir: Vector2) -> void:
	var g := goal_pos(p.team) - p.pos
	var kind := AER_VOLLEY
	if p.facing.dot(g.normalized()) < -0.2:
		kind = AER_BICYCLE
	if dir.length() > 0.1:
		p.facing = dir.normalized()
	p.set_state(C.ST_AERIAL, C.AERIAL_TIME, kind)


func choose_pass_target(p: SimPlayer, dir: Vector2, prefer_forward: bool = false) -> int:
	## Ground passes favour close, safe options. Lobs instead select a player far enough
	## away to make the loft useful, with a bonus for forward progress and an open lane.
	var best := -1
	var best_s := -INF
	var dirx := attack_dir(p.team)
	for sq in team_players(p.team):
		var q := sq as SimPlayer
		if q.index == p.index or q.state == C.ST_DOWN:
			continue
		var to := q.pos - p.pos
		var dist := to.length()
		if dist < 2.0:
			continue
		if prefer_forward:
			if dist < C.LOB_TARGET_MIN or dist > C.LOB_TARGET_MAX:
				continue
		elif dist > C.PASS_SHORT_MAX:
			continue
		var align := to.normalized().dot(dir.normalized()) if dir.length() > 0.1 else 0.0
		if q.is_gk() and align < 0.85:
			continue
		var lane := _lane_open(p.pos, q.pos, p.team)
		var progress := to.x * dirx
		var s: float
		if prefer_forward:
			s = align * 2.2 + lane * 0.5 - absf(dist - 30.0) * 0.045 + clampf(progress, -12.0, 36.0) * 0.06
		else:
			s = align * 2.0 + lane * 0.4 - absf(dist - 9.0) * 0.16 + clampf(progress, -12.0, 12.0) * 0.025
		if q.state == C.ST_DOWN or q.state == C.ST_RECOVER:
			s -= 1.0
		if q.is_gk():
			s -= 0.4
		if s > best_s:
			best_s = s
			best = q.index
	return best


func _lane_open(a: Vector2, b: Vector2, team: int) -> float:
	## Distance (capped at 4) from the closest opponent to the segment a-b.
	var m := 4.0
	for so in team_players(1 - team):
		var o := so as SimPlayer
		var q := Geometry2D.get_closest_point_to_segment(o.pos, a, b)
		m = minf(m, q.distance_to(o.pos))
	return m


func lane_open(a: Vector2, b: Vector2, team: int) -> float:
	return _lane_open(a, b, team)


# ------------------------------------------------------------------ state machine / movement

func _update_state(p: SimPlayer, dt: float) -> void:
	match p.state:
		C.ST_SLIDE:
			p.state_t -= dt
			var k := clampf(p.state_t / C.SLIDE_TIME, 0.0, 1.0)
			p.vel = p.facing * C.SLIDE_SPEED * sqrt(k)
			if p.state_t <= 0.0:
				p.set_state(C.ST_RECOVER, C.SLIDE_RECOVER)
				p.vel *= 0.2
		C.ST_RECOVER, C.ST_DOWN:
			p.state_t -= dt
			p.vel *= 0.85
			if p.state_t <= 0.0:
				p.set_state(C.ST_RUN, 0.0)
		C.ST_AERIAL:
			p.state_t -= dt
			p.vel *= 0.9
			if p.state_t <= 0.0:
				if p.anim == AER_BICYCLE:
					p.set_state(C.ST_DOWN, 0.45)
				else:
					p.set_state(C.ST_RUN, 0.0)
		C.ST_DIVE:
			p.state_t -= dt
			p.vel *= 0.93
			if p.state_t <= 0.0:
				p.set_state(C.ST_DOWN, 0.4)
		C.ST_KICK:
			p.state_t -= dt
			p.vel *= 0.92
			if p.kick_t > 0.0:
				p.kick_t -= dt
				if p.kick_t <= 0.0:
					if ball.owner == p.index:
						_release_kick(p, p.pending_v, p.pending_kind)
					else:
						p.kick_t = 0.0      # robbed during the wind-up
			if p.state_t <= 0.0:
				p.set_state(C.ST_RUN, 0.0)
		C.ST_CELEBRATE:
			p.state_t -= dt


func _integrate_players(dt: float) -> void:
	for sp in players:
		var p := sp as SimPlayer
		if not p.active:
			continue
		var before := p.pos
		p.pos += p.vel * dt
		if p.state != C.ST_SLIDE and p.state != C.ST_DIVE:
			p.update_facing(dt)
		_clamp_player(p)
		p.apply_fatigue(p.pos.distance_to(before), dt, ball.owner == p.index, fatigue_duration_factor)
	# separation
	for i in players.size():
		var a := players[i] as SimPlayer
		if not a.active:
			continue
		for j in range(i + 1, players.size()):
			var b := players[j] as SimPlayer
			if not b.active:
				continue
			var d := b.pos - a.pos
			var mind := C.PLAYER_R * 1.9
			var l2 := d.length_squared()
			if l2 < mind * mind and l2 > 0.000001:
				var l := sqrt(l2)
				var push := d / l * (mind - l) * 0.5
				a.pos -= push
				b.pos += push
	# Separation can push a player beyond a line; keep the rectangular playing area legal.
	for sp in players:
		var p := sp as SimPlayer
		if p.active:
			_clamp_player(p)


func _clamp_player(p: SimPlayer) -> void:
	var r := C.PLAYER_R
	p.pos.x = clampf(p.pos.x, -C.HX + r, C.HX - r)
	p.pos.y = clampf(p.pos.y, -C.HZ + r, C.HZ - r)


func _keep_ball_with_owner() -> void:
	if ball.owner < 0:
		return
	var p := players[ball.owner] as SimPlayer
	if p.state == C.ST_HOLD:
		var hp := p.pos + p.facing * 0.38
		ball.pos = Vector3(hp.x, 1.05, hp.y)
		ball.vel = Vector3.ZERO
		return
	if phase == C.PH_SETPIECE or (throw_in_pending and p.index == sp_taker):
		ball.pos = Vector3(sp_spot.x, 1.8 if throw_in_pending else C.BALL_R, sp_spot.y)
		ball.vel = Vector3.ZERO
		return
	var target := p.pos + p.facing * C.DRIBBLE_OFFSET
	# dribbling into the goal mouth releases the ball so it can roll in
	if absf(target.x) > C.HX - 0.25 and absf(target.y) < C.GOAL_HW - 0.2:
		ball.owner = -1
		ball.vel = Vector3(p.vel.x * 1.2 + signf(target.x) * 2.0, 0.0, p.vel.y)
		p.touch_cd = 0.3
		return
	var previous_pos := ball.pos
	ball.pos.x = lerpf(ball.pos.x, target.x, 0.55)
	ball.pos.z = lerpf(ball.pos.z, target.y, 0.55)
	ball.pos.y = C.BALL_R
	ball.vel = Vector3(p.vel.x, 0.0, p.vel.y)
	ball.spin += p.vel.length() * C.TICK / C.BALL_R
	if phase == C.PH_PLAY and ball.mark_out(previous_pos):
		ball.owner = -1
		ball.last_touch = p.index
		ball.vel = Vector3.ZERO
		events.append({"type": "out", "axis": ball.out_axis, "at": ball.out_at})
		_ball_out()


# ------------------------------------------------------------------ ball contests

func _resolve_player_ball_contact(previous_pos: Vector3) -> void:
	## Sweep each free-ball substep against outfield bodies so fast passes and shots cannot tunnel through them.
	if ball.owner >= 0:
		return
	var start := Vector2(previous_pos.x, previous_pos.z)
	var finish := ball_flat()
	var segment := finish - start
	var segment_length := segment.length()
	var direction := segment / segment_length if segment_length > 0.0001 else Vector2.ZERO
	var radius := C.PLAYER_BODY_R + C.BALL_R
	var best: SimPlayer = null
	var best_t := INF
	var best_distance := INF
	var best_contact := Vector3.ZERO
	var best_normal := Vector2.ZERO
	for so in players:
		var p := so as SimPlayer
		if not p.active or p.is_gk():
			continue
		if p.index == ball.last_touch and p.touch_cd > 0.0:
			continue
		# The targeted player gets the existing chest-control path for a descending pass.
		if p.index == pass_target and ball.vel.y < 0.0 and ball.pos.y <= C.PLAYER_CONTACT_HEIGHT + C.BALL_R and p.pos.distance_to(ball_flat()) <= C.AERIAL_REACH:
			continue
		if p.buf_action == C.ACT_AERIAL and p.can_act() and ball.pos.y >= C.AERIAL_MIN_Y and ball.pos.y <= C.AERIAL_MAX_Y and p.pos.distance_to(ball_flat()) <= C.AERIAL_REACH:
			continue
		var along := 0.0
		var center_distance := 0.0
		var closest := start
		if segment_length > 0.0001:
			along = (p.pos - start).dot(direction)
			center_distance = clampf(along, 0.0, segment_length)
			closest = start + direction * center_distance
		var perpendicular := p.pos.distance_to(closest)
		if perpendicular > radius:
			continue
		var body_height := C.PLAYER_CONTACT_HEIGHT
		if p.state == C.ST_DOWN:
			body_height = 0.55
		elif p.state == C.ST_RECOVER or p.state == C.ST_SLIDE:
			body_height = 1.0
		var closest_t := center_distance / segment_length if segment_length > 0.0001 else 0.0
		var line_closest := start + direction * along
		var line_perpendicular := p.pos.distance_to(line_closest)
		var entry_offset := sqrt(maxf(0.0, radius * radius - line_perpendicular * line_perpendicular))
		var hit_distance := clampf(along - entry_offset, 0.0, segment_length)
		var hit_t := hit_distance / segment_length if segment_length > 0.0001 else 0.0
		var contact := previous_pos.lerp(ball.pos, hit_t)
		if contact.y > body_height:
			var closest_height := lerpf(previous_pos.y, ball.pos.y, closest_t)
			if closest_height > body_height:
				continue
			hit_t = closest_t
			contact = previous_pos.lerp(ball.pos, hit_t)
		if contact.y < C.BALL_R - 0.02:
			continue
		var candidate_normal := Vector2(contact.x - p.pos.x, contact.z - p.pos.y).normalized()
		var relative_horizontal := Vector2(ball.vel.x, ball.vel.z) - p.vel
		if candidate_normal.length_squared() > 0.001 and relative_horizontal.dot(candidate_normal) > 0.05:
			continue
		var distance := contact.distance_squared_to(Vector3(p.pos.x, contact.y, p.pos.y))
		if best == null or hit_t < best_t or (is_equal_approx(hit_t, best_t) and distance < best_distance):
			best = p
			best_t = hit_t
			best_distance = distance
			best_contact = contact
			best_normal = Vector2(contact.x - p.pos.x, contact.z - p.pos.y).normalized()
	if best == null:
		return
	var normal := best_normal
	if normal.length_squared() < 0.001:
		var incoming := Vector2(ball.vel.x, ball.vel.z)
		normal = -incoming.normalized() if incoming.length_squared() > 0.001 else Vector2.RIGHT
	var control_height := C.CONTROL_MAX_Y
	if best.index == pass_target and ball.vel.y < 0.0:
		control_height = C.CHEST_MAX_Y
	var relative_speed := (Vector2(ball.vel.x, ball.vel.z) - best.vel).length()
	var trap_limit := 15.0 + best.data.stat("pas") * 0.4
	if best.state != C.ST_SLIDE and best.can_touch() and best_contact.y <= control_height and relative_speed < trap_limit:
		ball.pos = best_contact
		ball.vel = Vector3.ZERO
		return
	if best.state == C.ST_SLIDE:
		best.slide_done = true
		var slide_dir := best.facing.rotated(rng.randf_range(-0.45, 0.45))
		var slide_speed := 7.0 + best.data.stat("tkl") * 0.25
		ball.vel = Vector3(slide_dir.x * slide_speed, 1.2, slide_dir.y * slide_speed)
		events.append({"type": "tackle", "by": best.index, "slide": true})
	else:
		var horizontal := Vector2(ball.vel.x, ball.vel.z)
		var into_speed := horizontal.dot(normal)
		if into_speed < 0.0:
			horizontal -= normal * into_speed * 1.35
		horizontal *= 0.92
		if horizontal.length_squared() < 0.64:
			horizontal = normal * 1.6
		ball.vel.x = horizontal.x
		ball.vel.z = horizontal.y
		events.append({"type": "deflect", "by": best.index})
	var resolved_flat := best.pos + normal * (radius + 0.02)
	resolved_flat.x = clampf(resolved_flat.x, -C.HX, C.HX)
	resolved_flat.y = clampf(resolved_flat.y, -C.HZ, C.HZ)
	ball.pos = Vector3(resolved_flat.x, maxf(best_contact.y, C.BALL_R), resolved_flat.y)
	if ball.last_touch >= 0 and (players[ball.last_touch] as SimPlayer).team != best.team:
		pass_from = -1
	if _register_ball_touch(best):
		return
	touch_id += 1
	best.touch_cd = maxf(best.touch_cd, C.TOUCH_COOLDOWN)
	pass_target = -1
	pass_t = 0.0
	shot_live = false


func _acquire() -> void:
	if ball.owner >= 0:
		return
	var bf := ball_flat()
	var best: SimPlayer = null
	var bd := INF
	for sp in players:
		var p := sp as SimPlayer
		if not p.can_touch() or p.is_gk():
			continue
		if p.state == C.ST_SLIDE:
			continue
		var max_y := C.CONTROL_MAX_Y
		if p.index == pass_target and ball.vel.y < 0.0:
			max_y = C.CHEST_MAX_Y        # the receiver of a lob takes it on the chest
		if ball.pos.y > max_y:
			continue
		var d := p.pos.distance_to(bf)
		if d < _control_radius(p) and d < bd:
			bd = d
			best = p
	if best == null:
		return
	var p := best
	# buffered first-time action
	_instant_kick = true
	var done := _first_time(p)
	_instant_kick = false
	if done:
		return
	var rel := (Vector2(ball.vel.x, ball.vel.z) - p.vel).length()
	var limit := 15.0 + p.data.stat("pas") * 0.4
	if rel < limit:
		_gain(p)
	else:
		# too hot to trap: bounces off the player
		var n := (bf - p.pos).normalized()
		var v := Vector2(ball.vel.x, ball.vel.z)
		var vn := v.dot(n)
		if vn < 0.0:
			v -= n * vn * 1.4
		v *= 0.55
		ball.vel = Vector3(v.x, absf(ball.vel.y) * 0.3 + 1.0, v.y)
		if _register_ball_touch(p):
			return
		touch_id += 1
		p.touch_cd = 0.2
		pass_target = -1
		pass_t = 0.0
		shot_live = false
		events.append({"type": "deflect", "by": p.index})


func _first_time(p: SimPlayer) -> bool:
	## Buffered first-time action (pressed before the ball arrived). Returns true if used.
	if p.buf_action == C.ACT_SHOOT:
		if _register_ball_touch(p):
			return true
		ball.owner = p.index
		shoot(p, p.buf_dir, 0.75, 999.0, true, p.buf_height)
		return true
	if p.buf_action == C.ACT_PASS:
		var t := choose_pass_target(p, p.buf_dir)
		if t >= 0:
			if _register_ball_touch(p):
				return true
			ball.owner = p.index
			pass_to(p, players[t], true)
			return true
	if p.buf_action == C.ACT_LOB:
		if _register_ball_touch(p):
			return true
		var lt := choose_pass_target(p, p.buf_dir, true)
		ball.owner = p.index
		if lt >= 0:
			lob_to(p, (players[lt] as SimPlayer).pos, lt)
		else:
			lob_to(p, p.pos + p.buf_dir.normalized() * 28.0, -1)
		return true
	return false


func _gain(p: SimPlayer) -> bool:
	var prev := possession_team()
	var previous_touch_team := -1
	if ball.last_touch >= 0 and ball.last_touch < players.size():
		previous_touch_team = (players[ball.last_touch] as SimPlayer).team
	if _register_ball_touch(p):
		return false
	ball.owner = p.index
	if previous_touch_team >= 0 and previous_touch_team != p.team:
		pass_from = -1
	ball.last_touch = p.index
	ball.vel = Vector3.ZERO
	p.steal_guard = 0.35
	shot_live = false
	pass_target = -1
	pass_t = 0.0
	if prev != p.team:
		events.append({"type": "control", "by": p.index})
	return true


func _steals(dt: float) -> void:
	if ball.owner < 0:
		return
	var c := players[ball.owner] as SimPlayer
	if c.state == C.ST_HOLD or c.steal_guard > 0.0:
		return
	var bf := ball_flat()
	for so in players:
		var o := so as SimPlayer
		if o.team == c.team or not o.can_act() or o.is_gk() or o.touch_cd > 0.0:
			continue
		if o.pos.distance_to(bf) > C.STEAL_DIST:
			continue
		var mult: float = 1.0 if o.human >= 0 else float(level(o.team)["steal"])
		var att := float(o.data.stat("tkl")) + 5.0
		var dfn := float(c.data.stat("pas") + c.data.stat("spd")) * 0.5 + 5.0
		var rate := C.STEAL_RATE * mult * att / dfn
		if rng.randf() < 1.0 - exp(-rate * dt):
			c.touch_cd = 0.4
			if not _gain(o):
				return
			o.steal_guard = 0.5
			stats[o.team]["tackles"] += 1
			pstats[o.index]["tackles"] += 1
			events.append({"type": "tackle", "by": o.index})
			return


func _slides() -> void:
	for sp in players:
		var p := sp as SimPlayer
		if p.state != C.ST_SLIDE or p.slide_done:
			continue
		var hp := p.pos + p.facing * 0.5
		# ball
		var bf := ball_flat()
		var owner_team := possession_team()
		if ball.pos.y < 0.6 and hp.distance_to(bf) < C.SLIDE_REACH and owner_team != p.team:
			var victim: SimPlayer = null
			if ball.owner >= 0:
				victim = players[ball.owner] as SimPlayer
				var behind := (victim.pos - p.pos).dot(victim.facing) > 0.2 and p.facing.dot(victim.facing) > 0.4
				if fouls_on and behind:
					p.slide_done = true
					victim.knock_down()
					_foul(p, victim, true)
					return
				victim.knock_down()
				stats[p.team]["tackles"] += 1
				pstats[p.index]["tackles"] += 1
			p.slide_done = true
			var dir := p.facing.rotated(rng.randf_range(-0.45, 0.45))
			var spd := 7.0 + p.data.stat("tkl") * 0.25
			ball.owner = -1
			ball.vel = Vector3(dir.x * spd, 1.2, dir.y * spd)
			if _register_ball_touch(p):
				return
			touch_id += 1
			pass_target = -1
			pass_t = 0.0
			shot_live = false
			events.append({"type": "tackle", "by": p.index, "slide": true})
			continue
		# bodies: taking the man without the ball
		for so in players:
			var o := so as SimPlayer
			if o.team == p.team or not o.active or o.state == C.ST_DOWN:
				continue
			if o.pos.distance_to(hp) < 0.75:
				o.knock_down()
				p.slide_done = true
				events.append({"type": "trip", "by": p.index})
				if fouls_on:
					var behind := (o.pos - p.pos).dot(o.facing) > 0.2 and p.facing.dot(o.facing) > 0.4
					_foul(p, o, behind)
					return
				if ball.owner == o.index:
					ball.owner = -1
					ball.vel = C.v3(p.facing * 4.0, 1.0)
				break


# ------------------------------------------------------------------ fouls and set pieces

func _foul(offender: SimPlayer, victim: SimPlayer, from_behind: bool) -> void:
	if not pending_foul.is_empty():
		_recall_pending_foul()
		return
	var team := victim.team
	var spot := ball_flat() if ball.owner == victim.index else victim.pos
	stats[offender.team]["fouls"] += 1
	var card := ""
	if from_behind and rng.randf() < 0.65:
		card = "yellow"
		# denying a clear run on goal: nobody but the keeper between victim and goal
		var g := goal_pos(team)
		if ball.owner == victim.index and victim.pos.distance_to(g) < 16.0:
			var covered := false
			for so in team_players(offender.team, true):
				var d := so as SimPlayer
				if d.index != offender.index and absf(d.pos.x - g.x) < absf(victim.pos.x - g.x):
					covered = true
			if not covered:
				card = "red"
	var og := own_goal(offender.team)
	var penalty := absf(spot.x - og.x) < C.BOX_DEPTH and absf(spot.y) < C.BOX_HW
	var second_yellow := card == "yellow" and int(cards.get(offender.index, 0)) >= 1
	var can_play_advantage := ball.owner == victim.index and not penalty and card != "red" and not second_yellow
	if can_play_advantage:
		pending_foul = {
			"offender": offender.index,
			"victim": victim.index,
			"team": team,
			"spot": spot,
			"card": card,
			"penalty": penalty,
			"started": time_played,
		}
		events.append({"type": "advantage", "by": offender.index, "victim": victim.index})
		return
	_apply_foul({
		"offender": offender.index,
		"victim": victim.index,
		"team": team,
		"spot": spot,
		"card": card,
		"penalty": penalty,
	})


func _issue_foul_card(offender: SimPlayer, card: String) -> String:
	var final_card := card
	if final_card == "yellow":
		var yellow_count := int(cards.get(offender.index, 0)) + 1
		cards[offender.index] = yellow_count
		stats[offender.team]["yellow"] += 1
		if yellow_count >= 2:
			final_card = "second_yellow"
	if final_card == "red" or final_card == "second_yellow":
		stats[offender.team]["red"] += 1
		_send_off(offender)
	return final_card


func _apply_foul(details: Dictionary) -> void:
	var offender := players[int(details["offender"])] as SimPlayer
	var victim := players[int(details["victim"])] as SimPlayer
	var card := _issue_foul_card(offender, str(details["card"]))
	var team := int(details["team"])
	var spot: Vector2 = details["spot"]
	var penalty := bool(details["penalty"])
	events.append({"type": "foul", "by": offender.index, "victim": victim.index, "card": card, "penalty": penalty})
	start_setpiece(team, spot, penalty)


func _resolve_advantage(dt: float) -> void:
	if pending_foul.is_empty():
		return
	var team := int(pending_foul["team"])
	var elapsed := maxf(0.0, time_played + dt - float(pending_foul["started"]))
	var current_team := possession_team()
	if current_team < 0 and ball.last_touch >= 0 and ball.last_touch < players.size():
		current_team = (players[ball.last_touch] as SimPlayer).team
	var decision := LeagueSoccerRules.evaluate_advantage(elapsed, current_team != team)
	match decision:
		LeagueSoccerRules.AdvantageDecision.RECALL_FOUL:
			_recall_pending_foul()
		LeagueSoccerRules.AdvantageDecision.PLAYED_OUT:
			_finish_pending_advantage()


func _recall_pending_foul() -> void:
	if pending_foul.is_empty():
		return
	var details := pending_foul.duplicate(true)
	pending_foul.clear()
	_apply_foul(details)


func _finish_pending_advantage() -> void:
	if pending_foul.is_empty():
		return
	var details := pending_foul.duplicate(true)
	pending_foul.clear()
	var offender := players[int(details["offender"])] as SimPlayer
	var card := _issue_foul_card(offender, str(details["card"]))
	if card != "":
		events.append({"type": "card", "by": offender.index, "card": card})
	events.append({"type": "advantage_played", "team": int(details["team"])})


func _send_off(p: SimPlayer) -> void:
	p.active = false
	p.pos = Vector2(p.pos.x, C.HZ + 6.0)
	p.vel = Vector2.ZERO
	if ball.owner == p.index:
		ball.owner = -1
	for h in humans:
		if h["player"] == p.index:
			p.human = -1
			h["player"] = -1
			var q := _nearest_free_outfield(h["team"], ball_flat())
			if q != null:
				_give_control(h, q)


func start_setpiece(team: int, spot: Vector2, penalty: bool) -> void:
	start_restart(team, spot, C.RESTART_PENALTY if penalty else C.RESTART_FREE_KICK)


func start_restart(team: int, spot: Vector2, restart: int) -> void:
	phase = C.PH_SETPIECE
	phase_t = C.SETPIECE_DELAY + (0.6 if restart == C.RESTART_PENALTY else 0.0)
	offside_candidates.clear()
	offside_exempt_touch_pending = LeagueSoccerRules.is_offside_exempt_restart(restart)
	pending_foul.clear()
	sp_team = team
	sp_type = restart
	sp_penalty = restart == C.RESTART_PENALTY
	sp_spot = spot
	sp_anchor = spot
	penalty_lock = false
	throw_in_pending = false
	corner_pending = restart == C.RESTART_CORNER
	pass_target = -1
	pass_from = -1
	shot_live = false
	var dirx := attack_dir(team)
	if restart == C.RESTART_PENALTY:
		spot = Vector2(dirx * (C.HX - C.PENALTY_SPOT), 0.0)
	elif restart == C.RESTART_CORNER:
		var sx := signf(spot.x) if spot.x != 0.0 else dirx
		var sz := signf(spot.y) if spot.y != 0.0 else 1.0
		spot = Vector2(sx * (C.HX - C.CORNER_R * 0.7), sz * (C.HZ - C.CORNER_R * 0.7))
	elif restart == C.RESTART_THROW_IN:
		spot.x = clampf(spot.x, -C.HX + 0.8, C.HX - 0.8)
		spot.y = signf(spot.y if spot.y != 0.0 else 1.0) * (C.HZ - 0.15)
	else:
		spot.x = clampf(spot.x, -C.HX + 1.0, C.HX - 1.0)
		spot.y = clampf(spot.y, -C.HZ + 1.0, C.HZ - 1.0)
	sp_spot = spot
	sp_anchor = spot
	ball.reset(spot)
	var to_goal := (goal_pos(team) - spot).normalized()
	var taker := _nearest_free_outfield_any(team, spot)
	sp_taker = taker.index if taker else -1
	var short_corner_option := -1
	if restart == C.RESTART_CORNER:
		var option_distance := INF
		for so in team_players(team, true):
			var q := so as SimPlayer
			if q.state == C.ST_DOWN or (taker != null and q.index == taker.index):
				continue
			var d := q.pos.distance_to(spot)
			if d < option_distance:
				option_distance = d
				short_corner_option = q.index
	var box_x := dirx * (C.HX - C.BOX_DEPTH - 1.0)
	var opponent_distance := C.THROW_IN_DISTANCE if restart == C.RESTART_THROW_IN else C.WALL_DIST
	for so in players:
		var p := so as SimPlayer
		if not p.active:
			continue
		p.vel = Vector2.ZERO
		p.buf_action = C.ACT_NONE
		p.charge_t = -1.0
		if p.state != C.ST_DOWN:
			p.set_state(C.ST_RUN, 0.0)
		if p == taker:
			if restart == C.RESTART_THROW_IN:
				p.pos = Vector2(spot.x, signf(spot.y) * (C.HZ - C.PLAYER_R))
				p.facing = Vector2(0.0, -signf(spot.y))
			else:
				p.pos = spot - to_goal * C.DRIBBLE_OFFSET
				p.facing = to_goal
			_clamp_player(p)
			p.steal_guard = 1.2
			p.think_t = 0.0 if restart == C.RESTART_THROW_IN else 0.5
			p.set_state(C.ST_RUN, 0.0)
			continue
		if restart == C.RESTART_CORNER and p.team == team and not p.is_gk():
			if p.index == short_corner_option:
				p.pos = spot + Vector2(-dirx * 6.0, -signf(spot.y) * 5.0)
			else:
				var formation_slot: Array = teams[team].slots()[p.slot - 1]
				var runner_depth := 14.0
				if p.role == "FWD":
					runner_depth = 6.0 + float(p.slot % 3) * 1.5
				elif p.role == "MID":
					runner_depth = 10.0 + float(p.slot % 3) * 1.5
				var runner_width := clampf(float(formation_slot[2]) * 17.0, -C.BOX_HW + 1.0, C.BOX_HW - 1.0)
				p.pos = Vector2(goal_pos(team).x - dirx * runner_depth, runner_width)
			p.facing = (goal_pos(team) - p.pos).normalized()
			_clamp_player(p)
			continue
		if sp_penalty:
			if p.is_gk() and p.team != team:
				p.pos = own_goal(p.team) + Vector2(attack_dir(p.team) * 0.3, 0)
				p.facing = Vector2(attack_dir(p.team), 0)
				continue
			if absf(p.pos.x) > absf(box_x) and signf(p.pos.x) == signf(dirx) and absf(p.pos.y) < C.BOX_HW + 0.5:
				p.pos.x = box_x
				_clamp_player(p)
		elif p.team != team and p.pos.distance_to(spot) < opponent_distance:
			var away := p.pos - spot
			if away.length() < 0.1:
				away = -to_goal
			p.pos = spot + away.normalized() * opponent_distance
			_clamp_player(p)
	if taker:
		ball.owner = taker.index
		ball.last_touch = taker.index
		for h in humans:
			if h["team"] == team and h["player"] != taker.index:
				_give_control(h, taker)
				break
	events.append({"type": "setpiece", "team": team, "penalty": sp_penalty, "restart": restart, "spot": spot})


func _nearest_free_outfield_any(team: int, at: Vector2) -> SimPlayer:
	var best: SimPlayer = null
	var bd := INF
	for sp in team_players(team, true):
		var p := sp as SimPlayer
		if p.state == C.ST_DOWN:
			continue
		var d := p.pos.distance_squared_to(at)
		if d < bd:
			bd = d
			best = p
	if best == null:
		var all := team_players(team, true)
		if not all.is_empty():
			best = all[0]
	return best


func _aerials() -> void:
	if ball.owner >= 0:
		return
	var bf := ball_flat()
	for sp in players:
		var p := sp as SimPlayer
		if p.buf_action != C.ACT_AERIAL or not p.can_act() or p.touch_cd > 0.0:
			continue
		if ball.pos.y < C.AERIAL_MIN_Y or ball.pos.y > C.AERIAL_MAX_Y:
			continue
		if p.pos.distance_to(bf) > C.AERIAL_REACH:
			continue
		var g := goal_pos(p.team)
		var to_goal := (g - p.pos).normalized()
		var kind := AER_VOLLEY
		if ball.pos.y >= C.HEADER_MIN_Y and p.facing.dot(to_goal) > -0.3:
			kind = AER_HEADER
		elif p.facing.dot(to_goal) < 0.15:
			kind = AER_BICYCLE
		var s01 := C.stat01(p.data.stat("sht"))
		var speed: float
		var vy: float
		var aim_z := clampf(p.buf_dir.y, -1.0, 1.0) * (C.GOAL_HW - 0.4) if absf(p.buf_dir.y) > 0.3 else rng.randf_range(-1.0, 1.0) * (C.GOAL_HW - 0.6)
		var d := Vector2(g.x, aim_z) - bf
		var sigma := lerpf(16.0, 6.0, s01) * (1.0 + d.length() / 30.0)
		if p.human < 0:
			sigma *= level(p.team)["aim"]
		match kind:
			AER_HEADER:
				speed = lerpf(13.0, 19.0, s01)
				vy = rng.randf_range(-3.0, 1.5)
			AER_BICYCLE:
				speed = lerpf(18.0, 26.0, s01)
				vy = rng.randf_range(-1.0, 3.5)
				sigma *= 1.25
			_:
				speed = lerpf(19.0, 28.0, s01)
				vy = rng.randf_range(-0.5, 3.5)
		var is_shot := d.length() < 30.0
		if not is_shot:
			# far from goal: an aerial is a clearance up the pitch
			sigma = 30.0
			speed = rng.randf_range(13.0, 19.0)
			vy = rng.randf_range(4.0, 7.0)
		var dir := _noise_dir(d.normalized(), sigma)
		p.facing = to_goal if kind != AER_BICYCLE else -to_goal
		kick(p, Vector3(dir.x * speed, vy, dir.y * speed), "aerial")
		if phase != C.PH_PLAY:
			return
		p.set_state(C.ST_AERIAL, C.AERIAL_TIME, kind)
		if is_shot:
			_register_shot(p)
		events.append({"type": "aerial", "kind": kind, "by": p.index})
		return


# ------------------------------------------------------------------ keeper

func _shot_threat(gk: SimPlayer) -> Dictionary:
	if ball.owner >= 0:
		return {}
	var gx := own_goal(gk.team).x
	var vx := ball.vel.x
	if vx * signf(gx) <= 2.0:
		return {}
	var t := (gx - ball.pos.x) / vx
	if t < 0.0 or t > 1.6:
		return {}
	var z := ball.pos.z + ball.vel.z * t
	var y := ball.pos.y + ball.vel.y * t - 0.5 * C.GRAVITY * t * t
	if absf(z) > C.GOAL_HW + 0.8 or y > C.GOAL_H + 0.6:
		return {}
	return {"t": t, "z": z, "y": maxf(y, 0.0)}


func _keeper_ai(p: SimPlayer, dt: float) -> void:
	var dirx := attack_dir(p.team)
	var g := own_goal(p.team)
	if p.state == C.ST_HOLD:
		p.vel *= 0.8
		p.gk_hold_t -= dt
		p.facing = Vector2(dirx, 0)
		if p.gk_hold_t <= 0.0:
			p.set_state(C.ST_RUN, 0.0)
			var t := choose_pass_target(p, Vector2(dirx, 0))
			if t < 0:
				t = choose_pass_target(p, Vector2.ZERO)
			if t >= 0:
				var q := players[t] as SimPlayer
				if q.pos.distance_to(p.pos) > 26.0:
					lob_to(p, q.pos, t)
				else:
					pass_to(p, q)
			else:
				lob_to(p, p.pos + Vector2(dirx * 30.0, rng.randf_range(-8, 8)), -1)
		return
	if not p.can_act():
		return
	var lvl := level(p.team)
	var bf := ball_flat()
	var home := g + Vector2(dirx * C.GK_LINE_OFFSET, 0)
	var target := home
	var mul := 1.0
	var threat := _shot_threat(p)
	if not threat.is_empty():
		# the keeper reads the shot with an error: more for hard shots and weaker keepers
		if p.gk_read_touch != touch_id:
			p.gk_read_touch = touch_id
			var k01 := C.stat01(p.data.stat("kep"))
			var sp := ball.vel.length()
			var lvl_gk: float = float(lvl.get("gk", 0.0)) if p.human < 0 else 0.0
			var on_body := absf(threat["z"] - p.pos.y) < 0.45
			p.gk_read_err = (0.25 if on_body else 1.0) * rng.randfn(0.0, lerpf(1.6, 0.55, k01) * clampf(sp / 22.0, 0.5, 1.4) * (1.0 - lvl_gk))
		target = Vector2(home.x, clampf(threat["z"] + p.gk_read_err, -C.GOAL_HW + 0.25, C.GOAL_HW - 0.25))
		mul = 1.35
		var gap := target.distance_to(p.pos)
		if gap > 0.5 and threat["t"] < 0.55 and p.gk_tried_shot != touch_id:
			var side := 1 if (target - p.pos).y > 0 else -1
			p.set_state(C.ST_DIVE, C.GK_DIVE_TIME, side)
			p.vel = (target - p.pos).normalized() * minf(gap / maxf(threat["t"], 0.15), 9.0)
			p.facing = Vector2(dirx, 0)
			return
	else:
		var in_box := absf(bf.x - g.x) < C.BOX_DEPTH and absf(bf.y) < C.BOX_HW
		var owner_opp := ball.owner >= 0 and (players[ball.owner] as SimPlayer).team != p.team
		if ball.owner < 0 and in_box and ball.ground_speed() < 10.0 and ball.pos.y < 2.2:
			target = intercept_point(p)
			mul = 1.2
		elif owner_opp and in_box and bf.distance_to(g) < 7.0:
			target = home.lerp(bf, 0.55)
		else:
			var to := bf - g
			var off := clampf(to.length() * 0.1, C.GK_LINE_OFFSET, 2.3)
			target = g + to.normalized() * off
			target.y = clampf(target.y, -C.GOAL_HW + 0.2, C.GOAL_HW - 0.2)
		# stay in the box
		target.x = g.x + dirx * clampf((target.x - g.x) * dirx, C.PLAYER_R, C.BOX_DEPTH - 0.5)
		target.y = clampf(target.y, -C.BOX_HW + 0.5, C.BOX_HW - 0.5)
	var to_t := target - p.pos
	var desired := to_t * 6.0
	p.steer(desired, dt, mul * float(lvl["pace"]) if p.human < 0 else mul)
	var look := bf - p.pos
	if look.length() > 0.1 and p.vel.length() < 1.5:
		p.facing = p.facing.lerp(look.normalized(), 0.2).normalized()


func _keeper_saves() -> void:
	## One probabilistic attempt per ball touch. Even a shot through the keeper's body
	## can beat him; keeper skill, speed, height and reach still influence the odds.
	if ball.owner >= 0:
		return
	for t in 2:
		var p := keeper(t)
		if not p.active or not (p.state == C.ST_RUN or p.state == C.ST_DIVE):
			continue
		if p.touch_cd > 0.0:
			continue
		var bf := ball_flat()
		var d := bf.distance_to(p.pos)
		var diving := p.state == C.ST_DIVE
		var reach := C.GK_REACH + (C.GK_DIVE_REACH * 0.7 if diving else 0.0)
		var max_y := 2.55 if diving else 2.45
		if d > reach or ball.pos.y > max_y:
			continue
		var g := own_goal(t)
		if absf(p.pos.x - g.x) > C.BOX_DEPTH + 0.5:
			continue
		if p.gk_tried_shot == touch_id:
			continue
		p.gk_tried_shot = touch_id
		var speed := ball.vel.length()
		var k01 := C.stat01(p.data.stat("kep"))
		var toward_goal := ball.vel.x * signf(g.x) > 2.0
		var easy_ball := speed < 9.0 or (not toward_goal and speed < 16.0)
		# closest approach of the ball to the keeper over the next 0.15 s
		var v2 := Vector2(ball.vel.x, ball.vel.z)
		var ahead := bf + v2 * 0.15
		var closest := Geometry2D.get_closest_point_to_segment(p.pos, bf, ahead).distance_to(p.pos)
		var body := 0.5 if not diving else 0.75
		var chance: float
		if easy_ball:
			chance = 0.72 + k01 * 0.16
		elif closest < body and ball.pos.y < 2.0:
			chance = 0.70 + k01 * 0.15 - maxf(0.0, speed - 18.0) * 0.012
			if diving:
				chance += 0.05
		else:
			var edge := clampf((closest - body) / maxf(reach - body, 0.1), 0.0, 1.0)
			chance = 0.66 + k01 * 0.25 - (speed - 20.0) * 0.025 - edge * 0.6
		if p.human < 0:
			chance += float(level(t)["gk"])
		chance = clampf(chance, 0.05, 0.92)
		if rng.randf() < chance:
			var on_target := shot_live and shot_by >= 0 and (players[shot_by] as SimPlayer).team != t
			if on_target:
				stats[t]["saves"] += 1
				pstats[p.index]["saves"] += 1
				stats[1 - t]["on_target"] += 1
			var catch_limit := 10.0 + p.data.stat("kep") * 0.3
			var catch_chance := 0.55 + k01 * 0.3
			var catch_reach := 0.8 if not diving else 0.95
			if speed < catch_limit and closest < catch_reach and rng.randf() < catch_chance:
				_catch(p)
				events.append({"type": "save", "by": p.index, "catch": true})
			else:
				# parry: away from goal and to the side the ball came from
				var dirx := attack_dir(t)
				var side := signf(bf.y - p.pos.y) if absf(bf.y - p.pos.y) > 0.05 else (1.0 if rng.randf() < 0.5 else -1.0)
				var out := Vector3(dirx * speed * rng.randf_range(0.25, 0.45), rng.randf_range(2.5, 6.0), side * rng.randf_range(3.0, 8.0))
				ball.vel = out
				ball.pos = Vector3(p.pos.x + dirx * 0.45, ball.pos.y, ball.pos.z)
				if _register_ball_touch(p):
					return
				touch_id += 1
				p.touch_cd = 0.4
				pass_target = -1
				pass_t = 0.0
				shot_live = false
				events.append({"type": "save", "by": p.index, "catch": false})
		else:
			# Beaten: the dive is late, so the ball may pass the keeper's body.
			p.vel *= 0.35
			p.touch_cd = 0.35
			events.append({"type": "miss_save", "by": p.index})


func _catch(p: SimPlayer) -> void:
	if _register_ball_touch(p):
		return
	ball.owner = p.index
	ball.last_touch = p.index
	ball.vel = Vector3.ZERO
	pass_target = -1
	pass_from = -1
	shot_live = false
	p.set_state(C.ST_HOLD, 0.0)
	p.gk_hold_t = C.GK_HOLD_TIME
	events.append({"type": "catch", "by": p.index})


# ------------------------------------------------------------------ goals

func _goal_scored(team: int) -> void:
	if not pending_foul.is_empty():
		if int(pending_foul["team"]) == team:
			_finish_pending_advantage()
		else:
			_recall_pending_foul()
			return
	score[team] += 1
	var scorer := ball.last_touch
	var own := scorer >= 0 and (players[scorer] as SimPlayer).team != team
	var assist := -1
	if not own and pass_from >= 0 and pass_from != scorer and (players[pass_from] as SimPlayer).team == team:
		assist = pass_from
	if scorer >= 0 and not own:
		pstats[scorer]["goals"] += 1
		if shot_live:
			stats[team]["on_target"] += 1
	if assist >= 0:
		pstats[assist]["assists"] += 1
	goals_log.append({"team": team, "scorer": scorer, "assist": assist, "own": own, "time": time_played})
	phase = C.PH_GOAL
	phase_t = C.GOAL_PAUSE
	ended_after_goal = overtime or (length > 0.0 and clock <= 0.0)
	events.append({"type": "goal", "team": team, "scorer": scorer, "own": own})
	# celebration
	for sp in players:
		var p := sp as SimPlayer
		p.buf_action = C.ACT_NONE
		p.charge_t = -1.0
		if p.state != C.ST_DOWN:
			p.set_state(C.ST_RUN, 0.0)
	if scorer >= 0 and not own:
		var s := players[scorer] as SimPlayer
		s.set_state(C.ST_CELEBRATE, C.GOAL_PAUSE, rng.randi_range(0, 2))


func set_celebration(kind: int) -> void:
	if goals_log.is_empty():
		return
	var sc: int = goals_log.back()["scorer"]
	if sc >= 0 and (players[sc] as SimPlayer).state == C.ST_CELEBRATE:
		(players[sc] as SimPlayer).anim = clampi(kind, 0, 2)


func _goal_tick(dt: float) -> void:
	ball.step(dt)
	var last: Dictionary = goals_log.back()
	var scorer: int = last["scorer"]
	var team: int = last["team"]
	var spot := Vector2.ZERO
	if scorer >= 0:
		spot = (players[scorer] as SimPlayer).pos
	for sp in players:
		var p := sp as SimPlayer
		if not p.active:
			continue
		match p.state:
			C.ST_CELEBRATE:
				var away := Vector2(attack_dir(p.team) * 0.4, signf(p.pos.y) if p.pos.y != 0.0 else 1.0).normalized()
				p.steer(away * p.max_speed() * 0.8, dt)
				p.state_t -= dt
			C.ST_RUN:
				if p.team == team and not p.is_gk() and scorer >= 0:
					var to := spot - p.pos
					p.steer(to.normalized() * p.max_speed() * 0.8 if to.length() > 1.6 else Vector2.ZERO, dt)
				else:
					p.steer(Vector2.ZERO, dt)
			_:
				_update_state(p, dt)
		p.pos += p.vel * dt
		p.update_facing(dt)
		_clamp_player(p)


# ------------------------------------------------------------------ replay

func _record() -> void:
	var snap := PackedFloat32Array()
	snap.resize(5 + players.size() * 7)
	snap[0] = ball.pos.x
	snap[1] = ball.pos.y
	snap[2] = ball.pos.z
	snap[3] = ball.spin
	snap[4] = float(phase)
	var i := 5
	for sp in players:
		var p := sp as SimPlayer
		snap[i] = p.pos.x
		snap[i + 1] = p.pos.y
		snap[i + 2] = p.facing.angle()
		snap[i + 3] = float(p.state)
		snap[i + 4] = float(p.anim)
		snap[i + 5] = p.vel.length()
		snap[i + 6] = p.state_t
		i += 7
	if replay_buf.size() < REPLAY_TICKS:
		replay_buf.append(snap)
	else:
		replay_buf[replay_head] = snap
		replay_head = (replay_head + 1) % REPLAY_TICKS


func replay_frames(seconds_before_now: float) -> Array:
	## Chronological snapshots covering the last `seconds_before_now` seconds.
	var out: Array = []
	var n := replay_buf.size()
	var want := mini(n, int(seconds_before_now * 60.0))
	var start := (replay_head - want + n) % n if n == REPLAY_TICKS else n - want
	for k in want:
		out.append(replay_buf[(start + k) % n])
	return out
