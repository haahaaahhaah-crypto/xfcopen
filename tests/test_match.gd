extends RefCounted
## Match engine: physics, rules, invariants, determinism, balance.

var runner


func _sim(seed: int, opts: Dictionary = {}) -> MatchSim:
	var pair := TeamFactory.quick_pair(seed)
	var sim := MatchSim.new()
	var o := {"seed": seed, "length": 180.0}
	o.merge(opts, true)
	sim.setup(pair[0], pair[1], o)
	return sim


func _invariants(sim: MatchSim) -> String:
	var b := sim.ball.pos
	if is_nan(b.x) or is_nan(b.y) or is_nan(b.z):
		return "ball NaN"
	if absf(b.z) > C.HZ + C.BALL_R + 0.01 or absf(b.x) > C.HX + C.GOAL_DEPTH + 0.01 or b.y < C.BALL_R - 0.01:
		return "ball left the arena: %s" % b
	if absf(b.x) > C.HX + C.BALL_R + 0.01 and (absf(b.z) > C.GOAL_HW + 0.01 or b.y > C.GOAL_H + 0.01):
		return "ball outside the goal mouth beyond the goal line: %s" % b
	for sp in sim.players:
		var p := sp as SimPlayer
		if not p.active:
			continue
		if is_nan(p.pos.x) or absf(p.pos.x) > C.HX or absf(p.pos.y) > C.HZ:
			return "player %d off pitch %s" % [p.index, p.pos]
	return ""


func test_standard_pitch_and_goal_dimensions() -> void:
	runner.check(is_equal_approx(C.HX * 2.0, 120.0), "pitch length should be 120 m")
	runner.check(is_equal_approx(C.HZ * 2.0, 82.0), "pitch width should be 82 m")
	runner.check(is_equal_approx(C.GOAL_HW * 2.0, 7.32), "clear goal opening should be 7.32 m")
	runner.check(is_equal_approx(C.GOAL_H, 2.44), "clear goal height should be 2.44 m")
	runner.check(is_equal_approx(C.GOAL_POST_CENTER_Z - C.POST_R, C.GOAL_HW), "post faces should preserve the clear goal width")
	runner.check(is_equal_approx(C.GOAL_BAR_Y - C.POST_R, C.GOAL_H), "bar underside should preserve the clear goal height")
	runner.check(C.PLAYERS_PER_TEAM == 11 and C.OUTFIELD_PER_TEAM == 10, "eleven players per team")
	runner.check(is_equal_approx(C.PERIMETER_BUFFER, 5.0), "glass is five metres beyond the field lines")
	runner.check(is_equal_approx(C.GOAL_AREA_DEPTH, 5.5) and is_equal_approx(C.GOAL_AREA_HW, 9.16), "goal area dimensions")
	runner.check(is_equal_approx(C.BOX_DEPTH, 16.5) and is_equal_approx(C.BOX_HW, 20.16), "penalty area dimensions")
	runner.check(is_equal_approx(C.PENALTY_SPOT, 11.0) and is_equal_approx(C.CENTER_CIRCLE_R, 9.15), "penalty spot and centre-circle dimensions")


func test_league_soccer_offside_and_restart_rule_helpers() -> void:
	var second_last := LeagueSoccerRules.second_last_defender_progress([12.0, 40.0, 33.0, 50.0], 5.0)
	runner.check(is_equal_approx(second_last, 40.0), "offside line uses the second-last active defender")
	runner.check(LeagueSoccerRules.is_offside_position(41.0, 20.0, second_last), "attacker beyond both the ball and second-last defender is offside")
	runner.check(not LeagueSoccerRules.is_offside_position(40.15, 20.0, second_last), "within the 20 cm tolerance is level")
	runner.check(not LeagueSoccerRules.is_offside_position(0.1, 20.0, second_last), "a player in their own half is not offside")
	runner.check(not LeagueSoccerRules.is_offside_position(21.0, 25.0, second_last), "a player behind the ball is not offside")
	runner.check(LeagueSoccerRules.is_offside_exempt_restart(C.RESTART_THROW_IN), "throw-ins are exempt on the direct restart touch")
	runner.check(LeagueSoccerRules.is_offside_exempt_restart(C.RESTART_GOAL_KICK), "goal kicks are exempt on the direct restart touch")
	runner.check(LeagueSoccerRules.is_offside_exempt_restart(C.RESTART_CORNER), "corners are exempt on the direct restart touch")
	runner.check(not LeagueSoccerRules.is_offside_exempt_restart(C.RESTART_FREE_KICK), "free kicks are not exempt")
	runner.check(not LeagueSoccerRules.is_offside_exempt_restart(C.RESTART_PENALTY), "penalties are not exempt")


func test_offside_is_captured_on_a_pass_and_called_on_receiving_touch() -> void:
	var sim := _sim(24)
	sim.phase = C.PH_PLAY
	var kicker := sim.players[1] as SimPlayer
	var receiver := sim.players[2] as SimPlayer
	for so in sim.team_players(0):
		var p := so as SimPlayer
		p.pos = Vector2.ZERO
	kicker.pos = Vector2(10.0, 0.0)
	receiver.pos = Vector2(50.0, 0.0)
	for so in sim.team_players(1):
		var defender := so as SimPlayer
		defender.pos = Vector2(-20.0, 0.0)
	sim.players[11].pos = Vector2(58.0, 0.0) # goalkeeper is the deepest defender
	sim.players[12].pos = Vector2(40.0, 0.0) # second-last defender sets the line
	sim.ball.owner = kicker.index
	sim.ball.pos = Vector3(20.0, C.BALL_R, 0.0)
	sim._release_kick(kicker, Vector3(15.0, 0.0, 0.0), "pass")
	runner.check(sim.offside_candidates.has(receiver.index), "a forward player is recorded when the pass is released")
	var called := not sim._gain(receiver)
	runner.check(called, "an offside-positioned player is penalized when they receive the ball")
	runner.check(sim.phase == C.PH_SETPIECE and sim.sp_team == 1, "the defenders receive an indirect free kick")
	runner.check(sim.sp_type == C.RESTART_FREE_KICK and sim.stats[0]["offsides"] == 1, "offside restarts and team stats are recorded")
	runner.check(is_equal_approx(sim.sp_spot.x, 50.0), "the indirect free kick is taken where the player became involved")


func test_direct_corner_touch_consumes_offside_exemption() -> void:
	var sim := _sim(25)
	sim.start_restart(0, Vector2(C.HX, C.HZ), C.RESTART_CORNER)
	var taker := sim.players[sim.sp_taker] as SimPlayer
	var receiver := sim.players[2] as SimPlayer
	sim.offside_candidates[receiver.index] = receiver.pos
	sim.phase = C.PH_PLAY
	var called := sim._register_ball_touch(taker)
	runner.check(not called, "the first direct corner touch cannot trigger offside")
	runner.check(not sim.offside_exempt_touch_pending and sim.offside_candidates.is_empty(), "the exemption applies once, then clears the old candidates")


func test_advantage_is_recalled_when_possession_is_lost_after_delay() -> void:
	var sim := _sim(26)
	sim.phase = C.PH_PLAY
	var victim := sim.players[5] as SimPlayer
	var offender := sim.players[C.PLAYERS_PER_TEAM + 2] as SimPlayer
	victim.pos = Vector2.ZERO
	offender.pos = Vector2(-1.0, 0.0)
	sim.ball.owner = victim.index
	sim.ball.last_touch = victim.index
	sim.ball.pos = Vector3(0.0, C.BALL_R, 0.0)
	sim._foul(offender, victim, false)
	runner.check(sim.phase == C.PH_PLAY and not sim.pending_foul.is_empty(), "play continues while the fouled team has possession")
	var announced := false
	for event in sim.events:
		if event["type"] == "advantage":
			announced = true
	runner.check(announced, "the referee signals advantage")
	sim.ball.owner = -1
	sim.ball.last_touch = offender.index
	sim.time_played += LeagueSoccerRules.ADVANTAGE_RECALL_AFTER + 0.05
	sim._resolve_advantage(C.TICK)
	runner.check(sim.phase == C.PH_SETPIECE and sim.sp_team == victim.team, "lost possession after 600 ms recalls the original foul")
	runner.check(sim.pending_foul.is_empty(), "the pending foul is cleared after recall")


func test_advantage_expires_after_three_and_a_half_seconds() -> void:
	var sim := _sim(27)
	sim.phase = C.PH_PLAY
	var victim := sim.players[5] as SimPlayer
	var offender := sim.players[C.PLAYERS_PER_TEAM + 2] as SimPlayer
	sim.ball.owner = victim.index
	sim.ball.last_touch = victim.index
	sim.ball.pos = Vector3.ZERO
	sim._foul(offender, victim, false)
	sim.time_played += LeagueSoccerRules.ADVANTAGE_EXPIRES_AFTER + 0.01
	sim._resolve_advantage(C.TICK)
	runner.check(sim.phase == C.PH_PLAY and sim.pending_foul.is_empty(), "an advantage that lasts beyond 3.5 seconds is played out")
	var played_out := false
	for event in sim.events:
		if event["type"] == "advantage_played":
			played_out = true
	runner.check(played_out, "the advantage resolution is observable")


func test_match_has_eleven_active_players_per_team() -> void:
	var sim := _sim(31)
	runner.check(sim.players.size() == C.PLAYERS_PER_TEAM * 2, "match roster should contain 22 players")
	for team in 2:
		var active := 0
		var keepers := 0
		for sp in sim.team_players(team):
			var p := sp as SimPlayer
			active += 1
			if p.is_gk():
				keepers += 1
		runner.check(active == C.PLAYERS_PER_TEAM, "team %d should field 11, got %d" % [team, active])
		runner.check(keepers == 1, "team %d should field one goalkeeper" % team)


func test_433_holding_has_a_deep_anchor_midfielder() -> void:
	var pair := TeamFactory.quick_pair(32)
	var home := pair[0] as TeamData
	home.formation = "4-3-3 Holding"
	var counts := {"DEF": 0, "MID": 0, "FWD": 0}
	var anchor := []
	for slot in home.slots():
		counts[slot[0]] += 1
		if slot[0] == "MID" and float(slot[1]) < -0.35:
			anchor = slot
	runner.check(TeamData.FORMATION_ORDER.has("4-3-3 Holding"), "holding 4-3-3 is selectable")
	runner.check(counts["DEF"] == 4 and counts["MID"] == 3 and counts["FWD"] == 3, "holding formation has a 4-3-3 shape")
	runner.check(not anchor.is_empty() and is_equal_approx(float(anchor[1]), -0.48) and is_zero_approx(float(anchor[2])), "one midfielder anchors centrally behind the two CMs")
	var sim := MatchSim.new()
	sim.setup(home, pair[1], {"seed": 32})
	var dm := sim.players[5] as SimPlayer
	var spot := sim.formation_spot(dm, false)
	runner.check(is_equal_approx(spot.x, -0.48 * C.HX) and is_zero_approx(spot.y), "the DM slot maps to the correct full-pitch position")
	runner.check((TeamData.from_dict(home.to_dict()) as TeamData).formation == "4-3-3 Holding", "holding formation survives save data")


func test_pitch_texture_draws_goal_and_penalty_areas() -> void:
	var img := ArenaView.new()._line_image()
	runner.check(img.get_width() == 1920 and img.get_height() == 1312, "line texture scales to the regulation pitch")
	var pixels_per_m := ArenaView.LINE_PX_PER_M
	var goal_area_front := int(roundf((-C.HX + C.GOAL_AREA_DEPTH + C.HX) * pixels_per_m))
	var box_front := int(roundf((-C.HX + C.BOX_DEPTH + C.HX) * pixels_per_m))
	var middle_z := int(roundf(C.HZ * pixels_per_m))
	runner.check(img.get_pixel(goal_area_front - 1, middle_z).a > 0.5, "goal-area front line is painted")
	runner.check(img.get_pixel(box_front - 1, middle_z).a > 0.5, "penalty-area front line is painted")


func test_pitch_uses_a_few_wide_stripes_and_grass_detail() -> void:
	var arena := ArenaView.new()
	arena._pitch()
	var field := arena.get_child(0) as MeshInstance3D
	var mat := field.material_override as ShaderMaterial
	var detail := mat.get_shader_parameter("grass_detail") as Texture2D
	runner.check(is_equal_approx(float(mat.get_shader_parameter("stripe_count")), 8.0), "the pitch uses eight broad mowing bands")
	runner.check(detail != null and detail.get_width() >= 256, "the turf material samples a high-resolution grass texture")
	runner.check(mat.shader.code.contains("grass_texture_scale"), "grass blades repeat at a close ground scale")
	arena.free()


func test_goal_net_has_damped_inertia_after_impact() -> void:
	var arena := ArenaView.new()
	var net := MeshInstance3D.new()
	net.mesh = arena._net_mesh(1.0)
	net.material_override = arena._net_shader_material()
	arena.add_child(net)
	arena.nets.append(net)
	arena.net_hit(Vector3(C.HX + C.NET_TOP_DEPTH, 1.8, 0.0), 0.8)
	var mat := net.material_override as ShaderMaterial
	runner.check(float(mat.get_shader_parameter("hit_velocity")) > 0.0, "an impact applies an initial velocity to the net")
	arena._process(0.1)
	runner.check(float(mat.get_shader_parameter("hit_t")) > 0.0, "the net continues moving after impact")
	runner.check(mat.shader.code.contains("sin(oscillation_speed * age)") and mat.shader.code.contains("exp(-damping * age)"), "the spring response oscillates and loses energy to damping")
	arena.free()


func test_ball_rolls_and_stops() -> void:
	var b := SimBall.new()
	b.reset(Vector2.ZERO)
	b.vel = Vector3(6, 0, 0)
	for i in 600:
		b.step(C.TICK)
	runner.check(b.ground_speed() < 0.01, "ball should stop, speed %f" % b.ground_speed())
	runner.check(b.pos.x > 3.0 and b.pos.x < 8.0, "rolled %f m" % b.pos.x)


func test_ball_crosses_touchline_for_throw_in() -> void:
	var b := SimBall.new()
	b.reset(Vector2(0, C.HZ - 5.0))
	b.vel = Vector3(0, 0, 15)
	var out := false
	for i in 60:
		if b.step(C.TICK).has("out"):
			out = true
			break
	runner.check(out and b.out_of_play, "ball should leave play rather than rebound at the touchline")
	runner.check(b.out_axis == "touchline" and b.out_side > 0.0, "crossed the positive touchline")
	runner.check(is_equal_approx(b.out_at.y, C.HZ), "restart spot is projected to the touchline")


func test_shot_into_empty_goal_scores() -> void:
	var b := SimBall.new()
	b.reset(Vector2(C.HX - 14.0, 0.5))
	b.vel = Vector3(25, 2.0, 0.3)
	for i in 120:
		b.step(C.TICK)
		if b.in_goal != 0:
			break
	runner.check(b.in_goal == 1, "expected goal at +x, got %d (pos %s)" % [b.in_goal, b.pos])


func test_shot_over_bar_goes_out_without_a_goal() -> void:
	var b := SimBall.new()
	b.reset(Vector2(C.HX - 10.0, 0))
	b.vel = Vector3(24, 12.0, 0)
	var out := false
	for i in 180:
		if b.step(C.TICK).has("out"):
			out = true
			break
	runner.check(b.in_goal == 0, "no goal over the bar")
	runner.check(out and b.out_axis == "goal_line", "shot over the bar leaves play across the goal line")


func test_wide_shot_leaves_over_goal_line() -> void:
	var b := SimBall.new()
	b.reset(Vector2(C.HX - 10.0, 6))
	b.vel = Vector3(24, 1.0, 0)
	var out := false
	for i in 120:
		if b.step(C.TICK).has("out"):
			out = true
			break
	runner.check(b.in_goal == 0 and out, "wide shot goes out, not into the goal or a rebound")
	runner.check(b.out_axis == "goal_line", "wide shot crossed the goal line")


func test_corner_restart_is_awarded_after_defender_touch() -> void:
	var sim := _sim(18)
	sim.phase = C.PH_PLAY
	sim.ball.reset(Vector2(C.HX, C.HZ))
	sim.ball.last_touch = C.PLAYERS_PER_TEAM + 1 # defending team at the +x goal
	sim.ball.out_of_play = true
	sim.ball.out_axis = "goal_line"
	sim.ball.out_side = 1.0
	sim.ball.out_at = Vector2(C.HX, C.HZ)
	sim._ball_out()
	runner.check(sim.phase == C.PH_SETPIECE and sim.sp_type == C.RESTART_CORNER, "defender last touched: corner kick")
	runner.check(sim.sp_team == 0, "attacking team takes the corner")
	runner.check(is_equal_approx(sim.ball.pos.x, C.HX - C.CORNER_R * 0.7), "ball placed inside the corner arc")


func test_attacker_last_touch_awards_goal_kick() -> void:
	var sim := _sim(19)
	sim.phase = C.PH_PLAY
	sim.ball.reset(Vector2(C.HX, 0.0))
	sim.ball.last_touch = 5 # attacking team at the +x goal
	sim.ball.out_of_play = true
	sim.ball.out_axis = "goal_line"
	sim.ball.out_side = 1.0
	sim.ball.out_at = Vector2(C.HX, 0.0)
	sim._ball_out()
	runner.check(sim.sp_type == C.RESTART_GOAL_KICK and sim.sp_team == 1, "defending team takes a goal kick")
	runner.check(absf(sim.ball.pos.x - (C.HX - C.GOAL_AREA_DEPTH * 0.5)) < 0.01, "goal kick is inside the goal area")


func test_owned_ball_crossing_touchline_causes_throw_in() -> void:
	var sim := _sim(21)
	sim.phase = C.PH_PLAY
	var carrier := sim.players[1] as SimPlayer
	carrier.pos = Vector2(0.0, C.HZ - C.PLAYER_R)
	carrier.facing = Vector2(0.0, 1.0)
	carrier.vel = Vector2(0.0, 2.0)
	sim.ball.owner = carrier.index
	sim.ball.last_touch = carrier.index
	sim.ball.pos = Vector3(0.0, C.BALL_R, C.HZ - C.BALL_R)
	for i in 10:
		sim._keep_ball_with_owner()
		if sim.phase == C.PH_SETPIECE:
			break
	runner.check(sim.phase == C.PH_SETPIECE and sim.sp_type == C.RESTART_THROW_IN, "carried ball crosses the touchline and stops play")
	runner.check(sim.sp_team == 1, "opponent gets a throw-in after the carrier's touch")


func test_throw_in_restart_and_release() -> void:
	var sim := _sim(20)
	sim.phase = C.PH_PLAY
	sim.ball.reset(Vector2(7.0, C.HZ))
	sim.ball.last_touch = 5
	sim.ball.out_of_play = true
	sim.ball.out_axis = "touchline"
	sim.ball.out_side = 1.0
	sim.ball.out_at = Vector2(7.0, C.HZ)
	sim._ball_out()
	runner.check(sim.sp_type == C.RESTART_THROW_IN and sim.sp_team == 1, "opposite team gets the throw-in")
	runner.check(is_equal_approx(sim.sp_spot.x, 7.0) and is_equal_approx(sim.sp_spot.y, C.HZ - 0.15), "throw-in spot follows the crossing point")
	var taker := sim.players[sim.sp_taker] as SimPlayer
	sim.phase_t = 0.0
	sim.tick()
	runner.check(sim.throw_in_pending, "throw-in waits for a release")
	sim.take_throw_in(taker, true)
	runner.check(not sim.throw_in_pending and sim.ball.owner < 0, "throw puts the ball back in play")
	runner.check(sim.ball.pos.y > 1.0 and sim.ball.vel.length() > 0.0, "throw starts above the ground with an arc")


func test_short_pass_and_lob_choose_different_ranges() -> void:
	var sim := _sim(53)
	var passer := sim.players[1] as SimPlayer
	var nearby := sim.players[2] as SimPlayer
	var distant := sim.players[3] as SimPlayer
	for sp in sim.players:
		var q := sp as SimPlayer
		q.active = q == passer or q == nearby or q == distant
	passer.pos = Vector2.ZERO
	nearby.pos = Vector2(8.0, 1.0)
	distant.pos = Vector2(34.0, 2.0)
	var short_target := sim.choose_pass_target(passer, Vector2.RIGHT)
	var lob_target := sim.choose_pass_target(passer, Vector2.RIGHT, true)
	runner.check(short_target == nearby.index, "normal pass should choose the close support player")
	runner.check(lob_target == distant.index, "LOB should target the distant runner")


func _throw_options_sim(seed: int) -> Array:
	var sim := _sim(seed)
	sim.start_restart(0, Vector2(0.0, C.HZ), C.RESTART_THROW_IN)
	sim.phase_t = 0.0
	sim.tick()
	var taker := sim.players[sim.sp_taker] as SimPlayer
	var nearby: SimPlayer = null
	var distant: SimPlayer = null
	for sp in sim.team_players(0, true):
		var q := sp as SimPlayer
		if q.index == taker.index:
			continue
		if nearby == null:
			nearby = q
		elif distant == null:
			distant = q
	for sp in sim.players:
		var q := sp as SimPlayer
		q.active = q == taker or q == nearby or q == distant
	taker.pos = Vector2(0.0, C.HZ - C.PLAYER_R)
	taker.facing = Vector2(0.0, -1.0)
	nearby.pos = Vector2(4.0, C.HZ - 10.0)
	distant.pos = Vector2(22.0, C.HZ - 11.0)
	nearby.vel = Vector2.ZERO
	distant.vel = Vector2.ZERO
	return [sim, taker, nearby, distant]


func test_throw_in_pass_and_lob_choose_short_or_long_receiver() -> void:
	var short_setup := _throw_options_sim(54)
	var short_sim: MatchSim = short_setup[0]
	var short_taker: SimPlayer = short_setup[1]
	var short_receiver: SimPlayer = short_setup[2]
	short_sim.take_throw_in(short_taker, false)
	runner.check(short_sim.pass_target == short_receiver.index, "PASS throw-in finds the nearby teammate")
	var long_setup := _throw_options_sim(55)
	var long_sim: MatchSim = long_setup[0]
	var long_taker: SimPlayer = long_setup[1]
	var long_receiver: SimPlayer = long_setup[3]
	long_sim.take_throw_in(long_taker, true)
	runner.check(long_sim.pass_target == long_receiver.index, "LOB throw-in finds the distant teammate")
	var short_throw_can_be_met := false
	for sample: Vector3 in short_sim.ball.predict(30, 0.05):
		if sample.y <= C.CHEST_MAX_Y and Vector2(sample.x, sample.z).distance_to(short_receiver.pos) < 2.0:
			short_throw_can_be_met = true
			break
	runner.check(short_throw_can_be_met, "short throw-in arcs down where its receiver can control it")


func _corner_restart_sim(seed: int) -> Array:
	var sim := _sim(seed)
	sim.start_restart(0, Vector2(C.HX, C.HZ), C.RESTART_CORNER)
	sim.phase_t = 0.0
	sim.tick()
	return [sim, sim.players[sim.sp_taker] as SimPlayer]


func test_corner_has_short_option_and_aimed_power_cross() -> void:
	var short_setup := _corner_restart_sim(56)
	var short_sim: MatchSim = short_setup[0]
	var short_taker: SimPlayer = short_setup[1]
	var support_count := 0
	for sp in short_sim.team_players(0, true):
		var q := sp as SimPlayer
		if q.index != short_taker.index and q.pos.distance_to(short_sim.sp_spot) <= C.PASS_SHORT_MAX:
			support_count += 1
	short_sim.take_corner(short_taker, false)
	runner.check(support_count > 0 and short_sim.pass_target >= 0, "corner restart offers a short pass option")
	var low_setup := _corner_restart_sim(57)
	var low_sim: MatchSim = low_setup[0]
	var low_taker: SimPlayer = low_setup[1]
	low_sim.take_corner(low_taker, true, Vector2(-1.0, -1.0), 0.15)
	var high_setup := _corner_restart_sim(57)
	var high_sim: MatchSim = high_setup[0]
	var high_taker: SimPlayer = high_setup[1]
	high_sim.take_corner(high_taker, true, Vector2(-1.0, -1.0), 0.9)
	runner.check(not high_sim.corner_pending and high_taker.pending_kind == "corner_cross", "LOB launches a cross and consumes the corner")
	runner.check(high_taker.pending_v.length() > low_taker.pending_v.length(), "cross power increases with charge")
	var target: Vector2 = high_sim.events.back()["target"]
	runner.check(absf(target.x - high_sim.goal_pos(0).x) <= C.BOX_DEPTH and absf(target.y) <= C.BOX_HW, "corner aim stays inside the penalty area")


func test_human_corner_hold_charges_cross_until_release() -> void:
	var sim := _sim(58, {"humans": [{"id": 0, "team": 0}]})
	sim.start_restart(0, Vector2(C.HX, C.HZ), C.RESTART_CORNER)
	sim.phase_t = 0.0
	sim.tick()
	var taker := sim.players[sim.sp_taker] as SimPlayer
	var held := InputFrame.new()
	held.lob_pressed = true
	held.lob_held = true
	held.move = Vector2(-0.7, -0.7)
	sim.tick({0: held})
	runner.check(sim.corner_pending and taker.charge_t >= 0.0, "holding LOB begins the corner power charge")
	var charging := InputFrame.new()
	charging.lob_held = true
	charging.move = held.move
	for i in 20:
		sim.tick({0: charging})
	var released := InputFrame.new()
	released.move = held.move
	sim.tick({0: released})
	runner.check(not sim.corner_pending and taker.pending_kind == "corner_cross", "releasing LOB takes the aimed cross")


func test_human_throw_in_can_move_along_touchline() -> void:
	var sim := _sim(59, {"humans": [{"id": 0, "team": 0}]})
	sim.start_restart(0, Vector2(0.0, C.HZ), C.RESTART_THROW_IN)
	sim.phase_t = 0.0
	sim.tick()
	var start_x := sim.sp_spot.x
	var move := InputFrame.new()
	move.move = Vector2.RIGHT
	sim.tick({0: move})
	runner.check(sim.throw_in_pending and sim.sp_spot.x > start_x, "thrower can adjust position along the sideline")


func test_human_chase_assists_a_near_loose_ball() -> void:
	var sim := _sim(60, {"humans": [{"id": 0, "team": 0}], "auto_switch": false})
	var h := sim.human_of(0)
	var p := sim.players[h["player"]] as SimPlayer
	sim.phase = C.PH_PLAY
	p.pos = Vector2(-4.0, 0.0)
	p.vel = Vector2.ZERO
	sim.ball.owner = -1
	sim.ball.pos = Vector3(0.0, C.BALL_R, 0.0)
	sim.ball.vel = Vector3.ZERO
	sim.ball_path = sim.ball.predict(40, 0.05)
	h["input"] = InputFrame.new()
	sim._human_control(h, C.TICK)
	runner.check(p.vel.x > 0.0, "a nearby loose ball gently pulls the controlled player into a chase")


func test_human_auto_chases_a_loose_ball_from_twelve_metres() -> void:
	var sim := _sim(66, {"humans": [{"id": 0, "team": 0}], "auto_switch": false})
	var h := sim.human_of(0)
	var p := sim.players[h["player"]] as SimPlayer
	sim.phase = C.PH_PLAY
	p.pos = Vector2(-10.0, 0.0)
	p.vel = Vector2.ZERO
	sim.ball.owner = -1
	sim.ball.pos = Vector3(0.0, C.BALL_R, 0.0)
	sim.ball.vel = Vector3.ZERO
	sim.ball_path = sim.ball.predict(40, 0.05)
	h["input"] = InputFrame.new()
	sim._human_control(h, C.TICK)
	runner.check(p.vel.x > 0.0, "a controlled player automatically closes on a loose ball within twelve metres")


func test_human_chase_assists_a_descending_ball() -> void:
	var sim := _sim(63, {"humans": [{"id": 0, "team": 0}], "auto_switch": false})
	var h := sim.human_of(0)
	var p := sim.players[h["player"]] as SimPlayer
	sim.phase = C.PH_PLAY
	p.pos = Vector2(-4.0, 0.0)
	p.vel = Vector2.ZERO
	sim.ball.owner = -1
	sim.ball.pos = Vector3(0.0, 4.0, 0.0)
	sim.ball.vel = Vector3.ZERO
	sim.ball_path = sim.ball.predict(40, 0.05)
	h["input"] = InputFrame.new()
	sim._human_control(h, C.TICK)
	runner.check(p.vel.x > 0.0, "human chase assist follows a high ball toward its reachable landing point")


func test_shots_support_low_high_and_lateral_aim() -> void:
	var low_sim := _sim(61)
	var low_shooter := low_sim.players[5] as SimPlayer
	low_sim.phase = C.PH_PLAY
	low_shooter.pos = Vector2(48.0, 0.0)
	low_shooter.facing = Vector2.RIGHT
	low_shooter.data.stats["sht"] = 20
	low_sim.ball.owner = low_shooter.index
	low_sim.ball.pos = Vector3(48.58, C.BALL_R, 0.0)
	low_sim.shoot(low_shooter, Vector2(1.0, 1.0), 0.8, 999.0, false, -1)
	var high_sim := _sim(61)
	var high_shooter := high_sim.players[5] as SimPlayer
	high_sim.phase = C.PH_PLAY
	high_shooter.pos = Vector2(48.0, 0.0)
	high_shooter.facing = Vector2.RIGHT
	high_shooter.data.stats["sht"] = 20
	high_sim.ball.owner = high_shooter.index
	high_sim.ball.pos = Vector3(48.58, C.BALL_R, 0.0)
	high_sim.shoot(high_shooter, Vector2(1.0, 1.0), 0.8, 999.0, false, 1)
	runner.check(low_shooter.pending_v.y < 0.0 and high_shooter.pending_v.y > low_shooter.pending_v.y + 1.0, "low and high finishes have distinct trajectories")
	runner.check(low_shooter.pending_v.x > 0.0 and low_shooter.pending_v.z > 0.0, "aim stick guides the shot toward the selected goal corner")


func _human_shot_velocity(seed: int, height_mode: int) -> Vector3:
	var sim := _sim(seed, {"humans": [{"id": 0, "team": 0}]})
	var h := sim.human_of(0)
	var shooter := sim.players[h["player"]] as SimPlayer
	sim.phase = C.PH_PLAY
	sim.ball.owner = shooter.index
	sim.ball.pos = Vector3(shooter.pos.x + C.DRIBBLE_OFFSET, C.BALL_R, shooter.pos.y)
	var press := InputFrame.new()
	press.shoot_pressed = true
	press.shoot_held = true
	press.pass_held = height_mode < 0
	press.lob_held = height_mode > 0
	sim.tick({0: press})
	var release := InputFrame.new()
	release.pass_held = height_mode < 0
	release.lob_held = height_mode > 0
	sim.tick({0: release})
	return shooter.pending_v


func test_human_shot_buttons_select_low_or_high_trajectory() -> void:
	var low := _human_shot_velocity(62, -1)
	var high := _human_shot_velocity(62, 1)
	runner.check(low.y < 0.0 and high.y > low.y + 1.0, "PASS+SHOOT and LOB+SHOOT select driven and high shots")


func test_post_deflects() -> void:
	var b := SimBall.new()
	b.reset(Vector2(C.HX - 9.0, C.GOAL_HW))
	b.vel = Vector3(20, 0.5, 0)
	var post := false
	for i in 60:
		if b.step(C.TICK).has("post"):
			post = true
			break
	runner.check(post, "should hit the post")


func test_ai_match_runs_to_full_time() -> void:
	var sim := _sim(7)
	var ticks := 0
	var limit := 60 * 60 * 6
	while sim.phase != C.PH_FULLTIME and ticks < limit:
		sim.tick()
		ticks += 1
		var bad := _invariants(sim)
		if bad != "":
			runner.check(false, "tick %d: %s" % [ticks, bad])
			return
	runner.check(sim.phase == C.PH_FULLTIME, "match did not finish")
	var goals: int = sim.score[0] + sim.score[1]
	var shots: int = sim.stats[0]["shots"] + sim.stats[1]["shots"]
	print("    score %d-%d, shots %d/%d, saves %d/%d" % [sim.score[0], sim.score[1], sim.stats[0]["shots"], sim.stats[1]["shots"], sim.stats[0]["saves"], sim.stats[1]["saves"]])
	runner.check(goals <= 16, "too many goals: %d" % goals)
	runner.check(shots >= 4, "teams should shoot: %d shots, poss %s/%s, owner %d" % [shots, sim.stats[0]["poss"], sim.stats[1]["poss"], sim.ball.owner])


func test_balance_over_seeds() -> void:
	var total_goals := 0
	var total_shots := 0
	var total_saves := 0
	var draws := 0
	var n := 8
	for seed in n:
		var sim := _sim(100 + seed, {"length": 120.0})
		var guard := 0
		while sim.phase != C.PH_FULLTIME and guard < 60 * 60 * 5:
			sim.tick()
			guard += 1
		total_goals += sim.score[0] + sim.score[1]
		total_shots += sim.stats[0]["shots"] + sim.stats[1]["shots"]
		total_saves += sim.stats[0]["saves"] + sim.stats[1]["saves"]
		if sim.score[0] == sim.score[1]:
			draws += 1
	var avg := float(total_goals) / n
	print("    avg goals %.2f, shots %.1f, saves %.1f, draws %d/%d" % [avg, float(total_shots) / n, float(total_saves) / n, draws, n])
	runner.check(avg >= 1.0 and avg <= 9.0, "2-minute matches should average 1..9 goals, got %.2f (%d goals, %d shots, %d saves)" % [avg, total_goals, total_shots, total_saves])
	runner.check(total_saves > 0, "keepers should save something")


func test_determinism() -> void:
	var a := _sim(42, {"length": 60.0})
	var b := _sim(42, {"length": 60.0})
	for i in 3600:
		a.tick()
		b.tick()
	runner.check(a.score == b.score, "scores differ")
	runner.check(a.ball.pos.is_equal_approx(b.ball.pos), "ball differs %s vs %s" % [a.ball.pos, b.ball.pos])


func test_strong_team_wins_more() -> void:
	var wins := 0
	var losses := 0
	for seed in 6:
		var pair := TeamFactory.quick_pair(300 + seed, 15.0, 4.0)
		var sim := MatchSim.new()
		sim.setup(pair[0], pair[1], {"seed": seed, "length": 120.0})
		var guard := 0
		while sim.phase != C.PH_FULLTIME and guard < 60 * 60 * 5:
			sim.tick()
			guard += 1
		if sim.score[0] > sim.score[1]:
			wins += 1
		elif sim.score[0] < sim.score[1]:
			losses += 1
	var draws := 6 - wins - losses
	print("    strong vs weak: %d wins, %d losses, %d draws" % [wins, losses, draws])
	runner.check(wins > losses and wins + draws >= 5, "ratings should matter: %d wins, %d losses, %d draws" % [wins, losses, draws])


func test_golden_goal_decides() -> void:
	var sim := _sim(9, {"length": 20.0, "needs_winner": true})
	var guard := 0
	while sim.phase != C.PH_FULLTIME and guard < 60 * 60 * 10:
		sim.tick()
		guard += 1
	runner.check(sim.phase == C.PH_FULLTIME, "finished")
	runner.check(sim.winner() >= 0, "a cup match needs a winner: %s" % [sim.score])


func test_practice_has_only_keeper() -> void:
	var sim := _sim(3, {"practice": true, "length": 0.0})
	var active := 0
	for sp in sim.players:
		if (sp as SimPlayer).team == 1 and (sp as SimPlayer).active:
			active += 1
	runner.check(active == 1, "practice: one opponent (keeper), got %d" % active)
	for i in 600:
		sim.tick()
	runner.check(_invariants(sim) == "", _invariants(sim))


func test_human_shot_after_kickoff() -> void:
	var sim := _sim(5, {"humans": [{"id": 0, "team": 0}]})
	var h := sim.human_of(0)
	runner.check(h["player"] >= 0, "human got a player")
	# run toward goal and shoot
	var shot := false
	for i in 400:
		var f := InputFrame.new()
		f.move = Vector2(1, 0)
		if i == 150:
			f.shoot_pressed = true
			f.shoot_held = true
		elif i > 150 and i < 160:
			f.shoot_held = true
		sim.tick({0: f})
		for e in sim.events:
			if e["type"] == "kick" and e["kind"] == "shot":
				shot = true
	runner.check(shot, "human should be able to shoot")


func test_buffered_first_time_shot() -> void:
	var sim := _sim(11)
	sim.phase = C.PH_PLAY
	var p := sim.players[5] as SimPlayer
	sim.ball.owner = -1
	sim.ball.pos = Vector3(8, C.BALL_R, 0)
	sim.ball.vel = Vector3(6, 0, 0)
	p.pos = Vector2(10.5, 0)
	p.vel = Vector2.ZERO
	p.human = 0
	p.buffer(C.ACT_SHOOT, Vector2.ZERO)
	var fired := false
	for i in 40:
		sim.tick()
		for e in sim.events:
			if e["type"] == "kick" and e["kind"] == "shot" and e["by"] == p.index:
				fired = true
		if fired:
			break
	runner.check(fired, "buffered shot should fire on first touch")


func test_bicycle_kick_from_high_ball() -> void:
	var sim := _sim(12)
	sim.phase = C.PH_PLAY
	var p := sim.players[5] as SimPlayer
	p.human = 0
	p.pos = Vector2(C.HX - 14.0, 0)
	p.facing = Vector2(-1, 0)
	p.vel = Vector2.ZERO
	sim.ball.owner = -1
	sim.ball.pos = Vector3(C.HX - 14.8, 1.2, 0)
	sim.ball.vel = Vector3(0, 0.5, 0)
	for sp in sim.players:
		if sp != p:
			(sp as SimPlayer).active = false
	p.buffer(C.ACT_AERIAL, Vector2.ZERO)
	var kind := -1
	for i in 10:
		sim.tick()
		for e in sim.events:
			if e["type"] == "aerial":
				kind = e["kind"]
	runner.check(kind == MatchSim.AER_BICYCLE, "expected bicycle kick, got %d" % kind)
	runner.check(sim.ball.vel.x > 10.0, "ball goes toward the goal: %s" % sim.ball.vel)


func test_replay_buffer() -> void:
	var sim := _sim(13)
	for i in 900:
		sim.tick()
	var frames := sim.replay_frames(4.0)
	runner.check(frames.size() == 240, "4 s of frames, got %d" % frames.size())


func test_team_keeps_shape() -> void:
	## Teams must not collapse onto the ball: spacing and crowding limits.
	var nn_sum := 0.0
	var nn_n := 0
	var crowd := 0.0
	var samples := 0
	for seed in 2:
		var sim := _sim(500 + seed, {"length": 90.0})
		var k := 0
		while sim.phase != C.PH_FULLTIME and k < 60 * 60 * 4:
			sim.tick()
			k += 1
			if k % 30 != 0 or sim.phase != C.PH_PLAY:
				continue
			samples += 1
			var bf := sim.ball_flat()
			for sp in sim.players:
				var a := sp as SimPlayer
				if a.is_gk():
					continue
				if a.pos.distance_to(bf) < 5.0:
					crowd += 1.0
				var nn := 99.0
				for sq in sim.players:
					var b := sq as SimPlayer
					if b != a and b.team == a.team and not b.is_gk():
						nn = minf(nn, a.pos.distance_to(b.pos))
				nn_sum += nn
				nn_n += 1
	var mean_nn := nn_sum / nn_n
	var mean_crowd := crowd / samples
	print("    nearest team-mate %.2f m, players near ball %.2f" % [mean_nn, mean_crowd])
	runner.check(mean_nn >= 4.5, "team-mates too close: %.2f m" % mean_nn)
	runner.check(mean_crowd <= 3.8, "too many players around the ball: %.2f" % mean_crowd)


func test_back_net_slopes() -> void:
	## A high shot into the top of the goal is stopped by the sloping net before the back bar.
	var b := SimBall.new()
	b.reset(Vector2(C.HX - 9.0, 0))
	b.pos.y = 2.0
	b.vel = Vector3(22, 0.5, 0)
	var max_x := 0.0
	for i in 90:
		b.step(C.TICK)
		if b.pos.y > 1.6:
			max_x = maxf(max_x, b.pos.x)
	runner.check(b.in_goal == 1, "goal")
	runner.check(max_x < C.HX + C.GOAL_DEPTH - 0.35, "high ball stopped by the slope, reached %.2f" % max_x)


func test_foul_from_behind_can_recall_free_kick_after_advantage() -> void:
	var sim := _sim(21)
	sim.phase = C.PH_PLAY
	var victim := sim.players[5] as SimPlayer
	var tackler := sim.players[C.PLAYERS_PER_TEAM + 1] as SimPlayer
	victim.pos = Vector2(0, 0)
	victim.facing = Vector2(1, 0)
	victim.vel = Vector2(4, 0)
	sim.ball.owner = victim.index
	victim.steal_guard = 0.0
	tackler.pos = Vector2(-1.2, 0)
	tackler.facing = Vector2(1, 0)
	sim.start_slide(tackler, Vector2(1, 0))
	var foul := {}
	var advantage_seen := false
	for i in 30:
		sim.tick()
		for e in sim.events:
			if e["type"] == "advantage":
				advantage_seen = true
			elif e["type"] == "foul":
				foul = e
		if not foul.is_empty():
			break
	if foul.is_empty() and advantage_seen:
		sim.ball.owner = -1
		sim.ball.last_touch = tackler.index
		sim.time_played += LeagueSoccerRules.ADVANTAGE_RECALL_AFTER + 0.05
		sim._resolve_advantage(C.TICK)
		for e in sim.events:
			if e["type"] == "foul":
				foul = e
	runner.check(advantage_seen or not foul.is_empty(), "the referee signals advantage or whistles immediately")
	runner.check(not foul.is_empty(), "foul expected after a failed advantage")
	runner.check(sim.phase == C.PH_SETPIECE and sim.sp_team == 0, "free kick to the fouled team")


func test_second_yellow_sends_player_off() -> void:
	var sim := _sim(28)
	sim.phase = C.PH_PLAY
	var victim := sim.players[5] as SimPlayer
	var offender := sim.players[C.PLAYERS_PER_TEAM + 2] as SimPlayer
	sim.cards[offender.index] = 1
	sim._apply_foul({
		"offender": offender.index,
		"victim": victim.index,
		"team": victim.team,
		"spot": Vector2.ZERO,
		"card": "yellow",
		"penalty": false,
	})
	var foul_card := ""
	for event in sim.events:
		if event["type"] == "foul":
			foul_card = event["card"]
	runner.check(not offender.active and foul_card == "second_yellow", "a second caution sends the offender off")
	runner.check(sim.stats[offender.team]["yellow"] == 1 and sim.stats[offender.team]["red"] == 1, "second caution is recorded in card stats")


func test_penalty_in_box() -> void:
	var sim := _sim(22)
	sim.phase = C.PH_PLAY
	var victim := sim.players[5] as SimPlayer
	var offender := sim.players[C.PLAYERS_PER_TEAM + 2] as SimPlayer
	sim._foul(offender, victim, false)
	victim.pos = Vector2(C.HX - 2.0, 1.0)
	sim.phase = C.PH_PLAY
	sim.ball.owner = -1
	sim._foul(offender, victim, false)
	runner.check(sim.sp_penalty, "foul in the box gives a penalty")
	runner.check(sim.pending_foul.is_empty(), "a penalty is not delayed for advantage")
	runner.check(absf(sim.ball.pos.x - (C.HX - C.PENALTY_SPOT)) < 0.01, "ball on the spot")
	var guard := 0
	var shot := false
	while guard < 400 and not shot:
		sim.tick()
		guard += 1
		for e in sim.events:
			if e["type"] == "kick" and e["kind"] == "shot":
				shot = true
	runner.check(shot, "AI takes the penalty")


# ---- regressions from play-testing

func test_fast_ball_beside_post_is_no_goal() -> void:
	## A fast shot passing just outside a post is not counted as a goal.
	for dz: float in [0.12, 0.2, 0.35, 0.6]:
		var b := SimBall.new()
		b.reset(Vector2(C.HX - 6.0, C.GOAL_HW + dz))
		b.vel = Vector3(C.BALL_MAX_SPEED, 0.6, 0.0)
		for i in 90:
			b.step(C.TICK)
			if b.in_goal != 0:
				break
		runner.check(b.in_goal == 0, "shot %.2f m outside the post counted as a goal" % dz)


func test_fast_ball_over_bar_is_no_goal() -> void:
	for h: float in [C.GOAL_H + 0.1, C.GOAL_H + 0.4]:
		var b := SimBall.new()
		b.reset(Vector2(C.HX - 3.0, 0.0))
		b.pos.y = h
		b.vel = Vector3(C.BALL_MAX_SPEED, 0.5, 0.0)
		for i in 60:
			b.step(C.TICK)
			if b.in_goal != 0:
				break
		runner.check(b.in_goal == 0, "ball over the bar at %.2f m counted as a goal" % h)


func test_fast_ball_hits_outfield_body_instead_of_tunneling() -> void:
	var sim := _sim(64)
	var defender := sim.players[1] as SimPlayer
	for sp in sim.players:
		var p := sp as SimPlayer
		p.active = p == defender
	defender.pos = Vector2.ZERO
	defender.vel = Vector2.ZERO
	defender.touch_cd = 0.0
	sim.ball.reset(Vector2(-1.0, 0.0))
	sim.ball.pos.y = 1.25
	sim.ball.vel = Vector3(C.BALL_MAX_SPEED, 0.0, 0.0)
	sim.ball.step(0.1, Callable(sim, "_resolve_player_ball_contact"))
	runner.check(sim.ball.last_touch == defender.index, "swept body collision records the defender's touch")
	runner.check(sim.ball.vel.x < 0.0 and sim.ball.pos.x < 0.0, "fast chest-high shot rebounds instead of crossing the player")
	runner.check(sim.ball.vel.y < 0.0, "horizontal body contact does not relaunch the ball into the air")


func test_keeper_body_shots_can_beat_him() -> void:
	## Body shots may be saved, but a goalkeeper must not be an automatic wall.
	var through := 0
	for seed in 40:
		var sim := _sim(100 + seed)
		sim.phase = C.PH_PLAY
		var gk := sim.keeper(1)
		var g := sim.own_goal(1)
		gk.pos = Vector2(g.x - C.GK_LINE_OFFSET, 0.3)
		gk.vel = Vector2.ZERO
		gk.state = C.ST_RUN
		for sp in sim.players:
			var q := sp as SimPlayer
			if q != gk:
				q.active = false
		sim.ball.owner = -1
		sim.ball.last_touch = 3
		sim.touch_id += 1
		sim.ball.pos = Vector3(g.x - 10.0, 0.9, 0.3)
		sim.ball.vel = Vector3(28.0, 0.8, 0.0)
		for i in 60:
			sim.tick()
			if sim.phase == C.PH_GOAL:
				through += 1
				break
	runner.check(through > 0 and through < 40, "%d of 40 shots at the keeper's body went in; body shots should not be guaranteed saves" % through)


func test_lob_reaches_receiver() -> void:
	## A lob to a standing team-mate is controlled by him (chest/feet), not lost behind him.
	var ok := 0
	for seed in 10:
		var sim := _sim(200 + seed)
		sim.phase = C.PH_PLAY
		var a := sim.players[2] as SimPlayer
		var r := sim.players[3] as SimPlayer
		for sp in sim.players:
			var q := sp as SimPlayer
			if q != a and q != r:
				q.active = false
		a.pos = Vector2(-8, 0)
		r.pos = Vector2(6, 3)
		a.vel = Vector2.ZERO
		r.vel = Vector2.ZERO
		sim.ball.reset(a.pos + Vector2(0.5, 0))
		sim.ball.owner = a.index
		sim.lob_to(a, r.pos, r.index)
		for i in 180:
			sim.tick()
			if sim.ball.owner == r.index:
				ok += 1
				break
	runner.check(ok >= 9, "lobs controlled by the receiver: %d/10" % ok)


func test_kick_winds_up_before_ball_leaves() -> void:
	var sim := _sim(13)
	sim.phase = C.PH_PLAY
	var p := sim.players[3] as SimPlayer
	sim.ball.reset(p.pos + p.facing * 0.5)
	sim.ball.owner = p.index
	p.state = C.ST_RUN
	sim.pass_to(p, sim.players[4])
	runner.check(sim.ball.owner == p.index, "ball should stay at the foot during the backswing")
	var left_at := -1
	for i in 20:
		sim.tick()
		if sim.ball.owner != p.index:
			left_at = i
			break
	runner.check(left_at >= 3 and left_at <= 9, "ball left after %d ticks" % left_at)


func test_second_nearest_player_supports_loose_ball_chase() -> void:
	var sim := _sim(65)
	sim.phase = C.PH_PLAY
	var first := sim.players[1] as SimPlayer
	var second := sim.players[2] as SimPlayer
	for sp in sim.players:
		var p := sp as SimPlayer
		p.active = p == first or p == second
		p.vel = Vector2.ZERO
	first.pos = Vector2(-4.0, 0.0)
	second.pos = Vector2(-10.0, 0.0)
	sim.ball.owner = -1
	sim.ball.pos = Vector3(0.0, C.BALL_R, 0.0)
	sim.ball.vel = Vector3.ZERO
	sim.pass_target = -1
	sim.ball_path = sim.ball.predict(40, 0.05)
	sim._compute_chase_order()
	TeamAI.think(sim, first, C.TICK)
	TeamAI.think(sim, second, C.TICK)
	runner.check(first.vel.x > 0.0 and second.vel.x > 0.0, "the nearest player and one nearby teammate both chase a loose ball")


func test_one_presser_per_team() -> void:
	## Without the ball a team sends one player at it; the rest keep their places.
	var chasers := 0
	var samples := 0
	var sim := _sim(21)
	for i in 60 * 60:
		sim.tick()
		if sim.phase != C.PH_PLAY or i % 30 != 0 or sim.ball.owner < 0:
			continue
		var t := 1 - (sim.players[sim.ball.owner] as SimPlayer).team
		var bf := sim.ball_flat()
		for sp in sim.team_players(t, true):
			var q := sp as SimPlayer
			if q.pos.distance_to(bf) < 3.0:
				chasers += 1
		samples += 1
	var avg := float(chasers) / maxf(samples, 1)
	print("    defenders within 3 m of the carrier: %.2f" % avg)
	runner.check(avg < 1.6, "too many defenders on the ball: %.2f" % avg)


func test_speed_stat_matters() -> void:
	var slow := PlayerData.new()
	slow.stats["spd"] = 5
	var fast := PlayerData.new()
	fast.stats["spd"] = 17
	var a := SimPlayer.new()
	a.data = slow
	var b := SimPlayer.new()
	b.data = fast
	runner.check(b.max_speed() - a.max_speed() > 2.0, "speed 17 vs 5 should differ by > 2 m/s (%.2f)" % (b.max_speed() - a.max_speed()))


func test_fatigue_slows_players_and_stamina_reduces_fatigue_rate() -> void:
	var sim := _sim(68, {"length": 5400.0})
	runner.check(
		is_equal_approx(sim.fatigue_duration_factor, 1.0),
		"90-minute matches use the reference fatigue scale"
	)
	var shorter := _sim(69, {"length": 2700.0})
	runner.check(
		is_equal_approx(shorter.fatigue_duration_factor, 0.5),
		"fatigue scales with the configured match duration"
	)
	var arcade := _sim(70, {"length": 120.0})
	runner.check(
		is_equal_approx(arcade.fatigue_duration_factor, 5.0 / 90.0),
		"short arcade matches respect the source's five-minute fatigue floor"
	)
	var runner_player := sim.players[1] as SimPlayer
	runner_player.data.stamina = 0.55
	runner_player.pos = Vector2.ZERO
	runner_player.vel = Vector2(4.0, 0.0)
	sim._integrate_players(1.0)
	runner.check(
		runner_player.fatigue_factor_inv < 1.0,
		"movement in the match integration consumes stamina"
	)
	runner_player.fatigue_factor_inv = 1.0
	var low_stamina := SimPlayer.new()
	low_stamina.data = PlayerData.new()
	low_stamina.data.stamina = 0.2
	var low_fresh_speed := low_stamina.max_speed()
	var high_stamina := SimPlayer.new()
	high_stamina.data = PlayerData.new()
	high_stamina.data.stamina = 0.9
	for _second in 45 * 60:
		low_stamina.apply_fatigue(4.0, 1.0, false, sim.fatigue_duration_factor)
		high_stamina.apply_fatigue(4.0, 1.0, false, sim.fatigue_duration_factor)
	runner.check(
		low_stamina.fatigue_factor_inv < high_stamina.fatigue_factor_inv,
		"higher stamina slows fatigue accumulation"
	)
	runner.check(
		low_stamina.max_speed() < low_fresh_speed * 0.9,
		"45 minutes of steady running visibly reduce top speed"
	)
	runner.check(
		low_stamina.max_speed() >= low_fresh_speed * 0.6,
		"fatigue preserves the minimum speed floor"
	)
