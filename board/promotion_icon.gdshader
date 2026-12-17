shader_type canvas_item;
render_mode unshaded;

uniform float cycle_seconds = 3.0;
uniform float minimum_brightness = 0.65;
uniform float trail_width = 0.28;
uniform float shimmer_strength = 0.85;

varying vec4 tint;

void vertex() {
	tint = COLOR;
}

void fragment() {
	vec4 tex = texture(TEXTURE, UV);

	vec2 offset = UV - vec2(0.5);

	float angle = atan(offset.y, offset.x) / TAU;
	float rotation = TIME / cycle_seconds;
	float phase = fract(angle - rotation);

	float trail = smoothstep(
		1.0 - trail_width,
		1.0,
		phase
	);

	// Isolate the white portions of the artwork.
	float white_mask = smoothstep(
		0.25,
		0.85,
		min(tex.r, min(tex.g, tex.b))
	);

	float brightness = mix(
		minimum_brightness,
		1.0,
		trail
	);

	vec3 original = tex.rgb * tint.rgb;

	vec3 shimmer = mix(
		original * brightness,
		vec3(1.0),
		trail * shimmer_strength
	);

	vec3 final_color = mix(
		original,
		shimmer,
		white_mask
	);

	COLOR = vec4(final_color, tex.a * tint.a);
}