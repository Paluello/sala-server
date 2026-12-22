/// The shaders of the 3D hall. They are kept as text and compiled when the hall opens, so the app builds
/// without Xcode's separate Metal toolchain. The film on screen is the only real light: every surface reads
/// six average colours of the picture, so seats and walls change with what is showing.
enum HallShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Frame {
        float4x4 viewProjection;
        float4 eye;
        float4 light[6];
        float4 place[6];
        float4 room;     // house lights, dim, screen on, curtain open
        float4 more;     // time, camera z limit for the seats, -, -
    };
    struct Item { float4 color; float4 info; };
    struct Vertex { packed_float3 p; packed_float3 n; packed_float2 uv; };
    struct Inter { float4 position [[position]]; float3 p; float3 n; float2 uv; };

    vertex Inter plainVertex(uint id [[vertex_id]], const device Vertex *v [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
        Inter o; o.p = float3(v[id].p); o.n = float3(v[id].n); o.uv = float2(v[id].uv);
        o.position = f.viewProjection * float4(o.p, 1); return o;
    }

    vertex Inter seatVertex(uint id [[vertex_id]], uint i [[instance_id]], const device Vertex *v [[buffer(0)]],
                            constant Frame &f [[buffer(1)]], const device float4 *seat [[buffer(3)]]) {
        float3 p = float3(v[id].p), n = float3(v[id].n); float4 s = seat[i];
        float c = cos(s.w), k = sin(s.w);
        Inter o;
        o.p = float3(p.x * c + p.z * k, p.y, -p.x * k + p.z * c) + s.xyz;
        o.n = float3(n.x * c + n.z * k, n.y, -n.x * k + n.z * c);
        if (s.z > f.more.y) o.p = float3(0, -9, 0);   // rows level with the viewer would fill the picture
        o.uv = float2(v[id].uv); o.position = f.viewProjection * float4(o.p, 1); return o;
    }

    vertex Inter curtainVertex(uint id [[vertex_id]], const device Vertex *v [[buffer(0)]], constant Frame &f [[buffer(1)]],
                               constant Item &item [[buffer(2)]]) {
        float u = v[id].uv[0], side = item.info.x, open = f.room.w;
        float a = mix(0.0, 6.35, open), b = mix(7.6, 1.5, open), k = u * 52.0, amp = mix(0.13, 0.3, open);
        Inter o;
        o.p = float3(side * (a + u * b), v[id].p[1], 0.5 + sin(k) * amp + sin(k * 0.37) * amp * 0.5);
        o.n = normalize(float3(-side * cos(k) * amp * 52.0 / b * 0.55, 0, 1));
        o.uv = float2(v[id].uv); o.position = f.viewProjection * float4(o.p, 1); return o;
    }

    static float3 screenLight(constant Frame &f, float3 q, float3 m) {
        float3 s = 0;
        for (int i = 0; i < 6; i++) {
            float3 d = f.place[i].xyz - q; float r = length(d); d /= r;
            s += f.light[i].rgb * max(dot(m, d) * 0.92 + 0.08, 0.0) * max(-d.z + 0.12, 0.0) / (r * r + 2.0);
        }
        return s * 44.0 * f.room.z;
    }
    static float4 finish(constant Frame &f, float3 c) {
        c *= f.room.y; c = 1.0 - exp(-c * 1.5);
        return float4(pow(c, float3(0.4545)), 1);
    }
    constant float3 warm = float3(1.0, 0.62, 0.34);

    fragment float4 wallFragment(Inter i [[stage_in]], constant Frame &f [[buffer(1)]]) {
        float house = f.room.x, x = i.uv.x * 4.2, s = fract(x);
        float e = smoothstep(0.0, 0.12, s) * smoothstep(1.0, 0.88, s);
        float far = smoothstep(0.25, 0.9, fwidth(x));             // far slats melt together instead of flickering
        e = mix(e, 0.8, far);
        float3 al = mix(float3(0.05, 0.022, 0.024), float3(0.34, 0.15, 0.12), e);
        float3 m = normalize(normalize(i.n) + float3(sin(s * 6.283) * 0.35 * (1.0 - far), 0, 0));
        float3 c = al * screenLight(f, i.p, m) * 1.5;
        c += al * warm * house * (0.75 * exp(-max(i.p.y - 0.2, 0.0) * 0.42) + 1.25 * exp(-max(9.4 - i.p.y, 0.0) * 0.7) + 0.05);
        return finish(f, c);
    }
    fragment float4 floorFragment(Inter i [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> soft [[texture(0)]]) {
        constexpr sampler smp(filter::linear, address::clamp_to_edge);
        float3 al = float3(0.09, 0.035, 0.04), m = float3(0, 1, 0), v = normalize(f.eye.xyz - i.p);
        float3 c = al * screenLight(f, i.p, m) + al * warm * f.room.x * 0.09;
        float3 d = reflect(-v, m);
        if (d.z < 0.0) {
            float3 h = i.p + d * (-i.p.z / d.z); float2 q = float2(h.x / 12.0 + 0.5, (h.y - 1.2) / 6.75);
            float k = smoothstep(-0.15, 0.12, q.x) * smoothstep(1.15, 0.88, q.x) * smoothstep(-0.12, 0.1, q.y);
            float3 g = soft.sample(smp, clamp(float2(q.x, 1.0 - q.y), 0.02, 0.98)).rgb;
            c += g * g * 0.2 * k * f.room.z * exp(-i.p.z * 0.12);
        }
        return finish(f, c);
    }
    fragment float4 seatFragment(Inter i [[stage_in]], constant Frame &f [[buffer(1)]]) {
        float3 m = normalize(i.n), v = normalize(f.eye.xyz - i.p), al = float3(0.5, 0.035, 0.05), l = screenLight(f, i.p, m);
        float rim = pow(1.0 - max(dot(m, v), 0.0), 3.0);
        float3 c = al * l * 1.35 + l * rim * 0.5;
        c += al * warm * f.room.x * (0.1 + 0.16 * max(m.y, 0.0) + 0.07 * max(m.z, 0.0)) + al * 0.006;
        return finish(f, c);
    }
    fragment float4 curtainFragment(Inter i [[stage_in]], constant Frame &f [[buffer(1)]]) {
        float3 m = normalize(i.n), al = float3(0.55, 0.03, 0.045);
        float3 c = al * warm * f.room.x * (0.18 + 0.75 * exp(-i.p.y * 0.28) + 0.4 * exp(-(9.0 - i.p.y) * 0.5)) * (0.25 + 0.75 * max(m.z, 0.0));
        c += al * screenLight(f, i.p + float3(0, 0, 1.2), m) * 0.25;
        return finish(f, c);
    }
    fragment float4 ceilingFragment(Inter i [[stage_in]], constant Frame &f [[buffer(1)]]) {
        float g = smoothstep(0.0, 0.06, abs(fract(i.p.z * 0.42) - 0.5));
        float3 al = float3(0.13, 0.07, 0.07) * mix(0.3, 1.0, g);
        return finish(f, al * screenLight(f, i.p, normalize(i.n)) * 1.6 + al * warm * f.room.x * 0.22);
    }
    fragment float4 frontFragment(Inter i [[stage_in]], constant Frame &f [[buffer(1)]]) {
        return finish(f, float3(0.05, 0.02, 0.022) * warm * f.room.x * (0.5 * exp(-i.p.y * 0.3) + 0.2));
    }
    fragment float4 solidFragment(Inter i [[stage_in]], constant Item &item [[buffer(2)]]) { return item.color; }

    // The picture breathes very slowly, like a held shot, so the screen never looks like a poster.
    fragment float4 screenFragment(Inter i [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> film [[texture(0)]]) {
        constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float t = f.more.x; float z = 1.0 - f.more.z * (0.035 + 0.035 * sin(t * 0.09));
        float2 q = (i.uv - 0.5) * z + 0.5 + f.more.z * float2(sin(t * 0.07) * 0.012, cos(t * 0.05) * 0.008);
        return float4(film.sample(smp, q).rgb * f.room.z, 1);
    }
    fragment float4 cardFragment(Inter i [[stage_in]], constant Item &item [[buffer(2)]], texture2d<float> art [[texture(0)]]) {
        constexpr sampler smp(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);
        return float4(art.sample(smp, i.uv).rgb * item.color.rgb, 1);
    }
    fragment float4 signFragment(Inter i [[stage_in]], constant Item &item [[buffer(2)]], texture2d<float> art [[texture(0)]]) {
        constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float a = art.sample(smp, i.uv).a * item.color.a;
        return float4(item.color.rgb * a, a);
    }
    fragment float4 haloFragment(Inter i [[stage_in]], constant Item &item [[buffer(2)]]) {
        float d = length(i.uv - 0.5) * 2.0, g = pow(max(1.0 - d, 0.0), 1.4);
        return float4(item.color.rgb * item.color.a * g, 0);
    }
    """
}
