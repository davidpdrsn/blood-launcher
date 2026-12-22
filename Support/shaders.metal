#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 pos [[position]];
};

vertex VertexOut fill_vs(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return { float4(p * 2.0 - 1.0, 0.0, 1.0) };
}

static float3 srgb_to_linear(float3 x) {
    float3 v = clamp(x, 0.0, 1.0);
    return select(pow((v + 0.055) / 1.055, float3(2.4)), v / 12.92, v <= 0.04045);
}

static float4 premultiply(float4 c) {
    float a = clamp(c.a, 0.0, 1.0);
    return float4(clamp(c.rgb, 0.0, 1.0) * a, a);
}

static float sd_rounded(float2 p, float2 half_size, float radius) {
    float r = min(radius, min(half_size.x, half_size.y));
    float2 q = abs(p) - half_size + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

struct Box {
    float4 rect;
    float4 top;
    float4 bottom;
    float4 edge_top;
    float4 edge_bottom;
    float radius;
    float border;
    float sigma;
    float turn;
};

fragment float4 box_fs(VertexOut in [[stage_in]], constant Box &b [[buffer(0)]]) {
    float2 half_size = b.rect.zw * 0.5;
    float2 p = in.pos.xy - b.rect.xy - half_size;
    float c = cos(b.turn);
    float s = sin(b.turn);
    p = float2(c * p.x + s * p.y, c * p.y - s * p.x);
    float d = sd_rounded(p, half_size, b.radius);
    float t = clamp((in.pos.y - b.rect.y) / max(b.rect.w, 1.0), 0.0, 1.0);
    float4 fill = mix(b.top, b.bottom, t);
    float cov = clamp(0.5 - d, 0.0, 1.0);
    if (b.border <= 0.0) return fill * cov;
    float4 edge = mix(b.edge_top, b.edge_bottom, t);
    float ring = max(cov - clamp(0.5 - (d + b.border), 0.0, 1.0), 0.0);
    float under = clamp(0.5 - (d + (edge.a > 0.999 ? b.border * 0.5 : 0.0)), 0.0, 1.0);
    return edge * ring + fill * (under * (1.0 - edge.a * ring));
}

static float gaussian(float x, float sigma) {
    return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * 3.14159265) * sigma);
}

static float2 erf2(float2 x) {
    float2 s = sign(x);
    float2 a = abs(x);
    float2 r = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    r = r * r;
    return s - s / (r * r);
}

static float shadow_x(float x, float y, float sigma, float radius, float2 half_size) {
    float delta = min(half_size.y - radius - abs(y), 0.0);
    float curved = half_size.x - radius + sqrt(max(0.0, radius * radius - delta * delta));
    float2 integral = 0.5 + 0.5 * erf2((x + float2(-curved, curved)) * (sqrt(0.5) / sigma));
    return integral.y - integral.x;
}

fragment float4 shadow_fs(VertexOut in [[stage_in]], constant Box &b [[buffer(0)]]) {
    float2 half_size = b.rect.zw * 0.5;
    float2 p = in.pos.xy - b.rect.xy - half_size;
    float radius = min(b.radius, min(half_size.x, half_size.y));
    float lo = p.y - half_size.y;
    float hi = p.y + half_size.y;
    float start = clamp(-3.0 * b.sigma, lo, hi);
    float end = clamp(3.0 * b.sigma, lo, hi);
    float stride = (end - start) / 4.0;
    float y = start + stride * 0.5;
    float v = 0.0;
    for (int i = 0; i < 4; i++) {
        v += shadow_x(p.x, p.y - y, b.sigma, radius, half_size) * gaussian(y, b.sigma) * stride;
        y += stride;
    }
    return b.top * v;
}

fragment float4 picture_fs(VertexOut in [[stage_in]], constant Box &b [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 half_size = b.rect.zw * 0.5;
    float cov = clamp(0.5 - sd_rounded(in.pos.xy - b.rect.xy - half_size, half_size, b.radius), 0.0, 1.0);
    return src.sample(s, (in.pos.xy - b.top.xy) / b.top.zw) * cov;
}

struct Led {
    float4 rect;
    float scale;
    float caret;
    float anchor;
    float flash;
    uint flags;
    uint pairs[60];
};

constant uint CLIPBOARD[11] = { 0x0f8, 0x104, 0x3fe, 0x401, 0x401, 0x4f9, 0x401, 0x439, 0x401, 0x401, 0x3fe };

static float3 lamp(int2 cell, constant Led &led) {
    int x = cell.x;
    int y = cell.y;
    if (x < 0 || x > 136 || abs(y) > 5) return 0.0;
    float3 white = float3(1.0, 0.99, 0.96);
    float3 orange = float3(1.0, 0.40, 0.16);
    if (x <= 10) {
        if ((led.flags & 2) != 0) return (CLIPBOARD[y + 5] & (1u << uint(x))) != 0 ? white : float3(0.0);
        float radius = length(float2(cell - int2(4, -1)));
        if ((radius >= 2.7 && radius < 3.45) || (x >= 6 && x <= 9 && x == y + 5)) return white;
    }
    bool placeholder = (led.flags & 1) != 0;
    int local = x - (placeholder ? 17 : 15);
    int caret = int(led.caret) * 6;
    int anchor = int(led.anchor) * 6;
    int cursor = placeholder ? -2 : caret;
    if (local == cursor && abs(y) <= 4 && caret == anchor) return orange * (1.0 + led.flash * 0.45);
    bool selected = local >= max(0, min(caret, anchor)) && local < max(caret, anchor);
    int column = local - ((!placeholder && local >= caret && caret == anchor) ? 2 : 0);
    int row = y + 4;
    if (column >= 0 && column < 120 && row >= 0 && row < 10) {
        uint bits = led.pairs[column / 2];
        if (((bits >> uint(row + (column % 2) * 10)) & 1u) != 0) {
            float pulse = led.flash * clamp(1.0 - abs(float(local - caret + 4)) / 9.0, 0.0, 1.0);
            return placeholder ? float3(0.48) : mix(white, orange, pulse * 0.62);
        }
    }
    return selected ? orange * 0.45 : float3(0.0);
}

fragment float4 led_fs(VertexOut in [[stage_in]], constant Led &led [[buffer(0)]]) {
    float2 local = in.pos.xy - led.rect.xy;
    float2 half_size = led.rect.zw * 0.5;
    float cover = clamp(0.5 - sd_rounded(local - half_size, half_size, half_size.y), 0.0, 1.0);
    if (cover <= 0.0) return 0.0;
    bool clipboard = (led.flags & 2) != 0;
    float2 offset = local / led.scale - float2(22.0, 32.0);
    bool icon = clipboard && offset.x < 35.0;
    float pitch = icon ? 2.65 : 3.0;
    float2 p = (offset + float2(clipboard && !icon ? 2.0 : 0.0, 0.0)) / pitch;
    float2 pixel = round(p);
    float2 d = p - pixel;
    float3 lit = lamp(int2(pixel), led);
    float brightness = max(lit.r, lit.g);
    float r = mix(0.26, 1.17 / pitch, smoothstep(0.1, 0.36, brightness));
    float edge = 0.55 / (pitch * led.scale);
    float mask = 1.0 - smoothstep(r - edge, r + edge, length(d));
    float halo = exp(-dot(d, d) * 3.8) * brightness * 0.33;
    float2 neighbor = pixel + (abs(d.x) > abs(d.y) ? float2(sign(d.x), 0.0) : float2(0.0, sign(d.y)));
    float3 spill = lamp(int2(neighbor), led) * 0.13 * exp(-dot(p - neighbor, p - neighbor) * 1.5);
    float3 black = float3(0.027, 0.027, 0.032) + 0.067 * pow(1.0 - local.y / led.rect.w, 2.3);
    return premultiply(float4(min(1.0, black + spill + lit * (mask + halo)), 1.0)) * cover;
}

struct Frame {
    float4 panel;
    float2 viewport;
    float scale;
    float progress;
    int animation;
    int backdrop;
};

static float4 sample_srgb(constant Frame &u, texture2d<float> src, float2 uv) {
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    float4 c = src.sample(s, (u.panel.xy + uv * u.panel.zw) / u.viewport);
    return c.a <= 0.0 ? float4(0.0) : float4(c.rgb / c.a, c.a);
}

static float4 anim_soft_aperture(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = clamp(u.progress, 0., 1.);
    const auto size = u.panel.zw;
    const auto center = float2(0.5 * size.x, 32.);
    const auto p = uv0 * size - center;

    const auto width = mix(0.78, 1., smoothstep(0., 0.45, t));
    const auto height = mix(0.045, 1., smoothstep(0.06, 0.87, t));
    const auto q = p / float2(width, height);
    const auto source = sample_srgb(u, src, mix((center + q) / size, uv0, step(0.87, t)));

    const auto cap = max(abs(q.x) - (center.x - 32.), 0.);
    const auto edge = height * sqrt(max(0., 1024. - cap * cap));
    const auto inset = edge - abs(p.y);
    const auto rim = smoothstep(-0.25, 0.4, inset) * (1. - smoothstep(0.7, 1.65, inset));
    const auto warmth = 0.74 * (1. - smoothstep(0.28, 0.88, t));
    const auto ink = mix(float3(0.045), source.rgb, smoothstep(0.25, 0.76, t));
    const auto rgb = mix(ink, float3(1., 0.59, 0.19), rim * warmth);
    const auto results = smoothstep(34., 38., q.y);
    const auto opacity = smoothstep(0., 0.16, t) * mix(1., smoothstep(0.48, 0.9, t), results);
    return premultiply(float4(rgb, source.a * opacity));
}

static float4 anim_traveling_edge(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = clamp(u.progress, 0., 1.);
    const auto source = sample_srgb(u, src, uv0);
    const auto size = u.panel.zw;
    const auto p = uv0 * size;
    const auto x = clamp(p.x, 0., size.x);
    const auto cell = floor(float2(x, p.y) / 4.);

    const auto row = fract(52.982 * fract(cell.y * 0.06711 + 0.13));
    const auto lead = floor(5. * row) - 2.;
    const auto front = mix(-24., size.x + 24., t);
    const auto depth = front - 4. * (cell.x + 0.5 - lead);
    const auto reveal = smoothstep(-6., 6., depth);

    const auto panel = smoothstep(0.35, 0.85, source.a);
    const auto shadow = smoothstep(-24., 24., front - x);
    const auto alpha = source.a * mix(shadow, reveal, panel);
    const auto rim = 1. - smoothstep(1., 7., abs(depth - 4.));
    const auto rgb = mix(source.rgb, float3(1., 0.42, 0.09), 0.78 * rim * panel);
    return premultiply(float4(rgb, alpha));
}

static float4 focus_block(float2 p, float side, float4 source, constant Frame &u, texture2d<float> src) {
    const auto cell = floor(p / side);
    const auto sample_uv = (cell + 0.5) * side / u.panel.zw;
    const auto block = sample_srgb(u, src, sample_uv);
    const auto variation = fract(52.982 * fract(dot(cell, float2(0.06711, 0.00584))));
    const auto tint = float3(0.078, 0.038, 0.012) * (0.25 + variation);
    const auto mosaic = float4((block.rgb + tint) * block.a, block.a);
    return mix(source, mosaic, smoothstep(0.35, 0.85, max(source.a, block.a)));
}

static float4 anim_focus(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = u.progress;
    if (t <= 0.0) { return float4(0.0); }
    const auto sharp = sample_srgb(u, src, uv0);
    if (t >= 1.0) { return premultiply(sharp); }

    const auto p = uv0 * u.panel.zw;
    const auto source = float4(sharp.rgb * sharp.a, sharp.a);
    const auto level = clamp((t - 0.12) * 4.8, 0.0, 3.0);
    const auto side = 16.0 * exp2(-floor(level));
    const auto coarse = focus_block(p, side, source, u, src);
    const auto fine = focus_block(p, side * 0.5, source, u, src);
    const auto blocks = mix(coarse, fine, smoothstep(0.0, 1.0, fract(level)));
    const auto color = mix(blocks, source, smoothstep(0.24, 0.94, t));
    const auto opacity = smoothstep(0.0, 0.62, t);
    return premultiply(float4(color.rgb / max(color.a, 0.00001), color.a * opacity));
}

static float4 anim_spring(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = clamp(u.progress, 0., 1.);
    const auto size = u.panel.zw;
    const auto pivot = float2(0.5 * size.x, 32.);
    const auto p = uv0 * size - pivot;

    const auto scale = 1. - 0.12 * (1. - smoothstep(0., 0.55, t))
                   + 0.016 * (smoothstep(0., 0.55, t) - smoothstep(0.55, 1., t));
    const auto q = p / scale;

    const auto ends = smoothstep(0.52, 0.94, abs(q.x) / pivot.x);
    const auto snap = (0.42 + 0.58 * ends) * (1. - smoothstep(0.12, 0.46 + 0.18 * ends, t));
    const auto cell = (floor(q / 3.) + float2(0.5)) * 3.;
    const auto uv = uv0 + (mix(q, cell, snap) - p) / size;
    const auto source = sample_srgb(u, src, uv);
    const auto opacity = smoothstep(0., 0.51, t);
    return premultiply(float4(source.rgb, source.a * opacity));
}

static float4 anim_shutters(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = u.progress;
    const auto y = uv0.y * u.panel.zw.y;

    const auto distance = abs(y - 32.);
    const auto pair = step(13., distance) + step(23., distance);
    const auto delay = 0.15 * pair;
    const auto travel = select(8. + 5. * pair, -15., pair == 1.);
    const auto remaining = 1. - smoothstep(delay, delay + 0.70, t);
    const auto dx = travel * remaining * remaining;
    const auto source = sample_srgb(u, src, uv0 - float2(dx / u.panel.zw.x, 0.));
    const auto opacity = smoothstep(delay, delay + 0.46, t);
    return premultiply(float4(source.rgb, source.a * opacity));
}

static float4 anim_halo(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = u.progress;
    const auto source = sample_srgb(u, src, uv0);
    if (t <= 0.) { return float4(0.); }
    if (t >= 1.) { return premultiply(source); }

    const auto radius = 32.;
    const auto straight = 0.5 * u.panel.zw.x - radius;
    const auto p = uv0 * u.panel.zw - float2(0.5 * u.panel.zw.x, radius);
    const auto cap = abs(p.x) - straight;
    const auto edge = length(float2(max(cap, 0.), p.y)) - radius;
    const auto base = source.a * smoothstep(0., 0.48, t);
    if (abs(edge) > 10.) { return premultiply(float4(source.rgb, base)); }

    const auto y = select(-p.y, p.y, p.x >= 0.);
    const auto arc = radius * atan2(y, max(cap, 0.)) + sign(y) * max(-cap, 0.);
    const auto period = 2. * straight + 3.14159265 * radius;
    const auto offset = arc - mix(-180., 180., t);
    const auto along = offset - period * round(offset / period);
    const auto width = select(76., 30., along > 0.);
    const auto trail = exp(-along * along / (width * width));
    const auto pulse = smoothstep(0., 0.20, t) * (1. - smoothstep(0.67, 1., t));

    const auto d = edge + 0.65;
    const auto rim = exp(-d * d / 1.15);
    const auto halo = exp(-d * d / 19.);
    const auto light = pulse * trail * (0.73 * rim + 0.20 * halo);
    const auto amber = mix(float3(1., 0.49, 0.10), float3(1., 0.83, 0.49), rim * trail);
    const auto under = base * (1. - light);
    const auto alpha = under + light;
    const auto rgb = (source.rgb * under + amber * light) / max(alpha, 0.00001);
    return premultiply(float4(rgb, alpha));
}

static float cascade_delay(float column) {
    const auto x = fract(column * 0.1031 + 0.37);
    const auto y = x * (x + 33.33);
    return fract(y * (y + y));
}

static float4 anim_cascade(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = u.progress;
    const auto source = sample_srgb(u, src, uv0);
    if (t <= 0.) { return float4(0.); }
    if (t >= 1.) { return premultiply(source); }

    const auto cell = floor(uv0 * u.panel.zw / 4.);
    const auto group = cascade_delay(floor(cell.x / 3.) + 71.);
    const auto delay = 0.12 * group + 0.18 * cascade_delay(cell.x);

    const auto y = cell.y * 4. + 2.;
    const auto field = 0.52 * clamp(y / 64., 0., 1.);
    const auto results = 0.10 + 0.46 * clamp((y - 70.) / max(1., u.panel.zw.y - 70.), 0., 1.);
    const auto phase = t - delay - select(field, results, y >= 70.);
    const auto reveal = smoothstep(0., 0.14, phase);
    const auto tip = reveal * (1. - smoothstep(0.08, 0.14, phase));

    const auto panel = smoothstep(0.25, 0.80, source.a);
    const auto opacity = mix(smoothstep(0., 1., t), reveal, panel);
    const auto rgb = mix(source.rgb, float3(1., 0.77, 0.54), 0.34 * tip * panel);
    return premultiply(float4(rgb, source.a * opacity));
}

static float iris_radius(float2 p) {
    return length(float2(p.x, p.y + 64. * tanh(p.y / 32.)));
}

static float4 anim_iris(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = clamp(u.progress, 0., 1.);
    const auto source = sample_srgb(u, src, uv0);
    const auto origin = float2(34., 29.);
    const auto p = uv0 * u.panel.zw - origin;
    const auto reach = iris_radius(u.panel.zw - origin);
    const auto front = mix(-12., reach + 36., t * (1.55 - 0.55 * t));
    const auto depth = front - iris_radius(p);
    const auto fade = smoothstep(0., 0.09, t);
    const auto settle = smoothstep(0.82, 1., t);
    const auto reveal = mix(smoothstep(-24., 13., depth), 1., settle) * fade;

    const auto cell = round(p / 3.);
    const auto local = abs(p - 3. * cell);
    const auto pixel = 1. - smoothstep(0.94, 1.45, max(local.x, local.y));
    const auto band = front - iris_radius(3. * cell);
    const auto crest = 1. - smoothstep(1., 5., abs(band - 5.));
    const auto echo = 1. - smoothstep(0., 4., abs(band - 23.));
    const auto light = pixel * (0.82 * crest + 0.25 * echo) + 0.11 * exp(-abs(depth - 6.) / 11.);
    const auto ink = smoothstep(0.85, 1., source.a) * light * fade * (1. - settle);
    const auto rgb = mix(source.rgb, float3(1., 0.59, 0.21), ink);
    return premultiply(float4(rgb, source.a * reveal));
}

static float4 anim_echo(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = clamp(u.progress, 0., 1.);
    const auto down = float2(0., 1. / u.panel.zw.y);
    const auto glide = 14. * (1. - t) * (1. - t);
    const auto uv = uv0 - down * glide;
    const auto source = sample_srgb(u, src, uv);

    const auto lag = 6. * (1. - smoothstep(0.32, 0.94, t));
    const auto nearMask = smoothstep(0.4, 0.9, sample_srgb(u, src, uv - down * lag).a);
    const auto farMask = smoothstep(0.4, 0.9, sample_srgb(u, src, uv - down * lag * 2.).a);
    const auto pulse = smoothstep(0., 0.3, t) * (1. - smoothstep(0.4, 0.9, t));
    const auto edge = pulse * (1. - smoothstep(0.4, 0.9, source.a));
    const auto nearAlpha = 0.27 * edge * nearMask;
    const auto farAlpha = 0.13 * edge * farMask * (1. - nearMask);
    const auto baseAlpha = source.a * smoothstep(0., 0.66, t);
    const auto alpha = nearAlpha + farAlpha + baseAlpha * (1. - nearAlpha - farAlpha);
    const auto rgb = source.rgb * baseAlpha * (1. - nearAlpha - farAlpha)
            + float3(1., 0.69, 0.4) * nearAlpha + float3(1., 0.45, 0.19) * farAlpha;
    const auto color = float4(rgb / max(alpha, 0.000001), alpha);
    return premultiply(select(color, source, t == 1.));
}

static float4 anim_twin_gates(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = clamp(u.progress, 0., 1.);
    const auto size = u.panel.zw;
    const auto p = uv0 * size - float2(size.x * 0.5, 32.);
    const auto gap = 26. * (1. - smoothstep(0., 0.66, t));
    const auto source = sample_srgb(u, src, uv0 - float2(sign(p.x) * gap / size.x, 0.));

    const auto edge = abs(p.x) - gap;
    const auto coverage = smoothstep(-0.65, 0.65, edge) + 1. - smoothstep(-0.65, 0.65, abs(p.x) + gap);
    const auto alpha = source.a * min(coverage, 1.) * smoothstep(0., 0.48, t);

    const auto settle = smoothstep(0.65, 1., t);
    const auto field = 1. - smoothstep(16., 31., abs(p.y) + 30. * settle);
    const auto light = smoothstep(0.1, 0.64, t) * (1. - settle) * field;
    const auto rim = 0.72 * exp(-edge * edge / 1.35) + 0.16 * exp(-abs(edge) / 5.);
    const auto rgb = mix(source.rgb, float3(1., 0.48, 0.15), light * rim);
    return premultiply(float4(rgb, alpha));
}

static float noise(float2 p) {
    return fract(52.982 * fract(dot(p, float2(0.06711, 0.00584))));
}

static float4 anim_burst(float2 uv0, constant Frame &u, texture2d<float> src) {
    const auto t = u.progress;
    const auto size = u.panel.zw;
    const auto origin = float2(0.5 * size.x, 32.);
    const auto p = uv0 * size - origin;
    const auto cell = floor(p / 3.);
    const auto spark = noise(cell);
    const auto lane = noise(float2(cell.y, 13.));
    const auto heat = smoothstep(0., 0.15, t) * (1. - smoothstep(0.70, 1., t));

    const auto height = 0.035 + 0.965 * smoothstep(0.12, 0.68, t);
    const auto q = float2(p.x, p.y / height);
    const auto source = sample_srgb(u, src, (origin + q) / size);
    const auto front = 0.5 * size.x * (1.55 * t - 0.22 * lane);
    const auto distance = front - abs(p.x);
    const auto reveal = smoothstep(-8., 14., distance - 12. * spark);
    const auto beam = exp(-abs(p.y) / 3. - max(0., abs(p.x) - 2. * front) / 10.)
             * (1. - smoothstep(0.22, 0.58, t));

    const auto spread = exp(-abs(distance) / 25. - max(0., abs(p.y) - 32. * height) / 8.);
    const auto ember = spread * (0.28 + 1.65 * step(0.68, spark));
    const auto glow = heat * (ember + beam);
    const auto orange = float3(1., 0.32, 0.055);
    const auto fire = mix(orange, float3(1., 0.96, 0.74), smoothstep(0.34, 0.95, glow));
    const auto rgb = source.rgb + orange * (1. - height) * heat + fire * glow * 1.7;
    const auto alpha = max(source.a * reveal * smoothstep(0., 0.08, t), glow);
    return premultiply(float4(rgb, alpha));
}

static float4 animate(float2 uv, constant Frame &u, texture2d<float> src) {
    switch (u.animation) {
        case 1: return anim_soft_aperture(uv, u, src);
        case 2: return anim_traveling_edge(uv, u, src);
        case 3: return anim_focus(uv, u, src);
        case 4: return anim_spring(uv, u, src);
        case 5: return anim_shutters(uv, u, src);
        case 6: return anim_halo(uv, u, src);
        case 7: return anim_cascade(uv, u, src);
        case 8: return anim_iris(uv, u, src);
        case 9: return anim_echo(uv, u, src);
        case 10: return anim_twin_gates(uv, u, src);
        case 11: return anim_burst(uv, u, src);
        default: return premultiply(sample_srgb(u, src, uv));
    }
}

static float3 backdrop(float2 pos, float2 size) {
    float2 dir = float2(sin(2.15), -cos(2.15));
    float reach = abs(size.x * dir.x) + abs(size.y * dir.y);
    float t = 0.5 + dot(pos - size * 0.5, dir) / reach;
    const float stops[5] = { 0.0, 0.32, 0.46, 0.8, 1.0 };
    const float3 inks[5] = {
        float3(0x29, 0x2d, 0x34) / 255.0, float3(0x51, 0x55, 0x5c) / 255.0,
        float3(0x34, 0x38, 0x3e) / 255.0, float3(0x41, 0x45, 0x4b) / 255.0,
        float3(0x21, 0x23, 0x29) / 255.0,
    };
    float3 c = inks[0];
    for (int i = 0; i < 4; i++) {
        c = mix(c, inks[i + 1], clamp((t - stops[i]) / (stops[i + 1] - stops[i]), 0.0, 1.0));
    }
    return c;
}

fragment float4 frame_fs(VertexOut in [[stage_in]], constant Frame &u [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    float2 pt = in.pos.xy / u.scale;
    float4 c;
    if (u.progress >= 1.0) {
        c = src.read(uint2(in.pos.xy));
    } else {
        c = animate((pt - u.panel.xy) / u.panel.zw, u, src);
    }
    if (u.backdrop != 0) c = float4(c.rgb + backdrop(pt, u.viewport) * (1.0 - c.a), 1.0);
    return float4(srgb_to_linear(c.rgb), c.a);
}
