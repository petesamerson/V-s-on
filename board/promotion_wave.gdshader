shader_type canvas_item;
render_mode unshaded;

uniform vec2 center_world;
uniform float wave_radius = 100.0;

uniform float cycle_seconds = 3.0;
uniform float minimum_brightness = 0.65;
uniform float trail_width = 0.28;
uniform float glow_strength = 1.4;
uniform float glow_radius = 3.0;

varying vec2 world_position;
varying vec4 tint;

void vertex() {
	world_position = (
		MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)
	).xy;

	tint = COLOR;
}

void fragment() {
	vec2 offset = world_position - center_world;

	float angle = atan(offset.y, offset.x) / TAU;
	float rotation = TIME / cycle_seconds;
	float phase = fract(angle - rotation);

	float trail = smoothstep(
		1.0 - trail_width,
		1.0,
		phase
	);

	float brightness = mix(
		minimum_brightness,
		1.0,
		trail
	);

	float outline = texture(TEXTURE, UV).a;

	vec2 px = TEXTURE_PIXEL_SIZE * glow_radius;

	float glow = 0.0;

	glow += texture(TEXTURE, UV + vec2(px.x, 0.0)).a;
	glow += texture(TEXTURE, UV - vec2(px.x, 0.0)).a;
	glow += texture(TEXTURE, UV + vec2(0.0, px.y)).a;
	glow += texture(TEXTURE, UV - vec2(0.0, px.y)).a;

	glow += texture(TEXTURE, UV + px * 0.707).a;
	glow += texture(TEXTURE, UV - px * 0.707).a;
	glow += texture(TEXTURE, UV + vec2(px.x, -px.y) * 0.707).a;
	glow += texture(TEXTURE, UV + vec2(-px.x, px.y) * 0.707).a;

	glow /= 8.0;

	float halo = glow * glow_strength * (0.45 + trail);

	float alpha = clamp(
		outline * brightness + halo,
		0.0,
		1.0
	);

	COLOR = vec4(tint.rgb, alpha * tint.a);
}