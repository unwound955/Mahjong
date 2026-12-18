extends Node
## Shared match configuration passed from Title Screen / LAN Lobby to Table Scene.

var player_character_id: String = "roxy"
var player_character_skin: String = ""
var opponent_character_ids: Array[String] = ["sylphy", "eris", "sakiko"]
var ai_difficulty: String = "normal"   # "easy", "normal", "hard", "master"
var match_mode: String = "4p_east"     # "4p_east", "4p_south", "3p_east", "3p_south", "4p_single", "3p_single"
var aka_dora_enabled: bool = true
var kuitan_allowed: bool = true

# LAN multiplayer session metadata
var is_lan_match: bool = false
var is_lan_host: bool = false
var local_seat: int = 0
var lan_seat_char_ids: Array[String] = []
var lan_seat_names: Array[String] = []
var lan_seat_is_human: Array[bool] = []

func sync_from_settings_for_solo() -> void:
	is_lan_match = false
	is_lan_host = false
	local_seat = 0
	if CharacterRegistry != null and CharacterRegistry.get_character(Settings.player_character_id) == null:
		var def_p := CharacterRegistry.get_default_character()
		if def_p != null:
			Settings.player_character_id = def_p.id
	player_character_id = Settings.player_character_id
	player_character_skin = Settings.get_character_skin(player_character_id)
	ai_difficulty = Settings.ai_difficulty
	match_mode = Settings.normalize_match_mode(Settings.match_mode)
	aka_dora_enabled = Settings.aka_dora_enabled
	kuitan_allowed = Settings.kuitan_allowed
	lan_seat_char_ids.clear()
	lan_seat_names.clear()
	lan_seat_is_human.clear()

func build_rules_config() -> RulesConfig:
	var cfg := RulesConfig.from_mode(match_mode)
	cfg.aka_dora_enabled = false
	cfg.kuitan_allowed = false
	return cfg

func get_player_count() -> int:
	return 4

func build_seat_characters() -> Array[CharacterProfile]:
	var count := get_player_count()
	var profiles: Array[CharacterProfile] = []
	if is_lan_match and lan_seat_char_ids.size() >= count:
		for i in range(count):
			var p := CharacterRegistry.resolve_character(lan_seat_char_ids[i])
			if p == null:
				p = CharacterRegistry.get_default_character()
			profiles.append(p)
		return profiles

	var player_prof := CharacterRegistry.resolve_character(player_character_id, player_character_skin)
	if player_prof == null:
		player_prof = CharacterRegistry.get_default_character()
	profiles.append(player_prof)

	var pool: Array[CharacterProfile] = []
	for p in CharacterRegistry.get_all_characters():
		if p.id != player_prof.id:
			var ai_skin := Settings.get_character_skin(p.id)
			pool.append(p.resolve_skin(ai_skin))
	if pool.size() > 1:
		pool.shuffle()
	var idx := 0
	while profiles.size() < count:
		if pool.is_empty():
			profiles.append(player_prof)
		else:
			profiles.append(pool[idx % pool.size()])
			idx += 1
	return profiles
