shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, specular_schlick_ggx;

uniform vec3 shallow_color : source_color = vec3(0.32, 0.84, 0.88);
uniform vec3 deep_color : source_color = vec3(0.05, 0.42, 0.56);
uniform vec3 fresnel_color : source_color = vec3(0.82, 0.96, 0.98);
uniform vec3 caustic_color : source_color = vec3(0.75, 0.97, 1.0);

uniform float beers_law : hint_range(0.1, 6.0) = 1.15;
uniform float depth_offset : hint_range(-1.0, 2.0) = 0.0;
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float roughness : hint_range(0.0, 1.0) = 0.04;
uniform float fresnel_power : hint_range(1.0, 8.0) = 4.2;

uniform float wave_scale : hint_range(0.05, 2.0) = 0.18;
uniform float wave_speed : hint_range(0.0, 0.5) = 0.035;
uniform float normal_strength : hint_range(0.0, 2.0) = 0.45;
uniform float refraction_strength : hint_range(0.0, 0.1) = 0.022;

uniform float caustic_scale : hint_range(0.1, 4.0) = 0.85;
uniform float caustic_intensity : hint_range(0.0, 1.5) = 0.35;
uniform float edge_foam_distance : hint_range(0.0, 0.5) = 0.07;
uniform float edge_foam_intensity : hint_range(0.0, 1.0) = 0.25;

uniform sampler2D normal_map_a : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D normal_map_b : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_linear_mipmap;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;

varying vec3 world_pos;

float caustic_pattern(vec2 uv, float t) {
	vec2 p1 = uv * 1.0 + vec2(t * 0.22, t * 0.15);
	vec2 p2 = uv * 1.37 - vec2(t * 0.18, -t * 0.21);
	float w1 = sin(p1.x * 3.1 + sin(p1.y * 2.7 + t * 0.8));
	float w2 = sin(p2.y * 3.3 + cos(p2.x * 2.9 - t * 0.7));
	float ridge = 1.0 - abs(w1 + w2) * 0.5;
	return pow(clamp(ridge, 0.0, 1.0), 4.0);
}

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	// Very subtle gentle pool surface sway.
	float swell = sin(world_pos.x * 0.9 + TIME * 1.1) * cos(world_pos.z * 0.85 + TIME * 0.95);
	VERTEX.y += swell * 0.008;
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 uv_a = world_pos.xz * wave_scale + vec2(TIME * wave_speed, TIME * wave_speed * 0.65);
	vec2 uv_b = world_pos.xz * (wave_scale * 1.35) + vec2(-TIME * wave_speed * 0.75, TIME * wave_speed * 0.9);

	vec3 n_a = texture(normal_map_a, uv_a).rgb;
	vec3 n_b = texture(normal_map_b, uv_b).rgb;
	vec3 blended_normal = normalize(mix(n_a, n_b, 0.5));
	vec2 distort = (blended_normal.xy * 2.0 - 1.0) * refraction_strength;

	// Reconstruct scene depth behind water (Godot 4 Forward+ reverse-Z compatible).
	float raw_depth = texture(depth_texture, SCREEN_UV).r;
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, raw_depth);
	vec4 scene_view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	scene_view.xyz /= scene_view.w;
	float water_depth = max(VERTEX.z - scene_view.z + depth_offset, 0.0);

	// Check refracted UV so foreground dry objects don't bleed into the water.
	vec2 refracted_uv = clamp(SCREEN_UV + distort * clamp(water_depth, 0.0, 1.0), vec2(0.001), vec2(0.999));
	float refracted_raw_depth = texture(depth_texture, refracted_uv).r;
	vec4 refracted_view = INV_PROJECTION_MATRIX * vec4(vec3(refracted_uv * 2.0 - 1.0, refracted_raw_depth), 1.0);
	refracted_view.xyz /= refracted_view.w;
	float refracted_depth = VERTEX.z - refracted_view.z;

	vec2 final_uv = refracted_depth > 0.0 ? refracted_uv : SCREEN_UV;
	float effective_depth = refracted_depth > 0.0 ? max(refracted_depth + depth_offset, 0.0) : water_depth;

	vec3 screen_col = texture(screen_texture, final_uv).rgb;

	// Project subtle procedural caustics onto the submerged floor.
	vec4 floor_world = INV_VIEW_MATRIX * vec4(refracted_depth > 0.0 ? refracted_view.xyz : scene_view.xyz, 1.0);
	float caustics = caustic_pattern(floor_world.xz * caustic_scale, TIME);
	float caustic_fade = exp(-effective_depth * 0.45) * smoothstep(0.02, 0.25, effective_depth);
	screen_col += caustic_color * caustics * caustic_intensity * caustic_fade;

	// Beer-Lambert turquoise depth absorption.
	float transmittance = exp(-effective_depth * beers_law);
	vec3 water_tint = mix(deep_color, shallow_color, clamp(transmittance, 0.0, 1.0));
	vec3 underwater_col = mix(water_tint, screen_col * mix(vec3(1.0), shallow_color, 0.28), transmittance);

	// Fresnel reflection for glossy liminal pool look.
	float fresnel = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), fresnel_power);
	vec3 final_col = mix(underwater_col, fresnel_color, fresnel * 0.55);

	// Soft edge contact line where water meets tiled walls/stairs.
	float edge_foam = (1.0 - smoothstep(0.0, edge_foam_distance, effective_depth)) * edge_foam_intensity;
	final_col = mix(final_col, vec3(0.92, 0.98, 1.0), edge_foam);

	ALBEDO = final_col;
	METALLIC = metallic;
	ROUGHNESS = roughness;
	SPECULAR = 0.65;
	NORMAL_MAP = blended_normal;
	NORMAL_MAP_DEPTH = normal_strength;
	ALPHA = 1.0;
}
