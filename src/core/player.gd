class_name SimPlayer
extends RefCounted
## One footballer on the pitch: kinematics, state machine, buffered input.

var index: int = 0            # global index in MatchSim.players
var team: int = 0             # 0 or 1
var slot: int = 0             # 0 = keeper, 1..10 formation slot
var role: String = "MID"
var data: PlayerData

var pos := Vector2.ZERO
var vel := Vector2.ZERO
var facing := Vector2.RIGHT
var state: int = C.ST_RUN
var state_t: float = 0.0       # time left in the current timed state
var anim: int = 0              # sub-animation id (aerial kind, celebration kind, dive side)
var touch_cd: float = 0.0      # cannot touch the ball while > 0 (just kicked it)
var human: int = -1            # human controller id, -1 = AI
var slide_done: bool = false    # slide already hit something
var steal_guard: float = 0.0    # fresh owner cannot be robbed while > 0
var active: bool = true        # false = not on the pitch (practice mode)
var fatigue_factor_inv: float = 1.0 # 1 = fresh; lower values reduce max speed, with a 60% floor

# Buffered action (press before the ball arrives = first-time action)
var buf_action: int = C.ACT_NONE
var buf_t: float = 0.0
var buf_dir := Vector2.ZERO

# Shot / set-piece charge (human hold)
var charge_t: float = -1.0
var charge_height: int = 0     # -1 = driven low, 0 = normal, 1 = high
var buf_height: int = 0        # shot height for a buffered first-time finish

# AI memory
var think_t: float = 0.0
var ai_target := Vector2.ZERO
var ai_intent: int = 0

# Kick wind-up: the ball leaves the foot when kick_t runs out
var kick_t: float = 0.0
var pending_v := Vector3.ZERO
var pending_kind := ""

# Keeper
var gk_hold_t: float = 0.0
var gk_tried_shot: int = -1
var gk_read_touch: int = -1      # touch the read error below belongs to
var gk_read_err: float = 0.0     # how far off the keeper reads the shot (metres along the line)


func max_speed() -> float:
	var fatigue_mul := 0.6 + 0.4 * fatigue_factor_inv
	return (C.BASE_SPEED + float(data.stat("spd")) * C.SPEED_PER_STAT) * fatigue_mul


func apply_fatigue(
	distance: float,
	dt: float,
	carrying_ball: bool,
	match_duration_factor: float
) -> void:
	## Distance and repeated sprinting drain stamina; higher-stamina players tire more slowly.
	if data == null or distance <= 0.0 or dt <= 0.0:
		return
	var speed_ratio := clampf((distance / dt) / max_speed(), 0.0, 1.0)
	var sprint_load := clampf((speed_ratio - 0.55) / 0.45, 0.0, 1.0)
	var workload := 0.90 + sprint_load * sprint_load * 0.36
	if carrying_ball:
		workload += sprint_load * 0.06
	var stamina := clampf(data.stamina, 0.01, 1.0)
	var duration_factor := maxf(match_duration_factor, 0.0001)
	var fatigue_loss := distance * 0.00003 * (2.0 - stamina) * workload / duration_factor
	fatigue_factor_inv = clampf(fatigue_factor_inv - fatigue_loss, 0.01, 1.0)


func accel() -> float:
	## Quick players also get going quicker: 24 m/s² (speed 1) .. 36 m/s² (speed 20).
	return C.PLAYER_ACCEL + (float(data.stat("spd")) - 10.0) * C.ACCEL_PER_STAT


func is_gk() -> bool:
	return slot == 0


func can_act() -> bool:
	return active and (state == C.ST_RUN or state == C.ST_HOLD)


func can_touch() -> bool:
	return active and touch_cd <= 0.0 and (
		state == C.ST_RUN or state == C.ST_HOLD or state == C.ST_SLIDE or state == C.ST_DIVE
	)


func set_state(s: int, t: float, sub: int = 0) -> void:
	if s != C.ST_KICK:
		kick_t = 0.0
	state = s
	state_t = t
	anim = sub


func knock_down() -> void:
	set_state(C.ST_DOWN, C.DOWN_TIME)
	vel *= 0.3
	buf_action = C.ACT_NONE
	charge_t = -1.0


func buffer(action: int, dir: Vector2) -> void:
	buf_action = action
	buf_t = C.BUFFER_TIME
	buf_dir = dir


func steer(desired: Vector2, dt: float, speed_mul: float = 1.0) -> void:
	## Accelerates toward desired velocity (desired is a velocity, not a direction).
	var maxv := max_speed() * speed_mul
	if desired.length() > maxv:
		desired = desired.normalized() * maxv
	var dv := desired - vel
	var step := accel() * dt
	if dv.length() > step:
		dv = dv.normalized() * step
	vel += dv


func update_facing(dt: float) -> void:
	if vel.length() > 0.4:
		var target := vel.normalized()
		var a := facing.angle_to(target)
		var turn := 14.0 * dt
		facing = facing.rotated(clampf(a, -turn, turn)).normalized()
