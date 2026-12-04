extends RefCounted
## Career: schedule, tables, playoffs, promotion/relegation, upgrades, save/load.

var runner


func _new() -> Career:
	return Career.create(77)


func test_structure() -> void:
	var c := _new()
	runner.check(c.teams.size() == 64, "64 teams")
	for d in Career.DIVS:
		runner.check(c.divisions[d].size() == 16, "16 per division")
	runner.check(c.user_div() == 3, "user starts in Division 4")
	runner.check(c.user().rating() < c.team(c.divisions[0][0]).rating(), "user weaker than a Division 1 club")
	for team in c.teams:
		runner.check((team as TeamData).players.size() == C.PLAYERS_PER_TEAM, "every club has an eleven-player squad")


func test_legacy_small_squad_expands_when_loaded() -> void:
	var legacy_player := PlayerData.from_dict({"name": "Legacy"})
	runner.check(
		is_equal_approx(legacy_player.stamina, 0.55),
		"older saves receive a neutral stamina default"
	)
	var original := TeamFactory.quick_pair(78)[0] as TeamData
	var old_data := original.to_dict()
	old_data["formation"] = "2-2-1"
	old_data["players"] = old_data["players"].slice(0, 6)
	var migrated := TeamData.from_dict(old_data)
	runner.check(migrated.players.size() == C.PLAYERS_PER_TEAM, "older six-player saves expand to eleven")
	runner.check((migrated.players[0] as PlayerData).name == (original.players[0] as PlayerData).name, "existing players are preserved")
	runner.check(migrated.formation == "4-4-2", "old small-sided formation maps to the default full-size formation")


func test_league_soccer_pack_imports_all_eight_full_rosters() -> void:
	var clubs := LeagueSoccerPack.teams()
	var expected := ["Ajax", "Arsenal", "FC Barcelona", "Bayern Munich", "Borussia Dortmund", "Manchester United", "PSV Eindhoven", "Real Madrid"]
	runner.check(clubs.size() == expected.size(), "eight source clubs")
	var first_player := (clubs[0] as TeamData).players[0] as PlayerData
	runner.check(
		not is_equal_approx(first_player.stamina, 0.55),
		"source stamina profile is imported instead of using the neutral default"
	)
	for i in mini(clubs.size(), expected.size()):
		var club := clubs[i] as TeamData
		runner.check(club.name == expected[i], "source club order and name: %s" % club.name)
		runner.check(not club.country.is_empty() and not club.competition.is_empty(), "competition metadata retained")
		runner.check(club.players.size() == C.PLAYERS_PER_TEAM, "%s has an eleven-player starting lineup" % club.name)
		runner.check(club.reserves.size() == 7, "%s retains all seven reserves" % club.name)
		runner.check(club.custom_slots.size() == C.OUTFIELD_PER_TEAM, "%s keeps its source formation positions" % club.name)
		runner.check(club.rating() >= 13.0, "%s maps into a competitive top-division rating" % club.name)
		for player in club.players + club.reserves:
			var pd := player as PlayerData
			runner.check(pd.source_id > 0 and not pd.source_role.is_empty(), "source player metadata retained")
			runner.check(pd.age > 0 and pd.height_m > 0.0 and pd.weight_kg > 0.0, "source physical details retained")
			runner.check(
				pd.stamina >= 0.01 and pd.stamina <= 1.0,
				"source stamina maps to a normalized value"
			)
			for stat in C.STAT_KEYS:
				runner.check(pd.stat(stat) >= C.STAT_MIN and pd.stat(stat) <= C.STAT_MAX, "mapped %s attribute is in range" % stat)
		var restored := TeamData.from_dict(JSON.parse_string(JSON.stringify(club.to_dict())))
		runner.check(restored.reserves.size() == 7, "reserve roster survives save/load")
		runner.check(restored.custom_slots.size() == C.OUTFIELD_PER_TEAM, "imported formation survives save/load")
		runner.check(restored.competition == club.competition and restored.source_id == club.source_id, "source club metadata survives save/load")
		var restored_stamina := (restored.players[0] as PlayerData).stamina
		var source_stamina := (club.players[0] as PlayerData).stamina
		runner.check(is_equal_approx(restored_stamina, source_stamina), "stamina survives save/load")


func test_league_soccer_career_preset_fills_the_pyramid() -> void:
	var league := LeagueSoccerPack.make_career_league(8321)
	runner.check(league.has("teams") and league.has("divisions"), "classic preset returns a career league")
	if not league.has("teams"):
		return
	var c := Career.create(8321, {}, league)
	runner.check(c.teams.size() == 64, "classic preset fills 64 career slots")
	var classic_count := 0
	for t in c.teams:
		var club := t as TeamData
		if club.source_id > 0:
			classic_count += 1
			runner.check(c.divisions[0].has(club.id), "source clubs join Division 1")
	runner.check(classic_count == 8, "all eight source clubs are in the career pyramid")
	runner.check(c.user_div() == Career.DIVS - 1 and c.user().source_id == 0, "career still starts with a generated Division 4 club")
	for d in Career.DIVS:
		runner.check(c.divisions[d].size() == Career.PER_DIV, "classic preset keeps division %d at 16 clubs" % (d + 1))


func test_league_soccer_csv_roundtrip_keeps_source_squads() -> void:
	var league := LeagueSoccerPack.make_career_league(836)
	if not league.has("teams"):
		runner.check(false, "classic career exists for CSV roundtrip")
		return
	var first_source_team := league["teams"][0] as TeamData
	var dir := OS.get_user_data_dir().path_join("league-soccer-csv-roundtrip")
	DirAccess.make_dir_recursive_absolute(dir)
	var export_path := LeagueIO.export_league(league["teams"], league["divisions"], dir)
	runner.check(export_path != "", "classic career exports to CSV")
	var restored := LeagueIO.import_league(dir)
	runner.check(restored.has("teams"), "classic career CSV imports: %s" % restored.get("error", ""))
	if restored.has("teams"):
		var ajax: TeamData = null
		for team in restored["teams"]:
			if (team as TeamData).source_id == 1:
				ajax = team as TeamData
				break
		runner.check(ajax != null, "source club identity survives CSV")
		if ajax != null:
			runner.check(ajax.reserves.size() == 7, "all reserves survive CSV")
			runner.check(ajax.custom_slots.size() == C.OUTFIELD_PER_TEAM, "custom formation survives CSV")
			runner.check((ajax.players[0] as PlayerData).age > 0, "source player details survive CSV")
			var csv_stamina := (ajax.players[0] as PlayerData).stamina
			var original_stamina := (first_source_team.players[0] as PlayerData).stamina
			runner.check(
				is_equal_approx(csv_stamina, original_stamina),
				"stamina survives CSV export/import"
			)
	DirAccess.remove_absolute(dir.path_join("teams.csv"))
	DirAccess.remove_absolute(dir.path_join("players.csv"))
	DirAccess.remove_absolute(dir)


func test_round_robin_complete() -> void:
	var c := _new()
	for d in Career.DIVS:
		var seen := {}
		for r in Career.ROUNDS:
			var in_round := {}
			for g in c.fixtures[d][r]:
				runner.check(not in_round.has(g[0]) and not in_round.has(g[1]), "team twice in a round")
				in_round[g[0]] = true
				in_round[g[1]] = true
				var key := "%d-%d" % [mini(g[0], g[1]), maxi(g[0], g[1])]
				runner.check(not seen.has(key), "pair repeated " + key)
				seen[key] = true
		runner.check(seen.size() == 120, "every pair once, got %d" % seen.size())


func _play_user(c: Career, gf: int, ga: int) -> void:
	var fx := c.next_user_fixture()
	var home: bool = fx[0] == c.user_team
	c.record_user_match({"score": [gf, ga] if home else [ga, gf]})


func test_full_season_flow() -> void:
	var c := _new()
	var guard := 0
	while c.phase != "offseason" and guard < 40:
		if c.next_user_fixture().is_empty():
			c.skip_without_user()
		else:
			_play_user(c, 3, 0)
		guard += 1
	runner.check(c.phase == "offseason", "season ended, phase " + c.phase)
	var tb: Dictionary = c.table[0]
	for tid in tb:
		runner.check(tb[tid]["p"] == 15, "15 games each")
	runner.check(c.history.size() == 1, "history entry")
	# winning every game: champions of Division 4 playoffs -> promoted
	runner.check(c.user_div() == 2, "user promoted to Division 3, now in %d" % (c.user_div() + 1))
	for d in Career.DIVS:
		runner.check(c.divisions[d].size() == 16, "division sizes stay 16")
	c.next_season()
	runner.check(c.phase == "league" and c.matchday == 0 and c.season == 2, "new season")


func test_losing_everything_keeps_user_in_div4() -> void:
	var c := _new()
	var guard := 0
	while c.phase != "offseason" and guard < 40:
		if c.next_user_fixture().is_empty():
			c.skip_without_user()
		else:
			_play_user(c, 0, 4)
		guard += 1
	runner.check(c.user_div() == 3, "still Division 4")
	runner.check(c.standings(3)[15] == c.user_team or c.user_div() == 3, "bottom")


func test_upgrades() -> void:
	var c := _new()
	var before: int = (c.user().players[5] as PlayerData).stat("sht")
	c.apply_upgrades(["", "", "", "", "", "sht"], 3)
	runner.check((c.user().players[5] as PlayerData).stat("sht") == mini(before + 3, 20), "stat +3")
	var s := c._award(4, 0, c.divisions[0][0])
	runner.check(s["level"] >= 3, "big win vs strong team gives a high level: %s" % s)
	var s2 := c._award(0, 3, c.divisions[3][0])
	runner.check(s2["level"] == 0, "defeat gives nothing")


func test_save_load_roundtrip() -> void:
	var c := _new()
	_play_user(c, 2, 1)
	var d := c.to_dict()
	var txt := JSON.stringify(d)
	var c2 := Career.from_dict(JSON.parse_string(txt))
	runner.check(c2.matchday == c.matchday and c2.user_team == c.user_team, "basic fields")
	runner.check(c2.standings(3) == c.standings(3), "same table")
	runner.check(c2.user().name == c.user().name, "team")
	runner.check(c2.next_user_fixture() == c.next_user_fixture(), "same next fixture")
	_play_user(c2, 1, 1)
	runner.check(c2.matchday == c.matchday + 1, "continues")


func test_many_seasons_stay_consistent() -> void:
	var c := _new()
	for season in 4:
		var guard := 0
		while c.phase != "offseason" and guard < 40:
			if c.next_user_fixture().is_empty():
				c.skip_without_user()
			else:
				_play_user(c, 2, 1)
				c.apply_upgrades([], c.last_summary.get("level", 0))
			guard += 1
		c.next_season()
	var all := {}
	for d in Career.DIVS:
		for tid in c.divisions[d]:
			runner.check(not all.has(tid), "team in two divisions")
			all[tid] = true
	runner.check(all.size() == 64, "all teams placed")
	print("    after 4 seasons user in %s, rating %.1f" % [Career.div_name(c.user_div()), c.user().rating()])
	runner.check(c.user_div() <= 1, "steady winner should climb")
