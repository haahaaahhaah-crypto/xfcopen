class_name LeagueSoccerRules
extends RefCounted
## Selected match-rule helpers adapted from League-Soccer's Apache-2.0 engine.
## Source commit: 087414cde936c3e26ed0b8c244d9d85425ec5657.
## Adapted from src/onthepitch/gameplaytuning.hpp and setpiecerules.hpp.

enum AdvantageDecision { CONTINUE, RECALL_FOUL, PLAYED_OUT }

const OFFSIDE_RELAX_METERS := 0.20
const ADVANTAGE_RECALL_AFTER := 0.60
const ADVANTAGE_EXPIRES_AFTER := 3.50


static func second_last_defender_progress(
	defender_progress: Array, fallback_progress: float
) -> float:
	## Positions use attacking-team forward progress, so the highest value is nearest goal.
	var ordered := defender_progress.duplicate()
	ordered.sort()
	if ordered.size() < 2:
		return fallback_progress
	return float(ordered[ordered.size() - 2])


static func is_offside_position(
	attacker_progress: float,
	ball_progress: float,
	second_last_progress: float,
	relax_meters: float = OFFSIDE_RELAX_METERS
) -> bool:
	## A player cannot be offside in their own half; being level within the tolerance is onside.
	var offside_line := maxf(0.0, maxf(ball_progress, second_last_progress))
	return attacker_progress > offside_line + maxf(0.0, relax_meters)


static func is_offside_exempt_restart(restart: int) -> bool:
	## The source engine exempts the first touch directly from a throw-in, goal kick or corner.
	return (
		restart == C.RESTART_THROW_IN
		or restart == C.RESTART_GOAL_KICK
		or restart == C.RESTART_CORNER
	)


static func evaluate_advantage(elapsed_seconds: float, possession_lost: bool) -> int:
	## Retain advantage briefly; recall on lost possession after 600 ms,
	## or let play continue after 3.5 s.
	var elapsed := maxf(0.0, elapsed_seconds)
	if elapsed > ADVANTAGE_EXPIRES_AFTER:
		return AdvantageDecision.PLAYED_OUT
	if elapsed > ADVANTAGE_RECALL_AFTER and possession_lost:
		return AdvantageDecision.RECALL_FOUL
	return AdvantageDecision.CONTINUE
