class_name Table3DViewPixel
extends TextureRect
## True Native-Resolution (up to 4K 3576x2012 MSAA 4X + 16X Anisotropic + 512x704 Vector Tiles)
## 3D Perspective Mahjong Table styled after 3.jpg.
## Uses TextureRect + standalone SubViewport (NOT SubViewportContainer stretch=true, which forces 960x540!).

const TILE_W := 0.42
const TILE_D := 0.58
const TILE_H := 0.24
const TILE_CORNER_R := 0.056

# Matched 1:1 to HD table footprint (felt 5.32, crest 5.58, outer 6.32)
const TABLE_FELT_HALF := 5.32
const TABLE_FELT_CHAMFER := 0.52
const TABLE_FELT_RADIUS := 0.34
const WOOD_CREST_OFFSET := 0.26
const WOOD_OUTER_OFFSET := 1.00
const COMPASS_HALF := 1.37
const COMPASS_CHAMFER := 0.30
const COMPASS_RADIUS := 0.10

var _viewport: SubViewport
var _world: Node3D
var _camera: Camera3D

var _compass_vp: SubViewport
var _compass_round_lbl: Label
var _compass_rem_lbl: Label
var _compass_honba_lbl: Label
var _compass_score_lbls: Array[Label] = []
var _compass_arrows: Array[Label] = []
var _compass_active_bars: Array[ColorRect] = []
var _compass_riichi_sticks: Array[MeshInstance3D] = []

var _river_root: Node3D
var _meld_root: Node3D
var _opp_hand_root: Node3D
var _wall_root: Node3D
var _hl_collar_root: Node3D
var _neon_tube_mat: StandardMaterial3D

var _tile_mesh: ArrayMesh
var _hl_collar_mesh: ArrayMesh
var _mat_ivory: StandardMaterial3D
var _mat_jade_side: StandardMaterial3D
var _mat_jade_back: StandardMaterial3D
var _mat_shadow: ShaderMaterial
var _mat_hl_collar: StandardMaterial3D
var _mat_last_collar: StandardMaterial3D
var _mat_last_marker: StandardMaterial3D
var _last_marker_mesh: CylinderMesh
var _shadow_unit_quad: QuadMesh
var _face_mat_cache: Dictionary = {}       # code -> StandardMaterial3D (normal)
var _face_last_mat_cache: Dictionary = {}  # code -> StandardMaterial3D (last discard)

var _highlightable_tiles: Array[Dictionary] = []
var _current_hl_type: int = -1
var _anim_time: float = 0.0
var _riichi_pulse: bool = false
var _prev_last_discard_key: String = ""
var _prev_riichi: Array[bool] = [false, false, false, false]

func _ready() -> void:
	position = Vector2.ZERO
	size = Vector2(960, 540)
	expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	stretch_mode = TextureRect.STRETCH_SCALE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	_viewport = SubViewport.new()
	_viewport.size = _compute_native_vp_size()
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport.msaa_3d = MobileProfile.msaa_3d(Viewport.MSAA_2X)
	_viewport.anisotropic_filtering_level = MobileProfile.anisotropy(Viewport.ANISOTROPY_16X)
	_viewport.use_debanding = MobileProfile.use_debanding()
	_viewport.own_world_3d = true
	add_child(_viewport)
	texture = _viewport.get_texture()
	get_tree().root.size_changed.connect(_on_root_size_changed)

	_world = Node3D.new()
	_viewport.add_child(_world)

	_init_shared_materials()
	_tile_mesh = _build_tile_block_mesh(TILE_W, TILE_H, TILE_D)
	_hl_collar_mesh = _build_highlight_collar_mesh(TILE_W + 0.06, TILE_D + 0.06, 0.042)
	_last_marker_mesh = CylinderMesh.new()
	_last_marker_mesh.top_radius = 0.15
	_last_marker_mesh.bottom_radius = 0.0
	_last_marker_mesh.height = 0.24
	_last_marker_mesh.radial_segments = 4
	_last_marker_mesh.rings = 1

	_build_environment_and_camera()
	_build_table_geometry()
	_build_compass_3d()

	_wall_root = Node3D.new()
	_world.add_child(_wall_root)
	_opp_hand_root = Node3D.new()
	_world.add_child(_opp_hand_root)
	_river_root = Node3D.new()
	_world.add_child(_river_root)
	_meld_root = Node3D.new()
	_world.add_child(_meld_root)
	_hl_collar_root = Node3D.new()
	_world.add_child(_hl_collar_root)
	if not Settings.tile_back_color_changed.is_connected(_apply_tile_back_color):
		Settings.tile_back_color_changed.connect(_apply_tile_back_color)

func _exit_tree() -> void:
	if Settings != null and Settings.tile_back_color_changed.is_connected(_apply_tile_back_color):
		Settings.tile_back_color_changed.disconnect(_apply_tile_back_color)

func _apply_tile_back_color(color_id: String = "") -> void:
	if _mat_jade_side != null:
		var side_c := TileAtlas.get_3d_side_color(color_id)
		_mat_jade_side.albedo_texture = _build_side_pixel_tex(
			side_c, side_c.lightened(0.18), side_c.darkened(0.28), false, true
		)
	if _mat_jade_back != null:
		_mat_jade_back.albedo_texture = TileAtlas.get_hd_back_tex(color_id)

func _compute_native_vp_size() -> Vector2i:
	# 桌面 1440x810；移动端降档到 1152x648 省电，像素风格不变
	return MobileProfile.pixel_3d_size()

func _on_root_size_changed() -> void:
	if _viewport != null:
		_viewport.size = _compute_native_vp_size()

func _process(delta: float) -> void:
	_anim_time += delta
	if _neon_tube_mat != null:
		if _riichi_pulse:
			var p := 1.0 + 0.35 * sin(_anim_time * 6.0)
			_neon_tube_mat.albedo_color = Color(1.0, 0.72, 0.72) * p
		else:
			var p := 0.96 + 0.08 * sin(_anim_time * 2.0)
			_neon_tube_mat.albedo_color = Color(p, p, p)

func _build_side_pixel_tex(base_col: Color, top_col: Color, bot_col: Color, rim_top: bool, rim_bot: bool) -> ImageTexture:
	# 56x16 Hi-Bit pixel sidewall texture with crisp corner seam lines & top/bottom pixel outlines
	var w := 56
	var h := 16
	var im := Image.create(w, h, false, Image.FORMAT_RGB8)
	var seam_cols := [5, 6, 19, 20, 33, 34, 47, 48]
	for y in range(h):
		for x in range(w):
			var c := base_col
			if y < 3:
				c = top_col
			elif y > h - 4:
				c = bot_col
			if (rim_top and y == 0) or (rim_bot and y == h - 1):
				c = Color("#161d29")
			elif x in seam_cols:
				c = c.darkened(0.45)
			im.set_pixel(x, y, c)
	return ImageTexture.create_from_image(im)

func _init_shared_materials() -> void:
	_mat_ivory = StandardMaterial3D.new()
	_mat_ivory.albedo_texture = _build_side_pixel_tex(
		Color("#e5dcc5"), Color("#f8f2e2"), Color("#cfc2a4"), true, false
	)
	_mat_ivory.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	_mat_ivory.roughness = 0.65
	_mat_ivory.metallic = 0.02

	_mat_jade_side = StandardMaterial3D.new()
	var side_c := TileAtlas.get_3d_side_color()
	_mat_jade_side.albedo_texture = _build_side_pixel_tex(
		side_c, side_c.lightened(0.18), side_c.darkened(0.28), false, true
	)
	_mat_jade_side.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	_mat_jade_side.roughness = 0.50
	_mat_jade_side.metallic = 0.04

	_mat_jade_back = StandardMaterial3D.new()
	_mat_jade_back.albedo_texture = TileAtlas.get_hd_back_tex()
	_mat_jade_back.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS_ANISOTROPIC
	_mat_jade_back.roughness = 0.48
	_mat_jade_back.metallic = 0.05

	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, depth_draw_never, cull_disabled;
uniform float blur_w = 0.048;
uniform float corner_r = 0.045;
uniform float max_alpha = 0.28;
varying vec2 v_size;
varying vec2 v_pos;
void vertex() {
	v_size = vec2(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz));
	v_pos = (UV - vec2(0.5)) * v_size;
}
void fragment() {
	vec2 half_core = max(v_size * 0.5 - vec2(blur_w), vec2(0.01));
	float r = min(corner_r, min(half_core.x, half_core.y));
	vec2 q = abs(v_pos) - (half_core - vec2(r));
	float sdf = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
	float t = clamp(sdf / max(blur_w, 0.001), 0.0, 1.0);
	float falloff = 1.0 - smoothstep(0.0, 1.0, t);
	ALBEDO = vec3(0.006, 0.024, 0.014);
	ALPHA = falloff * falloff * max_alpha;
}
"""
	_mat_shadow = ShaderMaterial.new()
	_mat_shadow.shader = sh
	_mat_shadow.render_priority = -1

	_shadow_unit_quad = QuadMesh.new()
	_shadow_unit_quad.size = Vector2(1.0, 1.0)

	_mat_hl_collar = StandardMaterial3D.new()
	_mat_hl_collar.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mat_hl_collar.albedo_color = Color("#ffffff")
	_mat_hl_collar.emission_enabled = true
	_mat_hl_collar.emission = Color("#ffffff")
	_mat_hl_collar.emission_energy_multiplier = 1.15

	_mat_last_collar = StandardMaterial3D.new()
	_mat_last_collar.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mat_last_collar.albedo_color = Color("#ffd23f")
	_mat_last_collar.emission_enabled = true
	_mat_last_collar.emission = Color("#ffb300")
	_mat_last_collar.emission_energy_multiplier = 2.6

	_mat_last_marker = StandardMaterial3D.new()
	_mat_last_marker.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mat_last_marker.albedo_color = Color("#ffe066")
	_mat_last_marker.emission_enabled = true
	_mat_last_marker.emission = Color("#ff9d00")
	_mat_last_marker.emission_energy_multiplier = 3.0

func _get_face_mat(code: String, is_last: bool = false) -> StandardMaterial3D:
	var cache: Dictionary = _face_last_mat_cache if is_last else _face_mat_cache
	if cache.has(code):
		return cache[code]

	var mat := StandardMaterial3D.new()
	var tex := TileAtlas.get_hd_tex_by_code(code)
	mat.albedo_texture = tex
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS_ANISOTROPIC
	mat.roughness = 0.60
	mat.albedo_color = Color(0.95, 0.94, 0.92)
	if is_last:
		mat.albedo_color = Color(1.0, 0.95, 0.80)
		mat.emission_enabled = true
		mat.emission = Color(0.50, 0.36, 0.08)
		mat.emission_energy_multiplier = 0.72
	cache[code] = mat
	return mat

func _build_environment_and_camera() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("#0c0912")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("#e0e2e0")
	env.ambient_light_energy = 0.62
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.glow_enabled = false

	var we := WorldEnvironment.new()
	we.environment = env
	_world.add_child(we)

	# Warm overhead parlor lamp
	var key_light := DirectionalLight3D.new()
	key_light.light_color = Color("#ffeed6")
	key_light.light_energy = 1.02
	key_light.rotation_degrees = Vector3(-58.0, 18.0, 0.0)
	key_light.shadow_enabled = false
	_world.add_child(key_light)

	# Subtle warm central overhead pool light
	var overhead := OmniLight3D.new()
	overhead.light_color = Color("#ffefd6")
	overhead.light_energy = 1.65
	overhead.omni_range = 15.0
	overhead.position = Vector3(0.0, 6.2, -0.3)
	_world.add_child(overhead)

	# Camera matched to HD framing so tile visual size stays 1:1 consistent across styles
	_camera = Camera3D.new()
	_camera.fov = 39.5
	_camera.near = 0.5
	_camera.far = 60.0
	_camera.position = Vector3(0.0, 8.15, 9.25)
	_world.add_child(_camera)
	_camera.look_at(Vector3(0.0, -0.40, -0.20), Vector3.UP)

static func _bayer4(x: int, y: int) -> float:
	const M := [
		0.0, 8.0, 2.0, 10.0,
		12.0, 4.0, 14.0, 6.0,
		3.0, 11.0, 1.0, 9.0,
		15.0, 7.0, 13.0, 5.0,
	]
	return float(M[((y & 3) << 2) | (x & 3)]) / 16.0 - 0.5

static func _seg_dist(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var len_sq := ab.length_squared()
	if len_sq < 1e-8:
		return p.distance_to(a)
	var t := clampf((p - a).dot(ab) / len_sq, 0.0, 1.0)
	return p.distance_to(a + ab * t)

static func _octagon_sdf(px: float, pz: float, half_ext: float, chamfer: float, radius: float) -> float:
	# Exact 8-fold symmetric signed distance to a rounded square-octagon
	var u := maxf(absf(px), absf(pz))
	var v := minf(absf(px), absf(pz))
	var k_ext := 2.0 * half_ext - chamfer
	var hi := half_ext - radius
	var ki := k_ext - radius * 1.41421356
	var flat_half := ki - hi
	if u <= hi and (u + v) <= ki:
		var d_card := hi - u
		var d_diag := (ki - u - v) * 0.70710678
		return -minf(d_card, d_diag) - radius
	var p := Vector2(u, v)
	var a := Vector2(hi, 0.0)
	var b := Vector2(hi, flat_half)
	var c := Vector2(ki * 0.5, ki * 0.5)
	return minf(_seg_dist(p, a, b), _seg_dist(p, b, c)) - radius

static func _rrect_sdf(px: float, pz: float, hx: float, hz: float, r: float) -> float:
	var dx := absf(px) - (hx - r)
	var dz := absf(pz) - (hz - r)
	return Vector2(maxf(dx, 0.0), maxf(dz, 0.0)).length() + minf(maxf(dx, dz), 0.0) - r

func _build_rounded_shadow_tex() -> ImageTexture:
	var w := 64
	var h := 88
	var im := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in range(h):
		var pz := (float(y) + 0.5) / float(h) * 2.0 - 1.0
		for x in range(w):
			var px := (float(x) + 0.5) / float(w) * 2.0 - 1.0
			var d := _rrect_sdf(px, pz, 0.90, 0.90, 0.28)
			var a := clampf(1.0 - (d + 0.04) / 0.14, 0.0, 1.0) * 0.42
			im.set_pixel(x, y, Color(0.01, 0.03, 0.02, a))
	return ImageTexture.create_from_image(im)

func _build_rounded_rect_points(half_x: float, half_z: float, radius: float, segs_per_corner: int = 8) -> Array[Vector2]:
	var pts: Array[Vector2] = []
	var r := minf(radius, minf(half_x, half_z) * 0.95)
	var corners := [
		{"c": Vector2(half_x - r, half_z - r), "a0": 0.0, "a1": PI * 0.5},
		{"c": Vector2(-half_x + r, half_z - r), "a0": PI * 0.5, "a1": PI},
		{"c": Vector2(-half_x + r, -half_z + r), "a0": PI, "a1": PI * 1.5},
		{"c": Vector2(half_x - r, -half_z + r), "a0": PI * 1.5, "a1": PI * 2.0},
	]
	for cd in corners:
		var c: Vector2 = cd["c"]
		var a0: float = float(cd["a0"])
		var a1: float = float(cd["a1"])
		for i in range(segs_per_corner + 1):
			var t := float(i) / float(segs_per_corner)
			var ang := lerpf(a0, a1, t)
			pts.append(Vector2(c.x + cos(ang) * r, c.y + sin(ang) * r))
	return pts

func _build_rounded_octagon_points(half_ext: float, chamfer: float, radius: float, segs_per_corner: int = 8) -> Array[Vector2]:
	# Clockwise (viewed from +Y) perimeter points of a rounded square-like octagon
	var verts: Array[Vector2] = [
		Vector2(half_ext, half_ext - chamfer),
		Vector2(half_ext - chamfer, half_ext),
		Vector2(-half_ext + chamfer, half_ext),
		Vector2(-half_ext, half_ext - chamfer),
		Vector2(-half_ext, -half_ext + chamfer),
		Vector2(-half_ext + chamfer, -half_ext),
		Vector2(half_ext - chamfer, -half_ext),
		Vector2(half_ext, -half_ext + chamfer),
	]
	var d_tan := radius * tan(PI / 8.0)
	var pts: Array[Vector2] = []
	for k in range(8):
		var v_prev: Vector2 = verts[(k + 7) % 8]
		var v_cur: Vector2 = verts[k]
		var v_next: Vector2 = verts[(k + 1) % 8]
		var u_in := (v_cur - v_prev).normalized()
		var u_out := (v_next - v_cur).normalized()
		var p_start := v_cur - u_in * d_tan
		var p_end := v_cur + u_out * d_tan
		var n_in := Vector2(-u_in.y, u_in.x)
		var center := p_start + n_in * radius
		var a0 := atan2(p_start.y - center.y, p_start.x - center.x)
		var a1 := atan2(p_end.y - center.y, p_end.x - center.x)
		var da := wrapf(a1 - a0, 0.0, TAU)
		for i in range(segs_per_corner + 1):
			var ang := a0 + da * (float(i) / float(segs_per_corner))
			pts.append(Vector2(center.x + cos(ang) * radius, center.y + sin(ang) * radius))
	return pts

func _neon_gradient_color(p: Vector2, half_x: float) -> Color:
	var t := clampf((p.x / half_x) * 0.5 + 0.5, 0.0, 1.0)
	var s := smoothstep(0.28, 0.72, t)
	var cyan := Color(0.28, 0.94, 1.0)
	var amber := Color(1.0, 0.74, 0.34)
	return cyan.lerp(amber, s)

func _wood_depth_tint(p: Vector2, half_x: float, is_inner_wall: bool) -> Color:
	var depth_fade := clampf(1.0 - (maxf(0.0, -p.y / half_x)) * 0.24, 0.72, 1.0)
	var base := Color(depth_fade, depth_fade, depth_fade)
	if is_inner_wall and p.y <= 5.15:
		var neon_c := _neon_gradient_color(p, half_x)
		base = base.lerp(neon_c, 0.22)
	return base

func _build_wood_pixel_texture() -> ImageTexture:
	# 256x48 Hi-Bit pixel mahogany wood rail texture (nearest-filtered, quantized + Bayer dithered)
	var w := 256
	var h := 48
	var im := Image.create(w, h, false, Image.FORMAT_RGB8)
	var pal: Array[Color] = [
		Color("#0c0609"), # 0: outer/inner pixel dark outline
		Color("#1c0c0d"), # 1: deep shadow mahogany
		Color("#2d1413"), # 2: dark mahogany
		Color("#441f19"), # 3: mid mahogany
		Color("#5e2c21"), # 4: rich mahogany
		Color("#7a3d2b"), # 5: sunlit mahogany crown
	]
	for y in range(h):
		var v := float(y) / float(h - 1)
		for x in range(w):
			var d := _bayer4(x, y)
			var grain := sin(float(x) * 0.24 + sin(float(y) * 0.55) * 2.0) * 0.22 + sin(float(x) * 0.09) * 0.14
			var idx := 2
			if y == 0 or y == h - 1:
				idx = 0
			elif v < 0.21:
				# Inner vertical drop wall
				var shade := 1.45 + v * 3.0 + grain * 0.5 + d * 0.75
				idx = clampi(int(roundf(shade)), 1, 3)
			elif v < 0.36:
				# Inner sloped bevel catching overhead lamp
				var shade := 3.6 + (v - 0.21) * 6.0 + grain * 0.45 + d * 0.8
				idx = clampi(int(roundf(shade)), 3, 5)
			elif v < 0.78:
				# Main curved mahogany armrest crown
				var vt := (v - 0.36) / 0.42
				var crown := exp(-pow((vt - 0.26) / 0.34, 2.0))
				var shade := 1.85 + crown * 2.85 + grain * 0.65 + d * 0.90
				idx = clampi(int(roundf(shade)), 1, 5)
			else:
				# Outer apron skirt
				var vt := (v - 0.78) / 0.22
				var shade := 2.0 - vt * 1.15 + grain * 0.35 + d * 0.7
				idx = clampi(int(roundf(shade)), 1, 2)
			im.set_pixel(x, y, pal[idx])
	return ImageTexture.create_from_image(im)

func _build_rounded_wood_frame() -> void:
	# Rounded square-octagon mahogany rail with uniform concentric offset & pixel-art UV mapping
	var h_in := TABLE_FELT_HALF
	var c_in := TABLE_FELT_CHAMFER
	var r_in := TABLE_FELT_RADIUS
	var c_mid := c_in + WOOD_CREST_OFFSET * (2.0 - 1.41421356)
	var h_mid := h_in + WOOD_CREST_OFFSET
	var r_mid := r_in + WOOD_CREST_OFFSET
	var c_out := c_in + WOOD_OUTER_OFFSET * (2.0 - 1.41421356)
	var h_out := h_in + WOOD_OUTER_OFFSET
	var r_out := r_in + WOOD_OUTER_OFFSET

	var inner_pts := _build_rounded_octagon_points(h_in, c_in, r_in, 8)
	var mid_pts := _build_rounded_octagon_points(h_mid, c_mid, r_mid, 8)
	var outer_pts := _build_rounded_octagon_points(h_out, c_out, r_out, 8)
	var n := inner_pts.size()

	var mesh := ArrayMesh.new()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var y_felt := 0.0
	var y_inner := 0.25
	var y_crest := 0.34
	var y_outer := 0.20
	var y_bot := -0.26

	var arc_u := 0.0
	for i in range(n):
		var j := (i + 1) % n
		var pi0 := inner_pts[i]; var pi1 := inner_pts[j]
		var pm0 := mid_pts[i];   var pm1 := mid_pts[j]
		var po0 := outer_pts[i]; var po1 := outer_pts[j]

		var seg_len := pm0.distance_to(pm1)
		var u0 := arc_u * 0.12
		arc_u += seg_len
		var u1 := arc_u * 0.12

		var ci_w0 := _wood_depth_tint(pi0, h_out, true)
		var ci_w1 := _wood_depth_tint(pi1, h_out, true)
		var ci0 := _wood_depth_tint(pi0, h_out, false)
		var ci1 := _wood_depth_tint(pi1, h_out, false)
		var cm0 := _wood_depth_tint(pm0, h_out, false)
		var cm1 := _wood_depth_tint(pm1, h_out, false)
		var co0 := _wood_depth_tint(po0, h_out, false)
		var co1 := _wood_depth_tint(po1, h_out, false)

		_add_uv_color_quad(
			st,
			Vector3(pi0.x, y_felt, pi0.y), Vector3(pi1.x, y_felt, pi1.y),
			Vector3(pi1.x, y_inner, pi1.y), Vector3(pi0.x, y_inner, pi0.y),
			Vector2(u0, 0.02), Vector2(u1, 0.02), Vector2(u1, 0.21), Vector2(u0, 0.21),
			ci_w0, ci_w1, ci_w1, ci_w0
		)
		_add_uv_color_quad(
			st,
			Vector3(pi0.x, y_inner, pi0.y), Vector3(pi1.x, y_inner, pi1.y),
			Vector3(pm1.x, y_crest, pm1.y), Vector3(pm0.x, y_crest, pm0.y),
			Vector2(u0, 0.21), Vector2(u1, 0.21), Vector2(u1, 0.36), Vector2(u0, 0.36),
			ci0, ci1, cm1, cm0
		)
		_add_uv_color_quad(
			st,
			Vector3(pm0.x, y_crest, pm0.y), Vector3(pm1.x, y_crest, pm1.y),
			Vector3(po1.x, y_outer, po1.y), Vector3(po0.x, y_outer, po0.y),
			Vector2(u0, 0.36), Vector2(u1, 0.36), Vector2(u1, 0.78), Vector2(u0, 0.78),
			cm0, cm1, co1, co0
		)
		_add_uv_color_quad(
			st,
			Vector3(po0.x, y_outer, po0.y), Vector3(po1.x, y_outer, po1.y),
			Vector3(po1.x, y_bot, po1.y), Vector3(po0.x, y_bot, po0.y),
			Vector2(u0, 0.78), Vector2(u1, 0.78), Vector2(u1, 1.0), Vector2(u0, 1.0),
			co0, co1, co1, co0
		)

	st.generate_normals()
	st.commit(mesh)

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_texture = _build_wood_pixel_texture()
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.vertex_color_use_as_albedo = true
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	_world.add_child(mi)

func _build_rounded_neon_tube() -> void:
	var h_in := TABLE_FELT_HALF - 0.045
	var c_in := TABLE_FELT_CHAMFER - 0.045 * (2.0 - 1.41421356)
	var r_in := TABLE_FELT_RADIUS - 0.045
	var h_out := TABLE_FELT_HALF + 0.025
	var c_out := TABLE_FELT_CHAMFER + 0.025 * (2.0 - 1.41421356)
	var r_out := TABLE_FELT_RADIUS + 0.025

	var p_in := _build_rounded_octagon_points(h_in, c_in, r_in, 8)
	var p_out := _build_rounded_octagon_points(h_out, c_out, r_out, 8)
	var n := p_in.size()

	var mesh := ArrayMesh.new()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var y0 := 0.015
	var y1 := 0.062

	for i in range(n):
		var j := (i + 1) % n
		var pi0 := p_in[i]; var pi1 := p_in[j]
		# Keep bottom cardinal edge open behind the player's standing hand tiles
		if pi0.y > 5.05 and pi1.y > 5.05:
			continue
		var po0 := p_out[i]; var po1 := p_out[j]
		var c0 := _neon_gradient_color(pi0, h_out)
		var c1 := _neon_gradient_color(pi1, h_out)

		_add_colored_quad(
			st,
			Vector3(pi0.x, y1, pi0.y), Vector3(pi1.x, y1, pi1.y),
			Vector3(po1.x, y1, po1.y), Vector3(po0.x, y1, po0.y),
			c0, c1, c1, c0
		)
		_add_colored_quad(
			st,
			Vector3(pi0.x, y0, pi0.y), Vector3(pi1.x, y0, pi1.y),
			Vector3(pi1.x, y1, pi1.y), Vector3(pi0.x, y1, pi0.y),
			c0 * 0.85, c1 * 0.85, c1, c0
		)

	st.generate_normals()
	st.commit(mesh)

	_neon_tube_mat = StandardMaterial3D.new()
	_neon_tube_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_neon_tube_mat.vertex_color_use_as_albedo = true
	_neon_tube_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_neon_tube_mat.albedo_color = Color(1.0, 1.0, 1.0)

	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = _neon_tube_mat
	_world.add_child(mi)

func _add_colored_quad(
	st: SurfaceTool,
	v0: Vector3, v1: Vector3, v2: Vector3, v3: Vector3,
	c0: Color, c1: Color, c2: Color, c3: Color
) -> void:
	st.set_color(c0); st.add_vertex(v0)
	st.set_color(c2); st.add_vertex(v2)
	st.set_color(c1); st.add_vertex(v1)
	st.set_color(c0); st.add_vertex(v0)
	st.set_color(c3); st.add_vertex(v3)
	st.set_color(c2); st.add_vertex(v2)

func _add_uv_color_quad(
	st: SurfaceTool,
	v0: Vector3, v1: Vector3, v2: Vector3, v3: Vector3,
	uv0: Vector2, uv1: Vector2, uv2: Vector2, uv3: Vector2,
	c0: Color, c1: Color, c2: Color, c3: Color
) -> void:
	st.set_color(c0); st.set_uv(uv0); st.add_vertex(v0)
	st.set_color(c2); st.set_uv(uv2); st.add_vertex(v2)
	st.set_color(c1); st.set_uv(uv1); st.add_vertex(v1)
	st.set_color(c0); st.set_uv(uv0); st.add_vertex(v0)
	st.set_color(c3); st.set_uv(uv3); st.add_vertex(v3)
	st.set_color(c2); st.set_uv(uv2); st.add_vertex(v2)

func _build_table_geometry() -> void:
	# 1. Crisp 360x360 Hi-Bit Pixel Art Octagonal Felt Texture (Bayer 4x4 dithering,
	#    quantized emerald palette, checkerboard weave, pixel seams & dithered neon rim bloom)
	var h_felt := TABLE_FELT_HALF + WOOD_CREST_OFFSET
	var c_felt := TABLE_FELT_CHAMFER + WOOD_CREST_OFFSET * (2.0 - 1.41421356)
	var r_felt := TABLE_FELT_RADIUS + WOOD_CREST_OFFSET

	var sz := 360
	var felt_img := Image.create(sz, sz, false, Image.FORMAT_RGB8)
	var felt_pal: Array[Color] = [
		Color("#0b2920"), # 0: contact shadow emerald
		Color("#103b2d"), # 1: deep outer emerald
		Color("#154b39"), # 2: dark jade
		Color("#1b5d47"), # 3: mid jade
		Color("#226f55"), # 4: lit jade
		Color("#2a8264"), # 5: center parlor highlight
	]
	var texel_w := (h_felt * 2.0) / float(sz)
	var lift_span := 2.68
	var lift_in := 3.54
	var lift_out := 4.08
	var lift_rects: Array[Rect2] = [
		Rect2(-lift_span, -lift_out, lift_span * 2.0, lift_out - lift_in),
		Rect2(-lift_span, lift_in, lift_span * 2.0, lift_out - lift_in),
		Rect2(-lift_out, -lift_span, lift_out - lift_in, lift_span * 2.0),
		Rect2(lift_in, -lift_span, lift_out - lift_in, lift_span * 2.0),
	]

	for py in range(sz):
		var wz := ((float(py) + 0.5) / float(sz) * 2.0 - 1.0) * h_felt
		for px in range(sz):
			var wx := ((float(px) + 0.5) / float(sz) * 2.0 - 1.0) * h_felt
			var bayer := _bayer4(px, py)
			var rad := sqrt(wx * wx + wz * wz) / TABLE_FELT_HALF
			var weave := 0.14 if (((px + py) & 1) == 0) else -0.14

			var d_wall := _octagon_sdf(wx, wz, TABLE_FELT_HALF, TABLE_FELT_CHAMFER, TABLE_FELT_RADIUS)
			var shade_val := (1.0 - clampf(rad / 1.08, 0.0, 1.0)) * 4.2 + 1.0 + weave + bayer * 0.92
			if d_wall > -0.34:
				var rim_t := clampf((-d_wall) / 0.34, 0.0, 1.0)
				shade_val -= (1.0 - rim_t) * 1.85
			var idx := clampi(int(roundf(shade_val)), 0, 5)
			var col: Color = felt_pal[idx]

			# Crisp 1-pixel recessed inlay seam & 4 lift-tray seams & diagonal corner dividers
			var d_inlay := _octagon_sdf(wx, wz, 4.86, 0.48, 0.28)
			var is_seam := absf(d_inlay) <= texel_w * 0.55
			if not is_seam:
				for lr: Rect2 in lift_rects:
					var in_x := (wx >= lr.position.x - texel_w * 0.5) and (wx <= lr.end.x + texel_w * 0.5)
					var in_z := (wz >= lr.position.y - texel_w * 0.5) and (wz <= lr.end.y + texel_w * 0.5)
					if in_x and in_z:
						if absf(wx - lr.position.x) <= texel_w * 0.55 or absf(wx - lr.end.x) <= texel_w * 0.55 or absf(wz - lr.position.y) <= texel_w * 0.55 or absf(wz - lr.end.y) <= texel_w * 0.55:
							is_seam = true
							break
			if not is_seam:
				var ax := absf(wx)
				var az := absf(wz)
				if ax >= 1.15 and ax <= 4.78 and absf(ax - az) <= texel_w * 0.65:
					is_seam = true

			if is_seam:
				col = col.darkened(0.24)

			# Bayer-dithered cyan (left) & amber (right) neon rim glow spilling onto octagonal felt edge
			if wz <= 5.15 and d_wall <= 0.05 and d_wall > -0.78:
				var glow_t := clampf(1.0 - (-d_wall) / 0.78, 0.0, 1.0)
				var glow_dither := glow_t * glow_t + bayer * 0.22
				if glow_dither > 0.14:
					var neon_c := _neon_gradient_color(Vector2(wx, wz), TABLE_FELT_HALF)
					var step_a := 0.28 if glow_dither > 0.55 else 0.13
					col = col.lerp(neon_c, step_a)

			felt_img.set_pixel(px, py, col)

	var felt_tex := ImageTexture.create_from_image(felt_img)

	# 2. Build true Octagonal 3D Felt Mesh (zero square corners sticking out!)
	var felt_pts := _build_rounded_octagon_points(h_felt, c_felt, r_felt, 8)
	var fn := felt_pts.size()
	var felt_mesh := ArrayMesh.new()
	var st_f := SurfaceTool.new()
	st_f.begin(Mesh.PRIMITIVE_TRIANGLES)
	st_f.set_normal(Vector3.UP)
	var span := h_felt * 2.0
	for i in range(fn):
		var j := (i + 1) % fn
		var p0 := felt_pts[i]
		var p1 := felt_pts[j]
		st_f.set_uv(Vector2(0.5, 0.5)); st_f.add_vertex(Vector3(0.0, 0.0, 0.0))
		st_f.set_uv(Vector2(p0.x / span + 0.5, p0.y / span + 0.5)); st_f.add_vertex(Vector3(p0.x, 0.0, p0.y))
		st_f.set_uv(Vector2(p1.x / span + 0.5, p1.y / span + 0.5)); st_f.add_vertex(Vector3(p1.x, 0.0, p1.y))
	st_f.commit(felt_mesh)

	var felt_mat := StandardMaterial3D.new()
	felt_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	felt_mat.albedo_texture = felt_tex
	felt_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	var felt_inst := MeshInstance3D.new()
	felt_inst.mesh = felt_mesh
	felt_inst.material_override = felt_mat
	felt_inst.position = Vector3.ZERO
	_world.add_child(felt_inst)

	_build_rounded_wood_frame()
	_build_rounded_neon_tube()

	# 3. Neutral dark parlor gray floor outside the octagonal table (matching HD table backdrop)
	var floor_m := BoxMesh.new()
	floor_m.size = Vector3(32.0, 0.1, 32.0)
	var floor_mat := StandardMaterial3D.new()
	floor_mat.albedo_color = Color("#0c0912")
	floor_mat.roughness = 0.96
	var floor_mi := MeshInstance3D.new()
	floor_mi.mesh = floor_m
	floor_mi.material_override = floor_mat
	floor_mi.position = Vector3(0.0, -0.45, 0.0)
	_world.add_child(floor_mi)

func _build_compass_pixel_bg() -> ImageTexture:
	# 128x128 true Hi-Bit pixel art center compass pattern (chunky 2x2 pixels inside 256x256 VP!)
	var sz := 128
	var im := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	im.fill(Color(0, 0, 0, 0))
	var half := float(sz) * 0.5

	for py in range(sz):
		var pz := (float(py) + 0.5) - half
		var pz_abs := absf(pz)
		for px in range(sz):
			var rx := (float(px) + 0.5) - half
			var rx_abs := absf(rx)
			var d_outer := _octagon_sdf(rx, pz, 63.0, 14.0, 4.5)
			if d_outer > 0.0:
				continue

			# Base metallic cyber chassis
			var col := Color("#1b2740")
			if d_outer > -1.5:
				col = Color("#080c16")
			elif d_outer > -3.5:
				if rx < 0.0 and rx_abs > pz_abs:
					col = Color("#34b8d6")
				elif rx > 0.0 and rx_abs > pz_abs:
					col = Color("#d98f32")
				elif pz < 0.0:
					col = Color("#5472ab")
				else:
					col = Color("#28395c")
			elif d_outer > -4.6:
				col = Color("#101728")

			# Recessed cardinal score trays
			var in_bot_well := (rx_abs <= 34.0 and pz >= 37.0 and pz <= 57.0)
			var in_top_well := (rx_abs <= 34.0 and pz <= -37.0 and pz >= -57.0)
			var in_lft_well := (pz_abs <= 34.0 and rx <= -37.0 and rx >= -57.0)
			var in_rgt_well := (pz_abs <= 34.0 and rx >= 37.0 and rx <= 57.0)
			if in_bot_well or in_top_well or in_lft_well or in_rgt_well:
				col = Color("#0d1424")
				if absf(rx_abs - 34.0) < 1.0 or absf(pz_abs - 37.0) < 1.0 or absf(pz_abs - 57.0) < 1.0 or absf(rx_abs - 37.0) < 1.0 or absf(rx_abs - 57.0) < 1.0:
					col = Color("#283b61")

			# Chunky diagonal corner tech plates + pixel rivets
			if rx_abs >= 36.0 and pz_abs >= 36.0 and d_outer <= -4.6:
				col = Color("#263656")
				if (absf(rx_abs - 45.0) <= 1.0 and absf(pz_abs - 45.0) <= 1.0):
					col = Color("#38e8ff") if rx < 0.0 else Color("#ffb84d")
				elif absf(rx_abs - pz_abs) <= 1.2 and rx_abs >= 36.0 and rx_abs <= 42.0:
					col = Color("#4a689c")

			# Central pixel-art octagonal screen
			var d_inner := _octagon_sdf(rx, pz, 35.0, 10.5, 2.5)
			if d_inner <= 0.0:
				if d_inner > -1.5:
					col = Color("#0b101e")
				elif d_inner > -3.0:
					col = Color("#4b6ba3")
				else:
					col = Color("#0b1122") if (((px + py) & 1) == 0 or (py & 1) == 0) else Color("#090e1c")
					# Pixel corner brackets inside screen
					if rx_abs >= 25.0 and pz_abs >= 25.0 and d_inner <= -3.0:
						col = Color("#182542")

			im.set_pixel(px, py, col)
	return ImageTexture.create_from_image(im)

func _build_compass_3d() -> void:
	# 512x512 crisp pixel SubViewport (4x chunky 128x128 pixel art bezel + crisp integer Fusion Pixel text)
	_compass_vp = SubViewport.new()
	_compass_vp.size = Vector2i(512, 512)
	_compass_vp.transparent_bg = true
	_compass_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_compass_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_world.add_child(_compass_vp)

	var root := Control.new()
	root.size = Vector2(512, 512)
	root.theme = I18n.get_theme()
	_compass_vp.add_child(root)

	var bg_tex := TextureRect.new()
	bg_tex.texture = _build_compass_pixel_bg()
	bg_tex.size = Vector2(512, 512)
	bg_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg_tex.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	root.add_child(bg_tex)

	var bar_cfgs := [
		Rect2(144, 390, 224, 8),
		Rect2(390, 144, 8, 224),
		Rect2(144, 114, 224, 8),
		Rect2(114, 144, 8, 224),
	]
	_compass_active_bars.clear()
	for s in range(4):
		var br := ColorRect.new()
		br.position = bar_cfgs[s].position
		br.size = bar_cfgs[s].size
		br.color = NeonStyle.NEON_AMBER
		br.visible = false
		root.add_child(br)
		_compass_active_bars.append(br)

	# 72px crisp amber Round Headline (exact 6x of Fusion Pixel 12px!)
	_compass_round_lbl = Label.new()
	_compass_round_lbl.position = Vector2(120, 164)
	_compass_round_lbl.size = Vector2(272, 80)
	_compass_round_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_compass_round_lbl.add_theme_font_size_override("font_size", 72)
	_compass_round_lbl.add_theme_color_override("font_color", NeonStyle.NEON_AMBER)
	_compass_round_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.92))
	_compass_round_lbl.add_theme_constant_override("shadow_offset_x", 3)
	_compass_round_lbl.add_theme_constant_override("shadow_offset_y", 3)
	root.add_child(_compass_round_lbl)

	# 48px crisp cyan Remaining Wall Count (exact 4x of Fusion Pixel 12px!)
	_compass_rem_lbl = Label.new()
	_compass_rem_lbl.position = Vector2(120, 252)
	_compass_rem_lbl.size = Vector2(272, 56)
	_compass_rem_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_compass_rem_lbl.add_theme_font_size_override("font_size", 48)
	_compass_rem_lbl.add_theme_color_override("font_color", NeonStyle.NEON_CYAN)
	_compass_rem_lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.92))
	_compass_rem_lbl.add_theme_constant_override("shadow_offset_x", 2)
	_compass_rem_lbl.add_theme_constant_override("shadow_offset_y", 2)
	root.add_child(_compass_rem_lbl)

	_compass_honba_lbl = Label.new()
	_compass_honba_lbl.position = Vector2(120, 308)
	_compass_honba_lbl.size = Vector2(272, 32)
	_compass_honba_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_compass_honba_lbl.add_theme_font_size_override("font_size", 24)
	_compass_honba_lbl.add_theme_color_override("font_color", Color("#dce8f8"))
	root.add_child(_compass_honba_lbl)

	# 48px crisp Score Readouts along the 4 straight sides
	var score_cfgs := [
		{"pos": Vector2(120, 412), "sz": Vector2(272, 60), "rot": 0.0},
		{"pos": Vector2(308, 226), "sz": Vector2(272, 60), "rot": -90.0},
		{"pos": Vector2(120, 40), "sz": Vector2(272, 60), "rot": 0.0},
		{"pos": Vector2(-68, 226), "sz": Vector2(272, 60), "rot": 90.0},
	]
	_compass_score_lbls.clear()
	for s in range(4):
		var sc: Dictionary = score_cfgs[s]
		var lbl := Label.new()
		lbl.position = sc["pos"]
		lbl.size = sc["sz"]
		lbl.pivot_offset = sc["sz"] * 0.5
		lbl.rotation_degrees = sc["rot"]
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.add_theme_font_size_override("font_size", 48)
		lbl.add_theme_color_override("font_color", Color("#f6f9ff"))
		lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.92))
		lbl.add_theme_constant_override("shadow_offset_x", 2)
		lbl.add_theme_constant_override("shadow_offset_y", 2)
		root.add_child(lbl)
		_compass_score_lbls.append(lbl)

	var arrow_cfgs := [
		{"pos": Vector2(224, 332), "txt": "▼"},
		{"pos": Vector2(332, 230), "txt": "▶"},
		{"pos": Vector2(224, 124), "txt": "▲"},
		{"pos": Vector2(116, 230), "txt": "◀"},
	]
	_compass_arrows.clear()
	for s in range(4):
		var ac: Dictionary = arrow_cfgs[s]
		var al := Label.new()
		al.text = ac["txt"]
		al.position = ac["pos"]
		al.size = Vector2(64, 52)
		al.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		al.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		al.add_theme_font_size_override("font_size", 48)
		al.add_theme_color_override("font_color", NeonStyle.NEON_AMBER)
		al.visible = false
		root.add_child(al)
		_compass_arrows.append(al)

	# 3D Rounded Octagonal Compass Plinth + Octagonal Top Display Mesh
	var p_outer := _build_rounded_octagon_points(COMPASS_HALF + 0.03, COMPASS_CHAMFER + 0.03 * (2.0 - 1.41421356), COMPASS_RADIUS + 0.03, 6)
	var p_top := _build_rounded_octagon_points(COMPASS_HALF, COMPASS_CHAMFER, COMPASS_RADIUS, 6)
	var pn := p_outer.size()

	var plinth_mesh := ArrayMesh.new()
	var st_p := SurfaceTool.new()
	st_p.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(pn):
		var j := (i + 1) % pn
		var po0 := p_outer[i]; var po1 := p_outer[j]
		var pt0 := p_top[i];   var pt1 := p_top[j]
		_add_colored_quad(
			st_p,
			Vector3(pt0.x, 0.072, pt0.y), Vector3(pt1.x, 0.072, pt1.y),
			Vector3(po1.x, 0.000, po1.y), Vector3(po0.x, 0.000, po0.y),
			Color("#2c3f64"), Color("#2c3f64"), Color("#101726"), Color("#101726")
		)
	st_p.generate_normals()
	st_p.commit(plinth_mesh)

	var plinth_mat := StandardMaterial3D.new()
	plinth_mat.vertex_color_use_as_albedo = true
	plinth_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	plinth_mat.roughness = 0.45
	var plinth_mi := MeshInstance3D.new()
	plinth_mi.mesh = plinth_mesh
	plinth_mi.material_override = plinth_mat
	_world.add_child(plinth_mi)

	var top_mesh := ArrayMesh.new()
	var st_t := SurfaceTool.new()
	st_t.begin(Mesh.PRIMITIVE_TRIANGLES)
	st_t.set_normal(Vector3.UP)
	var cspan := COMPASS_HALF * 2.0
	for i in range(pn):
		var j := (i + 1) % pn
		var pt0 := p_top[i]; var pt1 := p_top[j]
		st_t.set_uv(Vector2(0.5, 0.5)); st_t.add_vertex(Vector3(0.0, 0.074, 0.0))
		st_t.set_uv(Vector2(pt0.x / cspan + 0.5, pt0.y / cspan + 0.5)); st_t.add_vertex(Vector3(pt0.x, 0.074, pt0.y))
		st_t.set_uv(Vector2(pt1.x / cspan + 0.5, pt1.y / cspan + 0.5)); st_t.add_vertex(Vector3(pt1.x, 0.074, pt1.y))
	st_t.commit(top_mesh)

	var qmat := StandardMaterial3D.new()
	qmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	qmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	qmat.albedo_texture = _compass_vp.get_texture()
	qmat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	var qmi := MeshInstance3D.new()
	qmi.mesh = top_mesh
	qmi.material_override = qmat
	_world.add_child(qmi)

	var stick_mesh := BoxMesh.new(); stick_mesh.size = Vector3(1.06, 0.060, 0.095)
	var stick_mat := StandardMaterial3D.new(); stick_mat.albedo_color = Color("#f5f0e2"); stick_mat.roughness = 0.34
	var dot_mesh := BoxMesh.new(); dot_mesh.size = Vector3(0.12, 0.070, 0.065)
	var dot_mat := StandardMaterial3D.new(); dot_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED; dot_mat.albedo_color = Color("#e82c3c")

	var stick_cfgs := [
		{"pos": Vector3(0.0, 0.095, 1.27), "rot_y": 0.0},
		{"pos": Vector3(1.27, 0.095, 0.0), "rot_y": 90.0},
		{"pos": Vector3(0.0, 0.095, -1.27), "rot_y": 0.0},
		{"pos": Vector3(-1.27, 0.095, 0.0), "rot_y": 90.0},
	]
	_compass_riichi_sticks.clear()
	for s in range(4):
		var sc: Dictionary = stick_cfgs[s]
		var smi := MeshInstance3D.new(); smi.mesh = stick_mesh; smi.material_override = stick_mat
		smi.position = sc["pos"]; smi.rotation_degrees = Vector3(0.0, sc["rot_y"], 0.0); smi.visible = false
		var dmi := MeshInstance3D.new(); dmi.mesh = dot_mesh; dmi.material_override = dot_mat
		smi.add_child(dmi)
		_world.add_child(smi)
		_compass_riichi_sticks.append(smi)

func _add_side_band(st: SurfaceTool, p_hi: Array[Vector2], p_lo: Array[Vector2], y_hi: float, y_lo: float, v_hi: float, v_lo: float) -> void:
	var n := p_hi.size()
	for i in range(n):
		var j := (i + 1) % n
		var u0 := float(i) / float(n)
		var u1 := float(i + 1) / float(n)
		var v0 := Vector3(p_hi[j].x, y_hi, p_hi[j].y)
		var v1 := Vector3(p_hi[i].x, y_hi, p_hi[i].y)
		var v2 := Vector3(p_lo[i].x, y_lo, p_lo[i].y)
		var v3 := Vector3(p_lo[j].x, y_lo, p_lo[j].y)
		st.set_uv(Vector2(u1, v_hi)); st.add_vertex(v0)
		st.set_uv(Vector2(u0, v_hi)); st.add_vertex(v1)
		st.set_uv(Vector2(u0, v_lo)); st.add_vertex(v2)
		st.set_uv(Vector2(u1, v_hi)); st.add_vertex(v0)
		st.set_uv(Vector2(u0, v_lo)); st.add_vertex(v2)
		st.set_uv(Vector2(u1, v_lo)); st.add_vertex(v3)

func _build_tile_block_mesh(w: float, h: float, d: float) -> ArrayMesh:
	# Rounded-4-corner 3D mahjong tile mesh with subtle top & bottom edge bevels
	var hw := w * 0.5
	var hh := h * 0.5
	var hd := d * 0.5
	var split_y := -hh + h * 0.36
	var bev := 0.014
	var bev_y := 0.018

	var p_in := _build_rounded_rect_points(hw - bev, hd - bev, TILE_CORNER_R - bev, 6)
	var p_out := _build_rounded_rect_points(hw, hd, TILE_CORNER_R, 6)
	var n := p_in.size()

	var mesh := ArrayMesh.new()

	# Surface 0: Rounded top ivory face
	var st0 := SurfaceTool.new()
	st0.begin(Mesh.PRIMITIVE_TRIANGLES)
	st0.set_normal(Vector3.UP)
	for i in range(n):
		var j := (i + 1) % n
		var pi := p_in[i]; var pj := p_in[j]
		st0.set_uv(Vector2(0.5, 0.5)); st0.add_vertex(Vector3(0.0, hh, 0.0))
		st0.set_uv(Vector2((pi.x + hw) / w, (pi.y + hd) / d)); st0.add_vertex(Vector3(pi.x, hh, pi.y))
		st0.set_uv(Vector2((pj.x + hw) / w, (pj.y + hd) / d)); st0.add_vertex(Vector3(pj.x, hh, pj.y))
	st0.commit(mesh)

	# Surface 1: Upper ivory bevel & upper sidewall
	var st1 := SurfaceTool.new()
	st1.begin(Mesh.PRIMITIVE_TRIANGLES)
	_add_side_band(st1, p_in, p_out, hh, hh - bev_y, 0.0, 0.25)
	_add_side_band(st1, p_out, p_out, hh - bev_y, split_y, 0.25, 0.70)
	st1.generate_normals()
	st1.commit(mesh)

	# Surface 2: Lower colored sidewall & bottom bevel
	var st2 := SurfaceTool.new()
	st2.begin(Mesh.PRIMITIVE_TRIANGLES)
	_add_side_band(st2, p_out, p_out, split_y, -hh + bev_y, 0.30, 0.80)
	_add_side_band(st2, p_out, p_in, -hh + bev_y, -hh, 0.80, 1.0)
	st2.generate_normals()
	st2.commit(mesh)

	# Surface 3: Rounded bottom back face
	var st3 := SurfaceTool.new()
	st3.begin(Mesh.PRIMITIVE_TRIANGLES)
	st3.set_normal(Vector3.DOWN)
	for i in range(n):
		var j := (i + 1) % n
		var pi := p_in[i]; var pj := p_in[j]
		st3.set_uv(Vector2(0.5, 0.5)); st3.add_vertex(Vector3(0.0, -hh, 0.0))
		st3.set_uv(Vector2((pj.x + hw) / w, (-pj.y + hd) / d)); st3.add_vertex(Vector3(pj.x, -hh, pj.y))
		st3.set_uv(Vector2((pi.x + hw) / w, (-pi.y + hd) / d)); st3.add_vertex(Vector3(pi.x, -hh, pi.y))
	st3.commit(mesh)

	return mesh

func _build_highlight_collar_mesh(ow: float, od: float, rim: float) -> ArrayMesh:
	var hw := ow * 0.5
	var hd := od * 0.5
	var r_out := TILE_CORNER_R + 0.025
	var r_in := maxf(0.012, r_out - rim)
	var p_out := _build_rounded_rect_points(hw, hd, r_out, 6)
	var p_in := _build_rounded_rect_points(hw - rim, hd - rim, r_in, 6)
	var n := p_out.size()

	var mesh := ArrayMesh.new()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_normal(Vector3.UP)
	for i in range(n):
		var j := (i + 1) % n
		var po0 := p_out[i]; var po1 := p_out[j]
		var pi0 := p_in[i];  var pi1 := p_in[j]
		_add_uv_quad(
			st,
			Vector3(pi0.x, 0.0, pi0.y), Vector3(po0.x, 0.0, po0.y),
			Vector3(po1.x, 0.0, po1.y), Vector3(pi1.x, 0.0, pi1.y),
			Vector3.UP
		)
	st.commit(mesh)
	return mesh

func _add_uv_quad(st: SurfaceTool, v0: Vector3, v1: Vector3, v2: Vector3, v3: Vector3, n: Vector3) -> void:
	st.set_normal(n)
	st.set_uv(Vector2(0, 0)); st.add_vertex(v0)
	st.set_uv(Vector2(1, 0)); st.add_vertex(v1)
	st.set_uv(Vector2(1, 1)); st.add_vertex(v2)
	st.set_uv(Vector2(0, 0)); st.add_vertex(v0)
	st.set_uv(Vector2(1, 1)); st.add_vertex(v2)
	st.set_uv(Vector2(0, 1)); st.add_vertex(v3)

func _spawn_tile_3d(
	parent: Node3D,
	code: String,
	pos: Vector3,
	rot_deg: Vector3,
	is_last: bool = false,
	add_shadow: bool = true,
	scale_vec: Vector3 = Vector3.ONE
) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = _tile_mesh
	mi.position = pos
	mi.rotation_degrees = rot_deg
	mi.scale = scale_vec
	if code == "back":
		mi.set_surface_override_material(0, _mat_ivory)
	else:
		mi.set_surface_override_material(0, _get_face_mat(code, is_last))
	mi.set_surface_override_material(1, _mat_ivory)
	mi.set_surface_override_material(2, _mat_jade_side)
	mi.set_surface_override_material(3, _mat_jade_back)
	parent.add_child(mi)

	if add_shadow:
		_spawn_soft_shadow_rect(
			parent,
			Vector2(pos.x, pos.z),
			TILE_W * scale_vec.x * 1.03,
			TILE_D * scale_vec.z * 1.03,
			rot_deg.y
		)
	return mi

func _spawn_soft_shadow_rect(
	parent: Node3D,
	center_xz: Vector2,
	core_w: float,
	core_d: float,
	rot_y_deg: float,
	offset_xz: Vector2 = Vector2(0.032, 0.040)
) -> void:
	const BLUR_W := 0.048
	var smi := MeshInstance3D.new()
	smi.mesh = _shadow_unit_quad
	smi.material_override = _mat_shadow
	smi.position = Vector3(center_xz.x + offset_xz.x, 0.006, center_xz.y + offset_xz.y)
	smi.rotation_degrees = Vector3(-90.0, rot_y_deg, 0.0)
	smi.scale = Vector3(core_w + BLUR_W * 2.0, core_d + BLUR_W * 2.0, 1.0)
	parent.add_child(smi)

func _spawn_last_discard_fx(pos: Vector3, rot_y: float, tile_y: float) -> void:
	var collar := MeshInstance3D.new()
	collar.mesh = _hl_collar_mesh
	collar.material_override = _mat_last_collar
	collar.scale = Vector3(1.34, 1.0, 1.34)
	collar.position = Vector3(pos.x, tile_y + TILE_H * 0.5 + 0.014, pos.z)
	collar.rotation_degrees = Vector3(0.0, rot_y, 0.0)
	_river_root.add_child(collar)
	var ctw := collar.create_tween().set_loops()
	ctw.tween_property(collar, "scale", Vector3(1.46, 1.0, 1.46), 0.55).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	ctw.tween_property(collar, "scale", Vector3(1.34, 1.0, 1.34), 0.55).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

	var marker := MeshInstance3D.new()
	marker.mesh = _last_marker_mesh
	marker.material_override = _mat_last_marker
	var base_my := tile_y + TILE_H * 0.5 + 0.52
	marker.position = Vector3(pos.x, base_my, pos.z)
	_river_root.add_child(marker)
	var mtw := marker.create_tween().set_loops()
	mtw.tween_property(marker, "position:y", base_my + 0.14, 0.5).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	mtw.tween_property(marker, "position:y", base_my, 0.5).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

func sync_from_state(state: Dictionary) -> void:
	if _compass_vp == null:
		return

	var pcount: int = int(state.get("player_count", 4))
	var aka: bool = bool(state.get("aka_dora_enabled", true))

	if _compass_vp.get_child_count() > 0:
		(_compass_vp.get_child(0) as Control).theme = I18n.get_theme()
	_compass_round_lbl.text = str(state.get("round_title", ""))
	var wall_rem: int = int(state.get("wall_remaining", 70))
	_compass_rem_lbl.text = str(wall_rem)
	var honba: int = int(state.get("honba", 0))
	var rpool: int = int(state.get("riichi_sticks", 0))
	if honba > 0 or rpool > 0:
		_compass_honba_lbl.text = "●%d  |%d" % [honba, rpool]
	else:
		_compass_honba_lbl.text = ""

	var scores: Array = state.get("scores", [25000, 25000, 25000, 25000])
	var is_riichi: Array = state.get("is_riichi", [false, false, false, false])
	var turn_vs: int = int(state.get("turn_visual_seat", 0))
	var any_r := false
	for vs in range(4):
		var active_slot := (vs != 2) or (pcount == 4)
		_compass_score_lbls[vs].visible = active_slot
		if active_slot:
			_compass_score_lbls[vs].text = str(int(scores[vs]))
			_compass_score_lbls[vs].add_theme_color_override("font_color", NeonStyle.NEON_AMBER if vs == turn_vs else Color("#f6f9ff"))
		var is_turn := active_slot and (vs == turn_vs)
		_compass_arrows[vs].visible = is_turn
		_compass_active_bars[vs].visible = is_turn
		var r_on := active_slot and bool(is_riichi[vs])
		var r_stick := _compass_riichi_sticks[vs]
		r_stick.visible = r_on
		if r_on and not _prev_riichi[vs]:
			var target_y := r_stick.position.y
			r_stick.position.y = target_y + 0.18
			var rtw := create_tween()
			rtw.tween_property(r_stick, "position:y", target_y, 0.18).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		_prev_riichi[vs] = r_on
		if r_on:
			any_r = true
	_riichi_pulse = any_r

	_highlightable_tiles.clear()
	_rebuild_walls(wall_rem, pcount)
	_rebuild_opponent_hands(
		state.get("opp_hand_counts", [13, 13, 13, 13]),
		pcount,
		state.get("opp_hands", []),
		aka,
		int(state.get("drawn_visual_seat", -1)),
		int(state.get("drawn_tile_id", -1))
	)
	_rebuild_rivers(
		state.get("discards", [[], [], [], []]),
		int(state.get("last_discard_visual_seat", -1)),
		int(state.get("last_discard_tile_id", -1)),
		aka,
		pcount
	)
	_rebuild_melds(state.get("melds", [[], [], [], []]), aka, pcount)

	if _current_hl_type >= 0:
		highlight_tile_type(_current_hl_type)
	else:
		_clear_node3d(_hl_collar_root)

func _clear_node3d(n: Node3D) -> void:
	for c in n.get_children():
		c.queue_free()

func _rebuild_walls(_wall_rem: int, _pcount: int) -> void:
	_clear_node3d(_wall_root)

func _rebuild_opponent_hands(counts: Array, pcount: int, opp_hands: Array = [], aka: bool = true, drawn_vs: int = -1, drawn_tid: int = -1) -> void:
	_clear_node3d(_opp_hand_root)
	var svec := Vector3(0.96, 0.96, 0.96)
	var step := TILE_W * 0.96 + 0.002
	var stand_y := TILE_D * 0.48
	var sh_depth := TILE_D * 0.96 * 1.03

	var open_scale := Vector3(0.90, 0.90, 0.90)
	var open_step := TILE_W * 0.90 + 0.002
	var open_gap := 0.14
	var open_y := TILE_H * 0.90 * 0.5 + 0.005

	var slots := [1, 2, 3] if pcount == 4 else [1, 3]
	for vs in slots:
		var open_ids: Array = opp_hands[vs] if vs < opp_hands.size() and typeof(opp_hands[vs]) == TYPE_ARRAY else []
		if not open_ids.is_empty():
			var ordered: Array[int] = []
			var has_drawn: bool = drawn_vs == vs and drawn_tid >= 0 and open_ids.has(drawn_tid)
			var skipped_d := false
			for tid in open_ids:
				var ti := int(tid)
				if has_drawn and ti == drawn_tid and not skipped_d:
					skipped_d = true
					continue
				ordered.append(ti)
			if has_drawn and skipped_d:
				ordered.append(drawn_tid)
			var total_w := float(ordered.size() - 1) * open_step + (open_gap if (has_drawn and skipped_d and ordered.size() > 1) else 0.0)
			var half_span := total_w * 0.5
			var sh_w := total_w + TILE_W * 0.90 * 1.03
			var sh_d := TILE_D * 0.90 * 1.03
			if vs == 2:
				_spawn_soft_shadow_rect(_opp_hand_root, Vector2(0.0, -4.62), sh_w, sh_d, 0.0)
			elif vs == 3:
				_spawn_soft_shadow_rect(_opp_hand_root, Vector2(-4.66, 0.0), sh_w, sh_d, 90.0)
			else:
				_spawn_soft_shadow_rect(_opp_hand_root, Vector2(4.66, 0.0), sh_w, sh_d, -90.0)
			for i in range(ordered.size()):
				var tid := ordered[i]
				var along := -half_span + float(i) * open_step + (open_gap if (has_drawn and skipped_d and i == ordered.size() - 1) else 0.0)
				var pos := Vector3.ZERO
				var rot := Vector3.ZERO
				if vs == 2:
					pos = Vector3(-along, open_y, -4.62)
					rot = Vector3(0.0, 180.0, 0.0)
				elif vs == 3:
					pos = Vector3(-4.66, open_y, along)
					rot = Vector3(0.0, -90.0, 0.0)
				else:
					pos = Vector3(4.66, open_y, -along)
					rot = Vector3(0.0, 90.0, 0.0)
				var code := MahjongTile.code_of(tid, aka)
				var mi := _spawn_tile_3d(_opp_hand_root, code, pos, rot, false, false, open_scale)
				_highlightable_tiles.append({
					"mesh": mi,
					"tile_type": tid >> 2,
					"code": code,
					"base_y": open_y,
					"rot_y": rot.y,
					"scale": open_scale,
					"is_last": false,
				})
			continue

		var cnt: int = int(counts[vs]) if vs < counts.size() else 0
		if cnt <= 0:
			continue
		var span := float(cnt - 1) * step + TILE_W * 0.96 * 1.03
		var start_off := -(float(cnt - 1) * step) * 0.5
		if vs == 2:
			_spawn_soft_shadow_rect(_opp_hand_root, Vector2(0.0, -4.55), span, sh_depth, 0.0)
			for i in range(cnt):
				_spawn_tile_3d(_opp_hand_root, "back", Vector3(start_off + float(i) * step, stand_y, -4.55), Vector3(-90.0, 0.0, 0.0), false, false, svec)
		elif vs == 3:
			_spawn_soft_shadow_rect(_opp_hand_root, Vector2(-4.58, 0.0), span, sh_depth, 90.0)
			for i in range(cnt):
				_spawn_tile_3d(_opp_hand_root, "back", Vector3(-4.58, stand_y, start_off + float(i) * step), Vector3(-90.0, 90.0, 0.0), false, false, svec)
		else:
			_spawn_soft_shadow_rect(_opp_hand_root, Vector2(4.58, 0.0), span, sh_depth, -90.0)
			for i in range(cnt):
				_spawn_tile_3d(_opp_hand_root, "back", Vector3(4.58, stand_y, start_off + float(i) * step), Vector3(-90.0, -90.0, 0.0), false, false, svec)

func _rebuild_rivers(discards_by_vs: Array, last_vs: int, last_tid: int, aka: bool, pcount: int) -> void:
	_clear_node3d(_river_root)
	var base_y := TILE_H * 0.5 + 0.005
	var col_step := TILE_W + 0.002
	var row_step := TILE_D + 0.002
	var river_half := col_step * 2.5
	var riichi_extra := (TILE_D - TILE_W) * 0.5

	var cur_last_key := "%d:%d" % [last_vs, last_tid] if (last_vs >= 0 and last_tid >= 0) else ""
	var animate_new_discard := (cur_last_key != "" and cur_last_key != _prev_last_discard_key)
	_prev_last_discard_key = cur_last_key

	for vs in range(4):
		if vs == 2 and pcount == 3:
			continue
		var riv: Array = discards_by_vs[vs]
		var visual_idx := 0
		var row_offsets: Dictionary = {}
		var row_runs: Dictionary = {}

		for d in riv:
			if bool(d.get("called", false)):
				continue
			var row := visual_idx / 6
			var col := visual_idx % 6
			visual_idx += 1

			var tid: int = int(d["tile_id"])
			var is_r: bool = bool(d.get("is_riichi_tile", false))
			var code := MahjongTile.code_of(tid, aka)
			var is_last := (vs == last_vs and tid == last_tid)

			var extra_before: float = float(row_offsets.get(row, 0.0))
			var along: float = float(col) * col_step + extra_before + (riichi_extra if is_r else 0.0)
			var out_dist: float = 1.72 + float(row) * row_step
			if is_r:
				row_offsets[row] = extra_before + (TILE_D - TILE_W)

			var pos := Vector3.ZERO
			var rot_y := 0.0
			match vs:
				0:
					pos = Vector3(-river_half + along, base_y, out_dist)
					rot_y = -90.0 if is_r else 0.0
				1:
					pos = Vector3(out_dist, base_y, river_half - along)
					rot_y = 0.0 if is_r else 90.0
				2:
					pos = Vector3(river_half - along, base_y, -out_dist)
					rot_y = 90.0 if is_r else 180.0
				3:
					pos = Vector3(-out_dist, base_y, -river_half + along)
					rot_y = 180.0 if is_r else -90.0

			var mi := _spawn_tile_3d(_river_root, code, pos, Vector3(0.0, rot_y, 0.0), is_last, is_r)
			var last_lift := 0.045 if is_last else 0.0
			if is_last:
				mi.position.y = base_y + last_lift
			if not is_r:
				if not row_runs.has(row):
					row_runs[row] = [[]]
				var runs_arr: Array = row_runs[row]
				runs_arr[runs_arr.size() - 1].append(Vector2(pos.x, pos.z))
			else:
				if row_runs.has(row):
					row_runs[row].append([])

			if is_last and animate_new_discard:
				mi.position.y = base_y + 0.24
				var dtw := create_tween()
				dtw.tween_property(mi, "position:y", base_y + last_lift, 0.11).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
			if is_last:
				_spawn_last_discard_fx(pos, rot_y, base_y + last_lift)
			_highlightable_tiles.append({
				"mesh": mi,
				"tile_type": tid >> 2,
				"code": code,
				"base_y": base_y + last_lift,
				"rot_y": rot_y,
				"scale": Vector3.ONE,
				"is_last": is_last,
			})

		var strip_rot_y := 0.0 if (vs == 0 or vs == 2) else 90.0
		for row_key in row_runs.keys():
			for run in row_runs[row_key]:
				if run.is_empty():
					continue
				var p_first: Vector2 = run[0]
				var p_last: Vector2 = run[run.size() - 1]
				var mid := (p_first + p_last) * 0.5
				var span := p_first.distance_to(p_last) + TILE_W * 1.03
				_spawn_soft_shadow_rect(_river_root, mid, span, TILE_D * 1.03, strip_rot_y)

func _rebuild_melds(melds_by_vs: Array, aka: bool, pcount: int) -> void:
	_clear_node3d(_meld_root)
	var base_y := TILE_H * 0.5 + 0.005
	var mscale := Vector3(0.90, 0.90, 0.90)
	var tw := TILE_W * 0.90
	var td := TILE_D * 0.90

	for vs in range(4):
		if vs == 2 and pcount == 3:
			continue
		var mlist: Array = melds_by_vs[vs]
		if mlist.is_empty():
			continue

		var cursor := 0.0
		for m in mlist:
			var mtype: String = str(m.get("type", "pon"))
			var tiles: Array = m.get("tiles", [])
			var from_rel: int = int(m.get("from_rel", 0))
			var sideways_idx := -1
			if mtype != "ankan" and mtype != "kita" and tiles.size() >= 3:
				if pcount == 3:
					sideways_idx = (tiles.size() - 1) if from_rel == 1 else 0
				else:
					if from_rel == 3:
						sideways_idx = 0
					elif from_rel == 2:
						sideways_idx = 1
					elif from_rel == 1:
						sideways_idx = tiles.size() - 1
					else:
						sideways_idx = 0

			var side_center_offset := 0.0
			for i in range(tiles.size()):
				var tid := int(tiles[i])
				var is_ankan_back := (mtype == "ankan" and (i == 0 or i == 3))
				var code := "back" if is_ankan_back else MahjongTile.code_of(tid, aka)
				var is_side := (i == sideways_idx) and (mtype != "shouminkan" or i < 3)
				var is_added_kan := (mtype == "shouminkan" and i == 3)

				var step_len := td if is_side else tw
				var center_offset := cursor + step_len * 0.5
				if is_side:
					side_center_offset = center_offset
				if is_added_kan:
					center_offset = side_center_offset
				else:
					cursor += step_len + 0.002

				var pos := Vector3.ZERO
				var rot := Vector3.ZERO
				match vs:
					0:
						var x := 4.18 - center_offset
						var z := 4.24 - (tw * 0.95 if is_added_kan else 0.0)
						pos = Vector3(x, base_y, z)
						rot = Vector3(0.0, -90.0 if (is_side or is_added_kan) else 0.0, 180.0 if is_ankan_back else 0.0)
					1:
						var x := 4.02 - (tw * 0.95 if is_added_kan else 0.0)
						var z := -4.15 + center_offset
						pos = Vector3(x, base_y, z)
						rot = Vector3(0.0, 0.0 if (is_side or is_added_kan) else 90.0, 180.0 if is_ankan_back else 0.0)
					2:
						var x := -4.45 + center_offset
						var z := -3.95 + (tw * 0.95 if is_added_kan else 0.0)
						pos = Vector3(x, base_y, z)
						rot = Vector3(0.0, 90.0 if (is_side or is_added_kan) else 180.0, 180.0 if is_ankan_back else 0.0)
					3:
						var x := -4.02 + (tw * 0.95 if is_added_kan else 0.0)
						var z := 3.55 - center_offset
						pos = Vector3(x, base_y, z)
						rot = Vector3(0.0, 180.0 if (is_side or is_added_kan) else -90.0, 180.0 if is_ankan_back else 0.0)

				var mi := _spawn_tile_3d(_meld_root, code, pos, rot, false, true, mscale)
				if not is_ankan_back:
					_highlightable_tiles.append({
						"mesh": mi,
						"tile_type": tid >> 2,
						"code": code,
						"base_y": base_y,
						"rot_y": rot.y,
						"scale": mscale,
						"is_last": false,
					})
			cursor += 0.16

func highlight_tile_type(tile_type: int) -> void:
	_current_hl_type = tile_type
	_clear_node3d(_hl_collar_root)
	for entry in _highlightable_tiles:
		var mi: MeshInstance3D = entry["mesh"]
		if not is_instance_valid(mi):
			continue
		var matched: bool = (tile_type >= 0 and int(entry["tile_type"]) == tile_type)
		mi.position.y = float(entry["base_y"]) + (0.045 if matched else 0.0)
		if matched:
			var collar := MeshInstance3D.new()
			collar.mesh = _hl_collar_mesh
			collar.material_override = _mat_hl_collar
			var svec: Vector3 = entry["scale"]
			collar.scale = svec
			collar.position = Vector3(mi.position.x, mi.position.y + TILE_H * svec.y * 0.5 + 0.006, mi.position.z)
			collar.rotation_degrees = Vector3(0.0, float(entry["rot_y"]), 0.0)
			_hl_collar_root.add_child(collar)
