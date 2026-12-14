shader_type sky;
// EXR ImageTextures contain LINEAR HALF data. No source_color/sRGB decode.
uniform sampler2D beauty : filter_linear, repeat_enable;
uniform sampler2D ibl : filter_linear, repeat_enable;
uniform vec2 panorama_size = vec2(2048.0, 1024.0);

void sky() {
    vec3 d = normalize(EYEDIR);
    // CONTRACT.md: -Z = seam, +X = 0.25, +Z = 0.5, -X = 0.75.
    // Do not assume SKY_COORDS follows this convention.
    float u = 0.0;
    if (abs(d.x) + abs(d.z) > 0.0000001) {
        u = fract(atan(d.x, -d.z) / TAU + 1.0);
    }
    float v = acos(clamp(d.y, -1.0, 1.0)) / PI;
    // Repeat in longitude, clamp at pixel centres in latitude (no pole wrapping).
    v = clamp(v, 0.5 / panorama_size.y, 1.0 - 0.5 / panorama_size.y);
    if (AT_CUBEMAP_PASS) {
        COLOR = texture(ibl, vec2(u, v)).rgb;
    } else {
        COLOR = texture(beauty, vec2(u, v)).rgb;
    }
}
