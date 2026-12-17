shader_type canvas_item;
render_mode unshaded;

uniform float shimmer_strength : hint_range(0.0, 0.4) = 0.2;
uniform float shimmer_speed : hint_range(0.0, 2.0) = 0.8;

uniform bool reduce_animation = false;

uniform vec4 blue_power : source_color = vec4(
	0.4, 0.898, 1.0, 1.0
);

uniform vec4 red_power : source_color = vec4(
	1.0, 0.439, 0.439, 1.0
);

uniform float power_blend = 0.1;


void vertex() {
	// Only animate tile fills.
	if (UV.x >= 2.0 && UV.y >= 2.0) {
		float phase = UV.x - 2.0;

		// Outward traveling wave.
		float wave = 0.5 + 0.5 * cos(
			TIME * shimmer_speed * 1.6 - phase
		);

		float pulse = reduce_animation ? 0.0 : wave * wave;

		pulse *= clamp(
			shimmer_strength * 5.0,
			0.0,
			1.0
		);

		if (UV.y < 3.5) {
			// Animate between normal and powered vision.
			vec3 powered = (
				UV.y < 2.5
				? blue_power.rgb
				: red_power.rgb
			);

			COLOR.rgb = mix(
				COLOR.rgb,
				powered,
				power_blend * pulse
			);
		} else {
			// Subtle animation for unexplored tiles.
			COLOR.rgb *= 1.0 + 0.16 * pulse;
		}

		UV = vec2(0.0);
	}
}