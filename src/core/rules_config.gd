class_name RulesConfig
extends RefCounted
## 山西扣点（朔州版）规则配置：固定四人、136 张、起始 10000 分、无赤宝牌、无吃。

var match_mode: String = "4p_east"   # "4p_single"（一局）/ "4p_east"（四局）/ "4p_south"（八局）
var player_count: int = 4
var starting_points: int = 10000
var kuitan_allowed: bool = false
var aka_dora_enabled: bool = false
var abortive_draws_enabled: bool = false
var bust_ends_match: bool = false
var shansi_rules: Dictionary = {}

static func from_mode(mode: String) -> RulesConfig:
	var cfg := RulesConfig.new()
	cfg.shansi_rules = ShanxiRules.default_rules()
	# 兼容旧设置里的 3p_* / sanma 模式：统一按四人山西扣点处理
	var m := mode
	if m.begins_with("3p_"):
		m = "4p_" + m.substr(3)
	if m == "single" or m == "4p_single":
		m = "4p_single"
	elif m == "4p_south":
		m = "4p_south"
	else:
		m = "4p_east"
	cfg.match_mode = m
	cfg.player_count = 4
	cfg.starting_points = 10000
	return cfg

func is_sanma() -> bool:
	return false

func max_round_wind() -> int:
	# 0 = 只打东风圈（4 局）；1 = 东风 + 南风（8 局）
	return 1 if match_mode == "4p_south" else 0

func max_rounds_in_wind() -> int:
	if match_mode == "4p_single":
		return 1
	return 4