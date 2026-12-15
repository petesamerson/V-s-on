shader_type canvas_item;

uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float fragment_count = 18.0;
uniform float intensity = 1.0;
uniform vec4 burst_color : source_color = vec4(1.0);

float random_value(vec2 position) {
	return fract(
		sin(dot(position, vec2(12.9898, 78.233)))
		* 43758.5453
	);
}

void fragment() {
	vec4 base = COLOR;

	vec2 grid = floor(UV * fragment_count);
	float noise = random_value(grid);

	vec2 center = (grid + 0.5) / fragment_count;
	float distance_from_center = length(center - vec2(0.5));

	float threshold =
		noise * 0.65 +
		distance_from_center * 0.49;

	float destruction = progress * 1.12;

	float remaining = step(destruction, threshold);

	float edge = 1.0 - smoothstep(
		0.0,
		0.16,
		threshold - destruction
	);

	edge *= smoothstep(0.0, 0.08, progress);

	vec3 glow = mix(
		burst_color.rgb,
		vec3(1.0),
		0.65
	);

	base.rgb = mix(
		base.rgb,
		glow * intensity,
		edge
	);

	base.a *= remaining;

	COLOR = base;
}