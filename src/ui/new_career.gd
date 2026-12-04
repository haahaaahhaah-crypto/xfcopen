class_name NewCareer
extends Screen
## New career options: co-op controllers, difficulty, length, upgrades.

var slot := 0
var devices := {}
var diff_i := 1
var length_i := 1
var auto_up := false
var roleplay := false
var league_mode := 0
var league_note: Label


func _ready() -> void:
	base("New career", "you take over a struggling Division 4 club")
	content.add_child(Screen.section("Who plays (co-op on your team)"))
	for dev in InputRouter.connected_devices():
		devices[dev] = dev == InputRouter.default_device()
		content.add_child(Screen.cycler(InputRouter.device_label(dev), ["Off", "Playing"], 1 if devices[dev] else 0, func(i): devices[dev] = i == 1))
	content.add_child(Screen.section("Rules"))
	content.add_child(Screen.cycler("Difficulty", MatchSetup.DIFFS, diff_i, func(i): diff_i = i))
	content.add_child(Screen.cycler("Match length", MatchSetup.LENGTH_NAMES, length_i, func(i): length_i = i))
	content.add_child(Screen.cycler("Player upgrades", ["Choose myself", "Automatic"], 0, func(i): auto_up = i == 1))
	content.add_child(Screen.cycler("Mode", ["Team (switch players)", "Role-play (one player)"], 0, func(i): roleplay = i == 1))
	var league_options := ["OpenPitchbox · generated clubs", "League-Soccer · classic roster pack"]
	if LeagueIO.has_league():
		league_options.append("Custom CSV league")
	content.add_child(Screen.cycler("League", league_options, league_mode, func(i):
		league_mode = i
		_refresh_league_note()))
	league_note = UiTheme.label("", 17, UiTheme.MUTED)
	content.add_child(league_note)
	_refresh_league_note()
	footer.add_child(UiTheme.primary(UiTheme.button("Start", _create, 240)))
	footer.add_child(UiTheme.button("Back", func(): Game.show_menu(CareerSlots.new()), 200))
	focus_first()


func _refresh_league_note() -> void:
	if league_note == null:
		return
	match league_mode:
		0:
			league_note.text = "64 procedurally generated clubs in the standard four-division career."
		1:
			league_note.text = "Eight classic clubs and 144 source player profiles join Division 1; the other 56 clubs are generated."
		_:
			league_note.text = "Uses the 64-club teams.csv / players.csv league from Options."


func _create() -> void:
	var devs: Array = []
	for d in devices:
		if devices[d]:
			devs.append(d)
	if devs.is_empty():
		devs = [InputRouter.default_device()]
	var opts := {"length": MatchSetup.LENGTHS[length_i], "difficulty": diff_i, "devices": devs,
		"auto_upgrade": auto_up, "roleplay": roleplay}
	var seed := randi()
	var league := {}
	if league_mode == 1:
		league = LeagueSoccerPack.make_career_league(seed)
	elif league_mode == 2:
		league = LeagueIO.import_league()
		if league.has("error"):
			league = {}
	var c := Career.create(seed, opts, league)
	Game.career = c
	Game.career_slot = slot
	Game.save_career()
	var ed := TeamEditor.new()
	ed.team = c.user()
	ed.first_time = true
	Game.show_menu(ed)


func back() -> void:
	Game.show_menu(CareerSlots.new())
