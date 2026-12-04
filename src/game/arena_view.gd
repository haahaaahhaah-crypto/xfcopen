class_name ArenaView
extends Node3D
## Full-size night pitch with dark turf, perimeter boards, goals and nets,
## concrete stands, floodlights and post-processing.

var crowd_mat: ShaderMaterial
var near_stand: Node3D        # stand between the side cameras and the pitch
var excitement := 0.0
var nets: Array = []
var _net_t := {}

const BOARD_H := 1.0
const GLASS_H := 1.6
const LINE_PX_PER_M := 16.0
const GRASS_STRIPE_COUNT := 8.0
const GRASS_TEXTURE_SCALE := 0.72
const GRASS_DETAIL_TEXTURE: Texture2D = preload("res://assets/generated/grass_detail.png")
const NET_WAVE_SPEED := 7.0
const NET_DAMPING := 2.2
const NET_OSCILLATION_SPEED := 14.0
const NET_SETTLE_TIME := 2.5


var _low := false     # phone graphics profile


func build(home: TeamData, away: TeamData) -> void:
	var game := get_node_or_null("/root/Game") if is_inside_tree() else null
	_low = game != null and game.low_graphics()
	_pitch()
	_boards()
	_goal(1.0)
	_goal(-1.0)
	if not (game and game.dbg("no_crowd")):
		_stands(home, away)
	else:
		near_stand = Node3D.new()
		add_child(near_stand)
	_roof()
	_lights()


func _process(dt: float) -> void:
	for n in nets:
		var id := (n as MeshInstance3D).get_instance_id()
		if _net_t.has(id):
			var elapsed := float(_net_t[id]) + dt
			_net_t[id] = elapsed
			var mat := (n as MeshInstance3D).material_override as ShaderMaterial
			mat.set_shader_parameter("hit_t", elapsed)
			if elapsed >= NET_SETTLE_TIME:
				mat.set_shader_parameter("hit_velocity", 0.0)
				_net_t.erase(id)
	excitement = maxf(0.0, excitement - dt * 0.35)
	if crowd_mat:
		crowd_mat.set_shader_parameter("excite", excitement)


func cheer(amount: float = 1.0) -> void:
	excitement = clampf(maxf(excitement, amount), 0.0, 1.0)


# ------------------------------------------------------------------ pitch

func _line_texture() -> ImageTexture:
	return ImageTexture.create_from_image(_line_image())


func _line_image() -> Image:
	## White, regulation-size markings on transparent turf.
	var w := int(C.HX * 2.0 * LINE_PX_PER_M)
	var h := int(C.HZ * 2.0 * LINE_PX_PER_M)
	var img := Image.create(w, h, false, Image.FORMAT_LA8)
	img.fill(Color(0, 0, 0, 0))
	var line := Color(1, 1, 1, 1)
	var lw := 2
	img.fill_rect(Rect2i(w / 2 - 1, 0, lw, h), line)
	img.fill_rect(Rect2i(0, 0, w, lw), line)
	img.fill_rect(Rect2i(0, h - lw, w, lw), line)
	img.fill_rect(Rect2i(0, 0, lw, h), line)
	img.fill_rect(Rect2i(w - lw, 0, lw, h), line)
	_circle(img, Vector2(w / 2.0, h / 2.0), C.CENTER_CIRCLE_R * LINE_PX_PER_M, lw, line)
	_disc(img, Vector2(w / 2.0, h / 2.0), 2, line)
	for side in [0, 1]:
		var box_w := int(C.BOX_DEPTH * LINE_PX_PER_M)
		var box_x := 0 if side == 0 else w - box_w
		var box_y := int((C.HZ - C.BOX_HW) * LINE_PX_PER_M)
		var box_h := int(C.BOX_HW * 2.0 * LINE_PX_PER_M)
		_rect_outline(img, Rect2i(box_x, box_y, box_w, box_h), lw, line)
		var goal_area_w := int(C.GOAL_AREA_DEPTH * LINE_PX_PER_M)
		var goal_area_x := 0 if side == 0 else w - goal_area_w
		var goal_area_y := int((C.HZ - C.GOAL_AREA_HW) * LINE_PX_PER_M)
		var goal_area_h := int(C.GOAL_AREA_HW * 2.0 * LINE_PX_PER_M)
		_rect_outline(img, Rect2i(goal_area_x, goal_area_y, goal_area_w, goal_area_h), lw, line)
		var spot_x := int(C.PENALTY_SPOT * LINE_PX_PER_M)
		if side == 1:
			spot_x = w - spot_x
		_disc(img, Vector2(spot_x, h / 2.0), 2, line)
		var arc_angle := acos((C.BOX_DEPTH - C.PENALTY_SPOT) / C.CENTER_CIRCLE_R)
		if side == 0:
			_arc(img, Vector2(spot_x, h / 2.0), C.CENTER_CIRCLE_R * LINE_PX_PER_M, -arc_angle, arc_angle, lw, line)
		else:
			_arc(img, Vector2(spot_x, h / 2.0), C.CENTER_CIRCLE_R * LINE_PX_PER_M, PI - arc_angle, PI + arc_angle, lw, line)
	for sx: float in [0.0, 1.0]:
		for sz: float in [0.0, 1.0]:
			var center := Vector2(sx * w, sz * h)
			var start := PI * 0.5 if sx > 0.0 else 0.0
			if sz > 0.0:
				start = PI if sx > 0.0 else -PI * 0.5
			_arc(img, center, LINE_PX_PER_M, start, start + PI * 0.5, lw, line)
	img.generate_mipmaps()
	return img


func _pitch() -> void:
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode diffuse_burley;
uniform sampler2D lines : filter_linear_mipmap_anisotropic;
uniform sampler2D grass_detail : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec3 grass_a : source_color = vec3(0.09, 0.28, 0.10);
uniform vec3 grass_b : source_color = vec3(0.07, 0.22, 0.08);
uniform vec2 size = vec2(120.0, 82.0);
uniform float stripe_count = 8.0;
uniform float grass_texture_scale = 0.72;
varying vec3 wpos;
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float vnoise(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
void vertex() { wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
void fragment() {
	vec2 w = wpos.xz;
	float stripe_width = size.x / stripe_count;
	float band = mod(floor((w.x + size.x * 0.5) / stripe_width), 2.0);
	vec3 g = mix(grass_a, grass_b, band);
	float broad_noise = vnoise(w * 0.6) * 0.55 + vnoise(w * 3.1) * 0.45;
	g *= 0.93 + broad_noise * 0.12;
	vec3 blades = texture(grass_detail, w * grass_texture_scale).rgb;
	float blade_luma = dot(blades, vec3(0.299, 0.587, 0.114));
	g *= clamp(1.0 + (blade_luma - 0.06) * 1.6, 0.88, 1.14);
	float wear = smoothstep(0.55, 0.0, length(w) / 6.0) * 0.07;
	g = mix(g, vec3(0.3, 0.33, 0.2), wear);
	vec2 uv = (w + size * 0.5) / size;
	float l = texture(lines, uv).a;
	ALBEDO = mix(g, vec3(0.86, 0.88, 0.84), l * 0.92);
	ROUGHNESS = mix(0.95, 0.8, l);
	SPECULAR = 0.2;
}
"""
	var m := ShaderMaterial.new()
	m.shader = sh
	m.set_shader_parameter("lines", _line_texture())
	m.set_shader_parameter("grass_detail", GRASS_DETAIL_TEXTURE)
	m.set_shader_parameter("size", Vector2(C.HX * 2.0, C.HZ * 2.0))
	m.set_shader_parameter("stripe_count", GRASS_STRIPE_COUNT)
	m.set_shader_parameter("grass_texture_scale", GRASS_TEXTURE_SCALE)
	var pm := PlaneMesh.new()
	pm.size = Vector2(C.HX * 2.0 + C.GOAL_DEPTH * 2.0 + 0.4, C.HZ * 2.0 + 0.4)
	var mi := MeshInstance3D.new()
	mi.mesh = pm
	mi.material_override = m
	add_child(mi)
	var floor_m := PlaneMesh.new()
	floor_m.size = Vector2(C.HX * 2.0 + 36.0, C.HZ * 2.0 + 36.0)
	var fm := MeshInstance3D.new()
	fm.mesh = floor_m
	fm.position.y = -0.02
	fm.material_override = Looks.mat(Color("202326"), 1.0)
	add_child(fm)


func _circle(img: Image, c: Vector2, r: float, lw: int, col: Color) -> void:
	var steps := int(r * 8.0)
	for i in steps:
		var a := TAU * i / steps
		var p := c + Vector2(cos(a), sin(a)) * r
		img.fill_rect(Rect2i(int(p.x) - lw / 2, int(p.y) - lw / 2, lw, lw), col)


func _arc(img: Image, c: Vector2, r: float, start: float, finish: float, lw: int, col: Color) -> void:
	var steps := maxi(int(absf(finish - start) * r), 8)
	for i in range(steps + 1):
		var a := lerpf(start, finish, float(i) / steps)
		var p := c + Vector2(cos(a), sin(a)) * r
		img.fill_rect(Rect2i(int(p.x) - lw / 2, int(p.y) - lw / 2, lw, lw), col)


func _disc(img: Image, c: Vector2, r: int, col: Color) -> void:
	for y in range(-r, r + 1):
		for x in range(-r, r + 1):
			if x * x + y * y <= r * r:
				var px := int(c.x) + x
				var py := int(c.y) + y
				if px >= 0 and py >= 0 and px < img.get_width() and py < img.get_height():
					img.set_pixel(px, py, col)


func _rect_outline(img: Image, r: Rect2i, lw: int, col: Color) -> void:
	img.fill_rect(Rect2i(r.position.x, r.position.y, r.size.x, lw), col)
	img.fill_rect(Rect2i(r.position.x, r.end.y - lw, r.size.x, lw), col)
	img.fill_rect(Rect2i(r.position.x, r.position.y, lw, r.size.y), col)
	img.fill_rect(Rect2i(r.end.x - lw, r.position.y, lw, r.size.y), col)


# ------------------------------------------------------------------ boards

func _board(a: Vector2, b: Vector2, ad: String = "", ad_col: Color = Color.WHITE) -> void:
	var mid := (a + b) * 0.5
	var d := b - a
	var len := d.length()
	var n := Vector2(-d.y, d.x).normalized()
	if n.dot(mid) < 0.0:
		n = -n
	var yaw := -atan2(d.y, d.x)
	var p := mid + n * 0.1
	# board body (dark) with a lighter kick plate
	_box_at(Vector3(len + 0.04, BOARD_H, 0.2), Vector3(p.x, BOARD_H * 0.5, p.y), yaw, Looks.mat(Color("15181d"), 0.6))
	_box_at(Vector3(len + 0.04, 0.18, 0.22), Vector3(p.x, 0.09, p.y), yaw, Looks.mat(Color("d4d4d4"), 0.7))
	_box_at(Vector3(len + 0.04, 0.06, 0.24), Vector3(p.x, BOARD_H, p.y), yaw, Looks.mat(Color("2b2f36"), 0.5))
	# glass with thin posts
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.8, 0.9, 1.0, 0.07)
	gm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	gm.roughness = 0.05
	gm.metallic_specular = 0.9
	gm.cull_mode = BaseMaterial3D.CULL_DISABLED
	var gi := _box_at(Vector3(len + 0.04, GLASS_H, 0.03), Vector3(p.x, BOARD_H + GLASS_H * 0.5, p.y), yaw, gm)
	gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# LED advert, glowing softly on the dark board
	if ad != "" and len > 4.0:
		var lbl := Label3D.new()
		lbl.text = ad
		lbl.font_size = 80
		lbl.pixel_size = 0.0055
		lbl.modulate = ad_col
		lbl.outline_size = 0
		lbl.shaded = false
		var inner := mid + n * -0.004
		lbl.position = Vector3(inner.x, BOARD_H * 0.58, inner.y)
		lbl.rotation.y = atan2(-n.x, -n.y)
		add_child(lbl)


func _box_at(size: Vector3, at: Vector3, yaw: float, m: Material) -> MeshInstance3D:
	var bm := BoxMesh.new()
	bm.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = bm
	mi.material_override = m
	mi.position = at
	mi.rotation.y = yaw
	add_child(mi)
	return mi


func _boards() -> void:
	## The transparent perimeter is kept five metres beyond the touchlines and goal lines.
	var ads := ["OPENPITCHBOX", "MATCHDAY", "PLAY FAIR", "HOME OF FOOTBALL"]
	var ad_cols := [Color("e5e7eb"), Color("fbbf24"), Color("7dd3fc"), Color("86efac")]
	var fence_x := C.HX + C.PERIMETER_BUFFER
	var fence_z := C.HZ + C.PERIMETER_BUFFER
	var segs := 4
	for side: float in [-1.0, 1.0]:
		for i in segs:
			var x0 := -fence_x + 2.0 * fence_x * i / segs
			var x1 := -fence_x + 2.0 * fence_x * (i + 1) / segs
			var k := (i + (0 if side > 0.0 else 2)) % ads.size()
			_board(Vector2(x0, side * fence_z), Vector2(x1, side * fence_z), ads[k], ad_cols[k])
	for sx: float in [-1.0, 1.0]:
		_board(Vector2(sx * fence_x, -fence_z), Vector2(sx * fence_x, fence_z))


# ------------------------------------------------------------------ goals

func _goal(sx: float) -> void:
	var white := Looks.mat(Color("eeeeee"), 0.35)
	var post_height := C.GOAL_H + C.POST_R * 2.0
	for pz: float in [-C.GOAL_POST_CENTER_Z, C.GOAL_POST_CENTER_Z]:
		var post := CylinderMesh.new()
		post.top_radius = C.POST_R
		post.bottom_radius = C.POST_R
		post.height = post_height
		var pi := MeshInstance3D.new()
		pi.mesh = post
		pi.material_override = white
		pi.position = Vector3(sx * C.HX, post_height * 0.5, pz)
		add_child(pi)
	var bar := CylinderMesh.new()
	bar.top_radius = C.POST_R
	bar.bottom_radius = C.POST_R
	bar.height = C.GOAL_HW * 2.0 + C.POST_R * 4.0
	var bi := MeshInstance3D.new()
	bi.mesh = bar
	bi.material_override = white
	bi.position = Vector3(sx * C.HX, C.GOAL_BAR_Y, 0)
	bi.rotation.x = PI * 0.5
	add_child(bi)
	# net: short roof, then a sloping back down to a ground bar, side panels follow the profile
	var net := MeshInstance3D.new()
	net.mesh = _net_mesh(sx)
	net.material_override = _net_shader_material()
	net.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(net)
	nets.append(net)
	# stanchions: roof bars, sloping back bars, ground bar
	var tube := Looks.mat(Color("d9d9d9"), 0.4)
	for pz: float in [-C.GOAL_POST_CENTER_Z, C.GOAL_POST_CENTER_Z]:
		_bar(Vector3(sx * C.HX, C.GOAL_BAR_Y, pz), Vector3(sx * (C.HX + C.NET_TOP_DEPTH), C.GOAL_H - 0.05, pz), 0.025, tube)
		_bar(Vector3(sx * (C.HX + C.NET_TOP_DEPTH), C.GOAL_H - 0.05, pz), Vector3(sx * (C.HX + C.GOAL_DEPTH), 0.02, pz), 0.025, tube)
		_bar(Vector3(sx * C.HX, 0.02, pz), Vector3(sx * (C.HX + C.GOAL_DEPTH), 0.02, pz), 0.025, tube)
	_bar(Vector3(sx * (C.HX + C.GOAL_DEPTH), 0.02, -C.GOAL_POST_CENTER_Z), Vector3(sx * (C.HX + C.GOAL_DEPTH), 0.02, C.GOAL_POST_CENTER_Z), 0.03, tube)


func _bar(a: Vector3, b: Vector3, r: float, m: Material) -> void:
	var cm := CylinderMesh.new()
	cm.top_radius = r
	cm.bottom_radius = r
	cm.height = a.distance_to(b)
	cm.radial_segments = 8
	var mi := MeshInstance3D.new()
	mi.mesh = cm
	mi.material_override = m
	add_child(mi)
	var mid := (a + b) * 0.5
	var up := (b - a).normalized()
	var side := up.cross(Vector3.FORWARD if absf(up.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT).normalized()
	var fwd := side.cross(up).normalized()
	mi.transform = Transform3D(Basis(side, up, fwd), mid)


func _net_profile(t: float) -> Vector2:
	## Net profile from the crossbar (t=0) over the roof and down the back (t=1): (depth, height).
	var roof := C.NET_TOP_DEPTH
	var back := Vector2(C.GOAL_DEPTH - C.NET_TOP_DEPTH, C.GOAL_H).length()
	var total := roof + back
	var d := t * total
	if d <= roof:
		return Vector2(d, C.GOAL_H - sin(d / roof * PI) * 0.05)
	var k := (d - roof) / back
	var p := Vector2(roof, C.GOAL_H).lerp(Vector2(C.GOAL_DEPTH, 0.0), k)
	# slight outward belly, like a hanging net
	p.x += sin(k * PI) * 0.12
	return p


func _net_mesh(sx: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var nu := 24
	var nv := 16
	var mesh_size := 0.12   # metres per net cell
	var total := C.NET_TOP_DEPTH + Vector2(C.GOAL_DEPTH - C.NET_TOP_DEPTH, C.GOAL_H).length()
	# roof + back panel: u across the goal (z), v along the profile
	for j in nv:
		for i in nu:
			var quad: Array = []
			for c in [[0, 0], [1, 0], [1, 1], [0, 1]]:
				var u := float(i + c[0]) / nu
				var v := float(j + c[1]) / nv
				var pr := _net_profile(v)
				var z := lerpf(-C.GOAL_POST_CENTER_Z, C.GOAL_POST_CENTER_Z, u)
				var sag := sin(u * PI) * 0.06 * sin(v * PI)
				quad.append([Vector3(sx * (C.HX + pr.x + sag), pr.y - sag * 0.5, z), Vector2(z / mesh_size, v * total / mesh_size), v])
			_quad_tris(st, quad)
	# side panels: polygon under the profile, filled down to the ground
	for pz: float in [-C.GOAL_POST_CENTER_Z, C.GOAL_POST_CENTER_Z]:
		for j in nv:
			for i in 8:
				var quad2: Array = []
				for c in [[0, 0], [1, 0], [1, 1], [0, 1]]:
					var v2 := float(j + c[0]) / nv
					var h := float(i + c[1]) / 8.0
					var pr2 := _net_profile(v2)
					var y := pr2.y * h
					var x := sx * (C.HX + pr2.x)
					quad2.append([Vector3(x, y, pz), Vector2((x * sx) / mesh_size, y / mesh_size), 0.5])
				_quad_tris(st, quad2)
	st.generate_normals()
	return st.commit()


func _quad_tris(st: SurfaceTool, q: Array) -> void:
	for idx in [0, 1, 2, 0, 2, 3]:
		st.set_uv(q[idx][1])
		st.set_uv2(Vector2(q[idx][2], 0))
		st.add_vertex(q[idx][0])


static var _net_shader: Shader


func _net_shader_material() -> ShaderMaterial:
	if _net_shader == null:
		_net_shader = Shader.new()
		_net_shader.code = """
shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;
uniform vec3 hit_pos = vec3(0.0, -10.0, 0.0);
uniform float hit_t = 10.0;
uniform float hit_velocity = 0.0;
uniform float wave_speed = 7.0;
uniform float damping = 2.2;
uniform float oscillation_speed = 14.0;
varying vec3 wpos;
void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float d = distance(w, hit_pos);
	float arrival = d / wave_speed;
	float age = max(hit_t - arrival, 0.0);
	float reached = step(arrival, hit_t);
	float envelope = exp(-d * 0.42) * exp(-damping * age);
	float spring_response = hit_velocity * 0.42 * envelope * sin(oscillation_speed * age) * reached;
	float travelling_ripple = hit_velocity * 0.035 * sin(d * 2.2 - hit_t * 9.0) * exp(-d * 0.35 - hit_t * 1.8) * reached;
	// An impact gives the net an initial velocity; the spring flexes, rebounds and damps out.
	VERTEX.x += sign(w.x) * (spring_response + travelling_ripple);
	wpos = w;
}
void fragment() {
	vec2 g = abs(fract(UV) - 0.5);
	float line = step(0.40, max(g.x, g.y));
	if (line < 0.5) { discard; }
	ALBEDO = vec3(0.88);
	ROUGHNESS = 0.9;
}
"""
	var m := ShaderMaterial.new()
	m.shader = _net_shader
	m.set_shader_parameter("hit_t", NET_SETTLE_TIME)
	m.set_shader_parameter("hit_velocity", 0.0)
	m.set_shader_parameter("wave_speed", NET_WAVE_SPEED)
	m.set_shader_parameter("damping", NET_DAMPING)
	m.set_shader_parameter("oscillation_speed", NET_OSCILLATION_SPEED)
	return m


func net_hit(pos: Vector3, strength: float) -> void:
	for n in nets:
		var mi := n as MeshInstance3D
		var mat := mi.material_override as ShaderMaterial
		if signf(pos.x) == signf(mi.get_aabb().get_center().x):
			var id := mi.get_instance_id()
			var elapsed := float(_net_t.get(id, NET_SETTLE_TIME))
			var old_velocity := float(mat.get_shader_parameter("hit_velocity"))
			var residual_velocity := old_velocity * exp(-NET_DAMPING * elapsed)
			mat.set_shader_parameter("hit_pos", pos)
			mat.set_shader_parameter("hit_t", 0.0)
			mat.set_shader_parameter("hit_velocity", clampf(residual_velocity + strength, 0.0, 1.5))
			_net_t[id] = 0.0


func _net_material() -> StandardMaterial3D:
	var img := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	img.fill(Color(1, 1, 1, 0))
	for i in 32:
		img.set_pixel(i, 0, Color(1, 1, 1, 0.9))
		img.set_pixel(0, i, Color(1, 1, 1, 0.9))
	img.generate_mipmaps()
	var m := StandardMaterial3D.new()
	m.albedo_texture = ImageTexture.create_from_image(img)
	m.albedo_color = Color(0.85, 0.85, 0.85)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	m.alpha_scissor_threshold = 0.3
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.uv1_scale = Vector3(14, 14, 1)
	return m


func _quad(at: Vector3, size: Vector2, rot: Vector3, m: Material) -> void:
	var q := QuadMesh.new()
	q.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = q
	mi.material_override = m
	mi.position = at
	mi.rotation = rot
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


# ------------------------------------------------------------------ stands

func _fan_mesh() -> ArrayMesh:
	## A seated spectator: torso (instance colour) + head (skin), merged into one mesh.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var torso := CapsuleMesh.new()
	torso.radius = 0.17
	torso.height = 0.62
	# kept very low-poly: there are ~2000 of them (8 / 2 cost 456k triangles on a phone)
	torso.radial_segments = 6 if not _low else 5
	torso.rings = 1 if not _low else 0
	st.append_from(torso, 0, Transform3D(Basis().scaled(Vector3(1, 1, 0.75)), Vector3(0, 0, 0)))
	var tmesh := st.commit()
	var st2 := SurfaceTool.new()
	st2.begin(Mesh.PRIMITIVE_TRIANGLES)
	var headm := SphereMesh.new()
	headm.radius = 0.11
	headm.height = 0.24
	headm.radial_segments = 6 if not _low else 5
	headm.rings = 3 if not _low else 2
	st2.append_from(headm, 0, Transform3D(Basis(), Vector3(0, 0.42, 0)))
	st2.commit(tmesh)
	return tmesh


func _stands(home: TeamData, away: TeamData) -> void:
	near_stand = Node3D.new()
	add_child(near_stand)
	var concrete := Looks.mat(Color("4a4d52"), 0.95)
	var seats := Looks.mat(Color("1e2a3a"), 0.8)
	var rows := 9
	var far_pos: Array = []
	var far_col: Array = []
	var near_pos: Array = []
	var near_col: Array = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var cloth := [Color("2b2b2b"), Color("3d3d46"), Color("5b6573"), Color("7a5c48"), Color("cfcfcf"), Color("2f4a6b"), Color("6b2f2f"), Color("44553c")]
	for side: float in [-1.0, 1.0]:
		var parent: Node3D = near_stand if side > 0.0 else self
		for r in rows:
			var z := side * (C.HZ + C.PERIMETER_BUFFER + 1.6 + r * 0.85)
			var y := 0.5 + r * 0.5
			var step := BoxMesh.new()
			step.size = Vector3(C.HX * 2.0 + 8.0, y, 0.85)
			var si := MeshInstance3D.new()
			si.mesh = step
			si.material_override = concrete if r % 2 == 0 else seats
			si.position = Vector3(0, y * 0.5, z)
			parent.add_child(si)
			var x := -C.HX - 3.5
			while x < C.HX + 3.5:
				if rng.randf() < 0.8:
					var home_end := (x < 0.0)
					var col: Color
					if rng.randf() < 0.25:
						col = (home.color1 if home_end else away.color1).lerp(Color(0.3, 0.3, 0.3), 0.35)
					else:
						col = cloth[rng.randi() % cloth.size()]
					var pos := Vector3(x + rng.randf_range(-0.08, 0.08), y + 0.33, z)
					if side > 0.0:
						near_pos.append(pos)
						near_col.append(col)
					else:
						far_pos.append(pos)
						far_col.append(col)
				x += 0.52
	for sx: float in [-1.0, 1.0]:
		for r in rows - 3:
			var xx := sx * (C.HX + C.PERIMETER_BUFFER + 1.2 + r * 0.85)
			var y2 := 1.0 + r * 0.55
			var step2 := BoxMesh.new()
			step2.size = Vector3(0.85, y2, C.HZ * 2.0 + 2.0)
			var si2 := MeshInstance3D.new()
			si2.mesh = step2
			si2.material_override = concrete if r % 2 == 0 else seats
			si2.position = Vector3(xx, y2 * 0.5, 0)
			add_child(si2)
			var zz := -C.HZ
			while zz < C.HZ:
				if rng.randf() < 0.75:
					var col2: Color = (home.color1 if sx < 0 else away.color1).lerp(Color(0.3, 0.3, 0.3), 0.3) if rng.randf() < 0.55 else cloth[rng.randi() % cloth.size()]
					far_pos.append(Vector3(xx, y2 + 0.33, zz + rng.randf_range(-0.08, 0.08)))
					far_col.append(col2)
				zz += 0.52
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
uniform float excite = 0.0;
varying vec3 col;
varying float is_head;
void vertex() {
	float ph = INSTANCE_CUSTOM.x;
	float sp = INSTANCE_CUSTOM.y;
	float idle = max(0.0, sin(TIME * 1.6 * sp + ph)) * 0.02;
	float jump = max(0.0, sin(TIME * 8.0 * sp + ph)) * 0.3 * excite;
	VERTEX.y += idle + jump;
	col = COLOR.rgb;
	is_head = step(0.3, VERTEX.y - idle - jump);
}
void fragment() {
	vec3 skin = vec3(0.62, 0.46, 0.36);
	ALBEDO = mix(col, skin, is_head);
	ROUGHNESS = 0.9;
}
"""
	crowd_mat = ShaderMaterial.new()
	crowd_mat.shader = sh
	var fan := _fan_mesh()
	add_child(_crowd_mesh(fan, far_pos, far_col, rng))
	near_stand.add_child(_crowd_mesh(fan, near_pos, near_col, rng))


func _crowd_mesh(fan: Mesh, positions: Array, colors: Array, rng: RandomNumberGenerator) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = fan
	if _low:
		# phones: every other spectator
		var keep_p: Array = []
		var keep_c: Array = []
		for i in range(0, positions.size(), 2):
			keep_p.append(positions[i])
			keep_c.append(colors[i])
		positions = keep_p
		colors = keep_c
	mm.instance_count = positions.size()
	for i in positions.size():
		var p: Vector3 = positions[i]
		var yaw := atan2(-p.x, -p.z) + PI   # face the pitch centre
		mm.set_instance_transform(i, Transform3D(Basis(Vector3.UP, yaw), p))
		mm.set_instance_color(i, colors[i])
		mm.set_instance_custom_data(i, Color(rng.randf() * TAU, rng.randf_range(0.6, 1.4), 0, 0))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = crowd_mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mmi


func _roof() -> void:
	## Light banks above the long sides (emissive, picked up by glow).
	var em := StandardMaterial3D.new()
	em.albedo_color = Color(1, 1, 1)
	em.emission_enabled = true
	em.emission = Color(1.0, 0.97, 0.9)
	em.emission_energy_multiplier = 3.0
	for side: float in [-1.0, 1.0]:
		for i in 6:
			var x := -C.HX + 4.0 + i * (C.HX * 2.0 - 8.0) / 5.0
			var b := _box_at(Vector3(2.6, 0.25, 0.9), Vector3(x, 16.0, side * (C.HZ + C.PERIMETER_BUFFER + 4.0)), 0.0, em)
			b.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _lights() -> void:
	var key := DirectionalLight3D.new()
	key.rotation = Vector3(deg_to_rad(-62), deg_to_rad(22), 0)
	key.light_energy = 0.85
	key.light_color = Color(1.0, 0.97, 0.92)
	key.shadow_enabled = true
	key.shadow_blur = 1.5
	key.directional_shadow_max_distance = 80.0
	key.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	add_child(key)
	var fill := DirectionalLight3D.new()
	fill.rotation = Vector3(deg_to_rad(-55), deg_to_rad(202), 0)
	fill.light_energy = 0.42
	fill.light_color = Color(0.85, 0.9, 1.0)
	add_child(fill)
	# Four high-output sideline lamps add visible, non-shadowed stadium pools of light.
	for sx: float in [-1.0, 1.0]:
		for side: float in [-1.0, 1.0]:
			var flood := SpotLight3D.new()
			flood.light_color = Color(0.82, 0.9, 1.0) if side < 0.0 else Color(1.0, 0.94, 0.82)
			flood.light_energy = 1.1 if _low else 1.8
			flood.spot_range = 115.0
			flood.spot_angle = 62.0
			flood.shadow_enabled = false
			flood.position = Vector3(sx * C.HX * 0.62, 21.0, side * (C.HZ + C.PERIMETER_BUFFER + 7.0))
			flood.look_at(Vector3(sx * 14.0, 0.0, side * 10.0), Vector3.UP)
			add_child(flood)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("07090c")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("aab4c0")
	env.ambient_light_energy = 0.32
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 0.95
	env.ssao_enabled = true
	env.ssao_radius = 0.8
	env.ssao_intensity = 1.4
	env.glow_enabled = true
	env.glow_intensity = 0.35
	env.glow_bloom = 0.02
	env.glow_hdr_threshold = 1.2
	if _low:
		# phones: no SSAO, one shadow split at short range, lighter glow
		env.ssao_enabled = false
		env.glow_enabled = false
		key.shadow_enabled = false
	env.adjustment_enabled = true
	env.adjustment_contrast = 1.06
	env.adjustment_saturation = 0.92
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
