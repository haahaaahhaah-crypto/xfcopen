class_name MatchSetup
extends Screen
## Exhibition / practice setup: teams, who controls which side, length, difficulty, camera.

var practice := false
var teams: Array = []
var home_i := 0
var away_i := 1
var assign := {}          # device -> 0 CPU, 1 home, 2 away
var length_i := 1
var diff_i := 1
var cam_i := 0
var roleplay := false
var home_info: Label
var away_info: Label
var roster_dialog: AcceptDialog

const LENGTHS := [120.0, 180.0, 300.0, 600.0]
const LENGTH_NAMES := ["2 min", "3 min", "5 min", "10 min"]
const DIFFS := ["Easy", "Normal", "Hard", "Pro"]


func _ready() -> void:
	base("Practice" if practice else "Exhibition", "the opposition only fields a keeper" if practice else "", 760.0)
	teams = Game.exhibition_teams()
	if Game.career:
		teams.insert(0, Game.career.user())
	away_i = mini(1, teams.size() - 1)
	length_i = maxi(0, LENGTHS.find(float(Game.settings.get("length", 180))))
	diff_i = int(Game.settings.get("difficulty", 1))
	cam_i = int(Game.settings.get("camera", 0))
	var names: Array = []
	for t in teams:
		names.append((t as TeamData).name)
	var row := Screen.hbox(30)
	content.add_child(row)
	var left := VBoxContainer.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(left)
	left.add_child(Screen.cycler("Home", names, home_i, func(i):
		home_i = i
		_refresh()))
	home_info = UiTheme.label("", 18, UiTheme.MUTED)
	home_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	left.add_child(home_info)
	left.add_child(UiTheme.button("View squad", func(): _show_squad(home_i), 180))
	if not practice:
		var right := VBoxContainer.new()
		right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(right)
		right.add_child(Screen.cycler("Away", names, away_i, func(i):
			away_i = i
			_refresh()))
		away_info = UiTheme.label("", 18, UiTheme.MUTED)
		away_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		right.add_child(away_info)
		right.add_child(UiTheme.button("View squad", func(): _show_squad(away_i), 180))
	content.add_child(Screen.section("Controllers"))
	var devs := InputRouter.connected_devices()
	for dev in devs:
		assign[dev] = 1 if dev == InputRouter.default_device() else 0
		var sides := ["CPU", "Home"] if practice else ["CPU", "Home", "Away"]
		content.add_child(Screen.cycler(InputRouter.device_label(dev), sides, assign[dev], func(i): assign[dev] = i))
	content.add_child(Screen.section("Match"))
	if not practice:
		content.add_child(Screen.cycler("Length", LENGTH_NAMES, length_i, func(i): length_i = i))
		content.add_child(Screen.cycler("Difficulty", DIFFS, diff_i, func(i): diff_i = i))
	content.add_child(Screen.cycler("Camera", CameraRig.NAMES, cam_i, func(i): cam_i = i))
	content.add_child(Screen.cycler("Mode", ["Team (switch players)", "Role-play (one player)"], 0, func(i): roleplay = i == 1))
	footer.add_child(UiTheme.primary(UiTheme.button("Kick off", _start, 260)))
	footer.add_child(UiTheme.button("Back", back, 200))
	_refresh()
	focus_first()


func _refresh() -> void:
	var h: TeamData = teams[home_i]
	home_info.text = "%s  %s  rating %.1f\n%s" % [UiTheme.stars_text(h.stars()), h.formation, h.rating(), _team_origin(h)]
	if away_info:
		var a: TeamData = teams[away_i]
		away_info.text = "%s  %s  rating %.1f\n%s" % [UiTheme.stars_text(a.stars()), a.formation, a.rating(), _team_origin(a)]


func _team_origin(team: TeamData) -> String:
	if team.competition.is_empty():
		return "OpenPitchbox clubs"
	return team.competition + (" · " + team.country if not team.country.is_empty() else "")


func _show_squad(index: int) -> void:
	var team: TeamData = teams[index]
	var lines: Array[String] = ["%s · %s" % [team.competition, team.country] if not team.competition.is_empty() else "OpenPitchbox squad", "", "STARTING XI"]
	for i in team.players.size():
		lines.append(_player_line(team.players[i] as PlayerData, team.role_of(i)))
	if not team.reserves.is_empty():
		lines.append("")
		lines.append("RESERVES · not fielded in the current match engine")
		for player in team.reserves:
			lines.append(_player_line(player as PlayerData, "SUB"))
	if roster_dialog == null:
		roster_dialog = AcceptDialog.new()
		roster_dialog.ok_button_text = "Close"
		add_child(roster_dialog)
	roster_dialog.title = team.name + " · Squad"
	roster_dialog.dialog_text = "\n".join(lines)
	roster_dialog.popup_centered(Vector2i(760, 540))


func _player_line(player: PlayerData, role: String) -> String:
	var details: Array[String] = []
	if not player.source_role.is_empty():
		details.append(player.source_role)
	if player.age > 0:
		details.append("age %d" % player.age)
	if player.height_m > 0.0:
		details.append("%.2f m" % player.height_m)
	if player.weight_kg > 0.0:
		details.append("%.0f kg" % player.weight_kg)
	var stats := "SPD %d · SHT %d · PAS %d · TKL %d · KEP %d · STA %d%%" % [
		player.stat("spd"), player.stat("sht"), player.stat("pas"), player.stat("tkl"),
		player.stat("kep"), roundi(player.stamina * 100.0),
	]
	var suffix := " · " + " · ".join(details) if not details.is_empty() else ""
	return "%02d  %s  %s%s  ·  %s" % [player.number, role, player.name, suffix, stats]


func _start() -> void:
	var humans: Array = []
	var id := 0
	for dev in assign:
		if assign[dev] > 0:
			humans.append({"id": id, "team": assign[dev] - 1, "device": dev})
			id += 1
	var home: TeamData = teams[home_i]
	var away: TeamData = teams[away_i] if not practice else teams[(home_i + 1) % teams.size()]
	if away == home:
		away = home.clone()
		away.name += " B"
	Game.settings["length"] = LENGTHS[length_i]
	Game.settings["difficulty"] = diff_i
	Game.settings["camera"] = cam_i
	Game.save_settings()
	var d := [diff_i, diff_i]
	for h in humans:
		d[h["team"]] = 1   # human teams get normal-level team-mates
	var cfg := {
		"teams": [home, away], "humans": humans, "length": 0.0 if practice else LENGTHS[length_i],
		"difficulty": d, "practice": practice, "roleplay": roleplay, "camera": cam_i, "seed": randi(),
		"replays": Game.settings.get("replays", true), "title": "Practice" if practice else "Exhibition",
	}
	var again := func(_r): Game.show_menu(MatchSetup.new() if not practice else _practice_screen())
	Game.play_match(cfg, again)


func _practice_screen() -> MatchSetup:
	var s := MatchSetup.new()
	s.practice = true
	return s
