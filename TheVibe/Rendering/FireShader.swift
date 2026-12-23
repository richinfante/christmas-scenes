import SpriteKit

/// Procedural fire on a sprite: warped fractal noise scrolling upward, shaped to be strongest at
/// the bottom and to break into tongues toward the top. Used for the sheet of flame in front of
/// the logs, where individual particle sprites can't form a convincing continuous fire.
enum FireShader {
    static func make(intensity: Float, seed: Float) -> SKShader {
        let shader = SKShader(source: source)
        shader.uniforms = [
            SKUniform(name: "u_intensity", float: intensity),
            SKUniform(name: "u_seed", float: seed),
            // The scene's own clock (see AmbientScene), not u_time, so it's driven like everything else.
            SKUniform(name: "u_clock", float: 0),
        ]
        return shader
    }

    private static let source = """
    float hash(vec2 p) {
        p = fract(p * vec2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    float noise(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        vec2 u = f * f * (3.0 - 2.0 * f);
        float a = hash(i);
        float b = hash(i + vec2(1.0, 0.0));
        float c = hash(i + vec2(0.0, 1.0));
        float d = hash(i + vec2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    float fbm(vec2 p) {
        float v = 0.0;
        float a = 0.5;
        for (int i = 0; i < 5; i++) {
            v += a * noise(p);
            p = p * 2.03 + vec2(1.7, 9.2);
            a *= 0.5;
        }
        return v;
    }

    void main() {
        vec2 uv = v_tex_coord;            // 0..1, y up
        float t = u_clock + u_seed;

        // Noise coordinates: stretched horizontally into tongues, scrolling up.
        vec2 q = vec2(uv.x * 7.0, uv.y * 2.4 - t * 1.6);
        // Domain warp for licking, turbulent motion.
        vec2 warp = vec2(fbm(q + vec2(0.0, t * 0.4)), fbm(q + vec2(5.2, 1.3 - t * 0.3)));
        float n = fbm(q + warp * 1.6);

        // Strongest at the bottom, thinning with height; noise carves it into tongues.
        float body = (1.0 - uv.y) * 1.35 - 0.15;
        float f = clamp(body + (n - 0.5) * 1.5, 0.0, 1.0);
        f = smoothstep(0.18, 0.85, f);

        // Soft ends left and right, and fade the very bottom so it rises out of the wood.
        f *= smoothstep(0.0, 0.16, uv.x) * smoothstep(1.0, 0.84, uv.x);
        f *= smoothstep(0.0, 0.24, uv.y);

        vec3 deep = vec3(0.75, 0.16, 0.03);
        vec3 mid = vec3(1.0, 0.52, 0.12);
        vec3 hot = vec3(1.0, 0.9, 0.62);
        vec3 col = mix(deep, mid, smoothstep(0.1, 0.55, f));
        col = mix(col, hot, smoothstep(0.6, 1.0, f));

        float a = f * u_intensity;
        gl_FragColor = vec4(col * a, a);
    }
    """
}
