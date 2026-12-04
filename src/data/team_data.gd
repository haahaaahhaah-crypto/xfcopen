class_name TeamData
extends RefCounted
## A club: name, kit, formation and an eleven-player starting squad.
## players[0] is the goalkeeper; players[1..10] fill the outfield formation slots.

var id: int = 0
var source_id: int = 0
var name: String = "Team"
var short: String = "TEA"
var country: String = ""
var competition: String = ""
var color1: Color = Color(0.85, 0.1, 0.1)
var color2: Color = Color(1, 1, 1)
var formation: String = "4-4-2"
var custom_slots: Array = [] # Optional imported [role, depth, width] entries.
var players: Array = []      # Starting XI: Array[PlayerData], size C.PLAYERS_PER_TEAM.
var reserves: Array = []     # Additional squad members; not fielded by the current match engine.

# Formation slots: [role, depth (-1 own goal .. +1 opponent goal), width (-1..1)]
const FORMATIONS := {
	"4-4-2": [
		["DEF", -0.72, -0.78], ["DEF", -0.74, -0.28], ["DEF", -0.74, 0.28], ["DEF", -0.72, 0.78],
		["MID", -0.25, -0.82], ["MID", -0.16, -0.28], ["MID", -0.16, 0.28], ["MID", -0.25, 0.82],
		["FWD", 0.40, -0.32], ["FWD", 0.40, 0.32],
	],
	"4-3-3": [
		["DEF", -0.72, -0.78], ["DEF", -0.74, -0.28], ["DEF", -0.74, 0.28], ["DEF", -0.72, 0.78],
		["MID", -0.20, -0.58], ["MID", -0.16, 0.0], ["MID", -0.20, 0.58],
		["FWD", 0.45, -0.68], ["FWD", 0.52, 0.0], ["FWD", 0.45, 0.68],
	],
	"4-3-3 Holding": [
		["DEF", -0.72, -0.78], ["DEF", -0.76, -0.28], ["DEF", -0.76, 0.28], ["DEF", -0.72, 0.78],
		["MID", -0.48, 0.0], ["MID", -0.14, -0.44], ["MID", -0.14, 0.44],
		["FWD", 0.45, -0.70], ["FWD", 0.54, 0.0], ["FWD", 0.45, 0.70],
	],
	"4-2-3-1": [
		["DEF", -0.72, -0.78], ["DEF", -0.74, -0.28], ["DEF", -0.74, 0.28], ["DEF", -0.72, 0.78],
		["MID", -0.34, -0.34], ["MID", -0.34, 0.34],
		["MID", 0.08, -0.68], ["MID", 0.12, 0.0], ["MID", 0.08, 0.68],
		["FWD", 0.50, 0.0],
	],
	"3-5-2": [
		["DEF", -0.70, -0.65], ["DEF", -0.75, 0.0], ["DEF", -0.70, 0.65],
		["MID", -0.24, -0.84], ["MID", -0.12, -0.42], ["MID", -0.10, 0.0], ["MID", -0.12, 0.42], ["MID", -0.24, 0.84],
		["FWD", 0.42, -0.32], ["FWD", 0.42, 0.32],
	],
	"5-3-2": [
		["DEF", -0.74, -0.84], ["DEF", -0.76, -0.45], ["DEF", -0.78, 0.0], ["DEF", -0.76, 0.45], ["DEF", -0.74, 0.84],
		["MID", -0.18, -0.58], ["MID", -0.12, 0.0], ["MID", -0.18, 0.58],
		["FWD", 0.42, -0.32], ["FWD", 0.42, 0.32],
	],
}
const FORMATION_ORDER := ["4-4-2", "4-3-3", "4-3-3 Holding", "4-2-3-1", "3-5-2", "5-3-2"]


func slots() -> Array:
	if custom_slots.size() == C.OUTFIELD_PER_TEAM:
		return custom_slots
	return FORMATIONS.get(formation, FORMATIONS["4-4-2"])


func role_of(index: int) -> String:
	if index <= 0:
		return "GK"
	var formation_slots := slots()
	return str(formation_slots[clampi(index - 1, 0, formation_slots.size() - 1)][0])


func rating() -> float:
	## Average role-weighted rating, 1..20
	if players.is_empty():
		return 1.0
	var total := 0.0
	for i in players.size():
		var w := 1.3 if i == 0 else 1.0
		total += (players[i] as PlayerData).overall(role_of(i)) * w
	return total / (players.size() + 0.3)


func stars() -> float:
	## 0.5 .. 5 stars in half steps
	var r := (rating() - 2.0) / 15.0 * 5.0
	return clampf(roundf(r * 2.0) / 2.0, 0.5, 5.0)


func to_dict() -> Dictionary:
	var ps: Array = []
	var bench: Array = []
	for p in players:
		ps.append((p as PlayerData).to_dict())
	for p in reserves:
		bench.append((p as PlayerData).to_dict())
	return {
		"id": id, "source_id": source_id, "name": name, "short": short,
		"country": country, "competition": competition,
		"color1": color1.to_html(false), "color2": color2.to_html(false),
		"formation": formation, "custom_slots": custom_slots.duplicate(true),
		"players": ps, "reserves": bench,
	}


static func from_dict(d: Dictionary) -> TeamData:
	var t := TeamData.new()
	t.id = int(d.get("id", 0))
	t.source_id = int(d.get("source_id", 0))
	t.name = str(d.get("name", "Team"))
	t.short = str(d.get("short", t.name.substr(0, 3).to_upper()))
	t.country = str(d.get("country", ""))
	t.competition = str(d.get("competition", ""))
	t.color1 = Color.from_string(str(d.get("color1", "cc2222")), Color.RED)
	t.color2 = Color.from_string(str(d.get("color2", "ffffff")), Color.WHITE)
	t.formation = str(d.get("formation", "4-4-2"))
	if not FORMATIONS.has(t.formation):
		# Old career saves used small-sided formations; retain their existing players and
		# move them into a standard full-size formation when they are loaded.
		t.formation = "4-4-2"
	var slots: Array = d.get("custom_slots", [])
	if slots.size() == C.OUTFIELD_PER_TEAM:
		t.custom_slots = slots.duplicate(true)
	for pd in d.get("players", []):
		var player := PlayerData.from_dict(pd)
		if t.players.size() < C.PLAYERS_PER_TEAM:
			t.players.append(player)
		else:
			t.reserves.append(player)
	for pd in d.get("reserves", []):
		t.reserves.append(PlayerData.from_dict(pd))
	while t.players.size() < C.PLAYERS_PER_TEAM:
		var p := PlayerData.new()
		p.name = "Reserve %02d" % (t.players.size() + 1)
		p.number = t.players.size() + 1
		t.players.append(p)
	return t


func clone() -> TeamData:
	return TeamData.from_dict(to_dict())
