// mvfg.hlsl - larp's own frame generation from the title's motion vectors and depth (crate::mvfg).
// Originally ported from ps5-mvfg (native/m3b3/mvfg.comp) and upgraded with the Dec 6-9 GTA VI
// driving overhaul: #182 fill_fix (strict MV rejection even on holes, A-guided hole warp, still-
// object bumper/plate/light guard), TEST 5J shadow edge (warped luminance-matched sample instead of
// frozen unwarped box around the car), bumper-holes r17/r18 shadow hold with car-vector tracking
// gated by TEST 5V ground-travel cue (Pass 8), TEST 5O/5Q2/5Q3/5Q5 exit-band gradient continuation
// + seam brightness match + 12 px feather, and true HUDLess clean-world mode (Pass 7 interface).
//
// Convention: motion vectors in render pixels after the title's scale, pointing from frame B
// (newer, t = 1) to frame A (older, t = 0): A(p + m(p)) = B(p). Depth is kept as rz, 1 at the
// near plane and 0 at the far one (the title's own depth where inverted, else 1 - depth), so
// "farther" is "smaller" in every comparison.
//
// passes:
//   0 clear (keys and level 0, before each generated frame)
//   1 prep (B's motion dilated by nearest depth)
//   2 scatter keys (B's texels to time t, 2x2 footprint, nearest wins)
//   3 scatter motion (the winners)
//   4 pyramid down (farthest valid child)
//   5 pyramid up (holes take the parent)
//   6 resolve at the picture's size
//   7 interface: the title's interface put back over a frame generated from HUDless pictures
//   8 drive: 1-thread ground-travel cue & player vehicle vector/depth cache (TEST 5V / r18)

cbuffer Constants : register(b0)
{
    uint2 rsz;      // the size of B's motion and depth in use (render pixels)
    uint2 rszA;     // A's
    uint2 osz;      // the picture's size
    float2 vscale;  // B's motion vectors to render pixels
    float2 vscaleA; // A's
    float t;        // this generated frame's time, 0 (A) to 1 (B)
    uint level;     // passes 4 and 5: the finer level of the two
    uint flags;
    float nearp;    // the near and far plane distances
    float farp;
    uint pad0;
};

// flags
#define F_DEPTH_INVERTED 1u
#define F_HDR            2u          // the picture is linear scRGB (half float), not display-encoded
#define F_SHOW_B         4u          // no history (first frame, reset): the generated frame is B
#define F_NOGAP          8u
#define F_NOEDGE         16u
#define F_NOSHADE        32u
#define F_NOCORE         64u
#define F_NOBOTH         128u
#define F_MVFLIP         256u        // the title's vectors point the other way
#define F_HUDLESS        512u        // frameA/frameB are clean HUDless world scenes (Pass 7 restores UI)
#define F_NOFILLFIX      1024u       // disable #182 fill_fix (revert to pre-fill_fix hole/vis rules)
#define F_NOSHADOWEDGE   2048u       // disable TEST 5J luminance-matched warped shadow edge
#define F_NOSHADOWHOLD   4096u       // disable bumper-holes r18 shadow hold & car-vector tracking
#define F_NOTEMPORAL     8192u       // disable r17 two-sample temporal check
#define F_NOEXITFIX      16384u      // disable TEST 5O exit-band perspective gradient carry
#define F_NOEDGETOL      32768u      // disable TEST 5Q2/5Q3 4 px B-edge tolerance
#define F_NOSEAMFEATHER  65536u      // disable TEST 5Q3/5Q5 exit-band feather & brightness match
#define F_NOBANDGAIN     131072u     // disable TEST 5Q5 exit-band brightness match alone
#define F_HOLDALWAYS     262144u     // force r18 shadow hold even on foot (A/B debug)
#define F_KEEPSTILL      524288u     // keep legacy unwarped still-pixel rules even with F_HUDLESS
#define F_NOFRINGE       0x80000000u

Texture2D<float4> frameA : register(t0);
Texture2D<float4> frameB : register(t1);
Texture2D<float4> depthB : register(t2);
Texture2D<float4> mvB : register(t3);
Texture2D<float4> depthA : register(t4);
Texture2D<float4> mvA : register(t5);
RWTexture2D<float4> dil : register(u0);
RWBuffer<uint> keys : register(u1);
RWTexture2D<float4> lvl[7] : register(u2);
RWTexture2D<float4> outImg : register(u9);
RWBuffer<uint> driveState : register(u10); // [0]=(run<<8)|latch, [1]=asuint(carD), [2]=asuint(carM.x), [3]=asuint(carM.y)
SamplerState linearClamp : register(s0);

float rz_of(float d) { return (flags & F_DEPTH_INVERTED) != 0u ? d : 1.0 - d; }
float meters(float rz)
{
    const float n = min(nearp, farp), f = max(nearp, farp);
    const float far_inf = n / max(rz, 1e-9);
    const float finite = n * f / (n + max(rz, 0.0) * (f - n));
    return rz <= 0.0 ? 1e5 : ((f > 1e6 || f <= n) ? far_inf : finite);
}
float2 mv_of(Texture2D<float4> tex, int2 q, float2 s)
{
    const float2 m = tex.Load(int3(q, 0)).xy * s;
    return (flags & F_MVFLIP) != 0u ? -m : m;
}
float rzB(int2 q) { return rz_of(depthB.Load(int3(clamp(q, int2(0, 0), int2(rsz) - 1), 0)).x); }
float rzA(int2 q) { return rz_of(depthA.Load(int3(clamp(q, int2(0, 0), int2(rszA) - 1), 0)).x); }
float2 mB(int2 q) { return mv_of(mvB, clamp(q, int2(0, 0), int2(rsz) - 1), vscale); }
float2 mA(int2 q) { return mv_of(mvA, clamp(q, int2(0, 0), int2(rszA) - 1), vscaleA); }

#if PASS == 1 // ---------------- prep: dilate B's motion by nearest depth ----------------
[numthreads(8, 8, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    const int2 o = int2(id.xy);
    if (o.x >= int(rsz.x) || o.y >= int(rsz.y))
        return;
    float bd = -1.0;
    float2 bm = float2(0.0, 0.0);
    for (int dy = -1; dy <= 1; ++dy)
        for (int dx = -1; dx <= 1; ++dx)
        {
            const int2 q = o + int2(dx, dy);
            const float d = rzB(q);
            if (d > bd)
            {
                bd = d;
                bm = mB(q);
            }
        }
    // An object's edge texels carry a mix of its motion and the background's; they scattered half-way into the gap
    // beside it as a streak in the object's color. Where something clearly farther is within 2 texels, take, of the
    // texels about as near as the nearest, the one whose motion differs most from that farther thing's.
    if (bd > 0.0 && (flags & F_NOEDGE) == 0u)
    {
        const int2 DIRS[8] = { int2(1, 0), int2(1, 1), int2(0, 1), int2(-1, 1), int2(-1, 0), int2(-1, -1), int2(0, -1), int2(1, -1) };
        float2 ms[17];
        float ds[17];
        float fd = 1e30;
        float2 fm = float2(0.0, 0.0);
        for (int i = 0; i < 17; ++i)
        {
            const int2 q = o + (i == 0 ? int2(0, 0) : DIRS[(i - 1) & 7] * (1 + ((i - 1) >> 3)));
            ms[i] = mB(q);
            ds[i] = rzB(q);
            if (i > 0 && max(ds[i], 0.0) < fd)
            {
                fd = max(ds[i], 0.0);
                fm = ms[i];
            }
        }
        const float zn = meters(bd), zf = meters(fd);
        if (zf > zn * 1.2 + 0.1)
        {
            float best = -1.0;
            for (int j = 0; j < 17; ++j)
                if (ds[j] > bd * 0.9)
                {
                    const float e = length(ms[j] - fm);
                    if (e > best)
                    {
                        best = e;
                        bm = ms[j];
                    }
                }
        }
    }
    dil[o] = float4(bm, max(bd, 0.0), 1.0);
}
#elif PASS == 0 // ---------------- clear: keys and level 0 ----------------
[numthreads(8, 8, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    const int2 o = int2(id.xy);
    if (o.x >= int(rsz.x) || o.y >= int(rsz.y))
        return;
    keys[uint(o.y) * rsz.x + uint(o.x)] = 0u;
    lvl[0][o] = float4(0.0, 0.0, 0.0, 0.0);
}
#elif PASS == 2 || PASS == 3 // ---------------- scatter: B's texels to their place at time t ----------------
void splat(float2 pos, uint key, float4 v)
{
    const int2 f = int2(floor(pos));
    for (int j = 0; j < 4; ++j)
    {
        const int2 q = f + int2(j & 1, j >> 1);
        if (q.x < 0 || q.y < 0 || q.x >= int(rsz.x) || q.y >= int(rsz.y))
            continue;
        const uint i = uint(q.y) * rsz.x + uint(q.x);
#if PASS == 2
        uint was;
        InterlockedMax(keys[i], key, was);
#else
        if (keys[i] == key)
            lvl[0][q] = v;
#endif
    }
}
[numthreads(8, 8, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    const int2 o = int2(id.xy);
    if (o.x >= int(rsz.x) || o.y >= int(rsz.y))
        return;
    const float4 v = dil[o];
    if (v.w < 0.5)
        return;
    // The nearest texel wins a place, but depth is B's, and the road just behind a car has come nearer since the time
    // being generated: depths within 20 % tie (log steps), and of those the slower texel wins - what stands still on
    // screen is what was in front.
    uint key = 1u; // the sky (depth 0) still counts
    if (v.z > 0.0)
    {
        const int q = max(int(floor((log2(v.z) + 40.0) * 3.8018)), 0); // 1 / log2(1.2)
        key = ((uint(q) << 8) | uint(255 - min(int(length(v.xy)), 255))) + 1u;
    }
    splat(float2(o) + (1.0 - t) * v.xy, key, float4(v.xy, v.z, 1.0));
}
#elif PASS == 4 // ---------------- pyramid down: each cell = its farthest valid child ----------------
[numthreads(8, 8, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    uint sw, sh, dw, dh;
    lvl[level].GetDimensions(sw, sh);
    lvl[level + 1].GetDimensions(dw, dh);
    const int2 o = int2(id.xy);
    if (o.x >= int(dw) || o.y >= int(dh))
        return;
    float4 best = float4(0.0, 0.0, 0.0, 0.0);
    float bd = 1e30;
    for (int j = 0; j < 4; ++j)
    {
        const int2 q = o * 2 + int2(j & 1, j >> 1);
        if (q.x >= int(sw) || q.y >= int(sh))
            continue;
        const float4 v = lvl[level][q];
        if (v.w > 0.5 && v.z < bd)
        {
            bd = v.z;
            best = v;
        }
    }
    lvl[level + 1][o] = best;
}
#elif PASS == 5 // ---------------- pyramid up: a hole takes its border background or farthest parent ----------------
[numthreads(8, 8, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    uint fw, fh, pw, ph;
    lvl[level].GetDimensions(fw, fh);
    lvl[level + 1].GetDimensions(pw, ph);
    const int2 o = int2(id.xy);
    if (o.x >= int(fw) || o.y >= int(fh))
        return;
    if (lvl[level][o].w > 0.5)
        return;
    // At level 0 (PR #123): cast 8 short rays to find the background surface bordering the hole
    // (only scattered texels have w > 0.9; filled holes write 0.75 so concurrent threads never chain).
    if (level == 0u && (flags & F_NOGAP) == 0u)
    {
        const int OFFS[12] = { 1, 2, 3, 4, 6, 8, 11, 16, 22, 32, 45, 64 };
        float4 hit[8];
        float hm[8];
        int hd[8];
        float zmin = 1e30;
        int n = 0;
        for (int k = 0; k < 8; ++k)
        {
            const int2 dir = int2(
                (k == 0 || k == 4 || k == 5) ? 1 : ((k == 1 || k == 6 || k == 7) ? -1 : 0),
                (k == 2 || k == 4 || k == 6) ? 1 : ((k == 3 || k == 5 || k == 7) ? -1 : 0));
            for (int s = 0; s < 12; ++s)
            {
                const int2 q = o + dir * OFFS[s];
                if (q.x < 0 || q.y < 0 || q.x >= int(fw) || q.y >= int(fh))
                    break;
                const float4 v = lvl[0][q];
                if (v.w > 0.9)
                {
                    hit[n] = v;
                    hm[n] = meters(v.z);
                    hd[n] = OFFS[s];
                    zmin = min(zmin, hm[n]);
                    n++;
                    break;
                }
            }
        }
        if (n > 0)
        {
            float4 chosen = hit[0];
            float best_far = 1e30;
            bool has_far = false;
            int best_dist = 100000;
            for (int i = 0; i < 8; ++i)
            {
                if (i >= n)
                    break;
                if (hm[i] > zmin * 1.15 + 0.2 && hm[i] < best_far)
                {
                    best_far = hm[i];
                    chosen = hit[i];
                    has_far = true;
                }
            }
            if (!has_far)
            {
                for (int j = 0; j < 8; ++j)
                {
                    if (j >= n)
                        break;
                    if (hd[j] < best_dist)
                    {
                        best_dist = hd[j];
                        chosen = hit[j];
                    }
                }
            }
            lvl[0][o] = float4(chosen.xyz, 0.75);
            return;
        }
    }
    const int2 pc0 = min(o / 2, int2(pw, ph) - 1);
    // 1-texel cracks inside one surface keep their own scattered 2x2 parent cell.
    if (level == 0u)
    {
        const float4 own = lvl[1][pc0];
        if (own.w > 0.9)
        {
            lvl[0][o] = float4(own.xyz, 0.75);
            return;
        }
    }
    // build 25: farthest valid cell among parent and its 8 neighbors so car/character silhouettes
    // don't pull foreground motion into background disocclusion holes.
    float4 best = float4(0.0, 0.0, 0.0, 0.0);
    float bd = 1e30;
    for (int dy = -1; dy <= 1; ++dy)
        for (int dx = -1; dx <= 1; ++dx)
        {
            const int2 q = pc0 + int2(dx, dy);
            if (q.x < 0 || q.y < 0 || q.x >= int(pw) || q.y >= int(ph))
                continue;
            const float4 p = lvl[level + 1][q];
            if (p.w > 0.5 && p.z < bd)
            {
                bd = p.z;
                best = p;
            }
        }
    if (best.w > 0.5)
        lvl[level][o] = float4(best.xyz, 0.75);
}
#elif PASS == 8 // ---------------- drive: 1-thread travel cue & player vehicle cache (TEST 5V / #230) ----------------
int drive_row(int x, float zp)
{
    int best = -1;
    float be = 0.12;
    for (int j = 0; j < 24; ++j)
    {
        const int y = int(float(rsz.y) * (0.50 + 0.02 * float(j)));
        const float e = abs(meters(rzB(int2(x, y))) / max(zp, 1e-3) - 1.0);
        if (e < be)
        {
            be = e;
            best = y;
        }
    }
    return best;
}

[numthreads(1, 1, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    if ((flags & F_SHOW_B) != 0u)
    {
        driveState[0] = 0u;
        driveState[1] = 0u;
        driveState[2] = 0u;
        driveState[3] = 0u;
        return;
    }
    const uint DRIVE_HOLD = 45u;   // ~1.5 s at 30 FPS
    const float DRIVE_ON = 0.20;   // meters/frame (~22 km/h at 30 FPS)
    const uint was = driveState[0];
    uint latch = was & 0xFFu;
    uint run = (was >> 8) & 0xFFu;
    if (latch > 0u)
        latch -= 1u;

    // Locate the player / vehicle: nearest of 5 horizontal probes at 62% of screen height.
    const int py = int(float(rsz.y) * 0.62);
    float pd = -1.0;
    int px = int(float(rsz.x) * 0.50);
    for (int j = 0; j < 5; ++j)
    {
        const int x = int(float(rsz.x) * (0.44 + 0.03 * float(j)));
        const float d = rzB(int2(x, py));
        if (d > pd)
        {
            pd = d;
            px = x;
        }
    }
    const float2 mp = mB(int2(px, py));
    const float lim = float(rsz.x) * float(rsz.x);
    const float zp = meters(pd);
    uint nv = 0u;
    uint n24 = 0u;
    if (pd > 0.0 && dot(mp, mp) < lim)
    {
        for (int k = 0; k < 10; ++k)
        {
            const int du = max(int(float(rsz.x) * (0.09 + 0.02 * float(k))), 1);
            const int xl = int(rsz.x) / 2 - du;
            const int xr = int(rsz.x) / 2 + du;
            const int yl = drive_row(xl, zp);
            const int yr = drive_row(xr, zp);
            if (yl < 0 || yr < 0)
                continue;
            const float2 ml = mB(int2(xl, yl));
            const float2 mr = mB(int2(xr, yr));
            if (dot(ml, ml) >= lim || dot(mr, mr) >= lim)
                continue;
            const float z = 0.5 * (meters(rzB(int2(xl, yl))) + meters(rzB(int2(xr, yr))));
            const float along = abs(mr.x - ml.x) * z / (2.0 * float(du));
            const float across = abs(0.5 * (mr.x + ml.x) - mp.x) * z / (0.6 * float(rsz.x));
            const float T = length(float2(along, across));
            nv += 1u;
            if (T >= DRIVE_ON)
                n24 += 1u;
        }
    }
    run = (nv >= 3u && 2u * n24 >= nv) ? min(run + 1u, 3u) : 0u;
    if (run >= 3u)
        latch = DRIVE_HOLD;

    driveState[0] = (run << 8) | latch;
    driveState[1] = asuint(max(pd, 0.0));
    driveState[2] = asuint(mp.x);
    driveState[3] = asuint(mp.y);
}
#elif PASS == 6 // ---------------- resolve: the generated frame at time t ----------------
// Colors are worked on in "8-bit units", 0..255 of a display encoding (as stored for the title's 8-bit pictures, PQ
// for a linear HDR one), so every threshold matches the tuned perceptual scale.
float3 pq_encode(float3 lin)
{
    const float3 y = pow(max(lin * (80.0 / 10000.0), 0.0), 0.1593017578);
    return pow((0.8359375 + 18.8515625 * y) / (1.0 + 18.6875 * y), 78.84375);
}
float3 pq_decode(float3 e)
{
    const float3 p = pow(max(e, 0.0), 1.0 / 78.84375);
    return pow(max(p - 0.8359375, 0.0) / (18.8515625 - 18.6875 * p), 1.0 / 0.1593017578) * (10000.0 / 80.0);
}
float4 enc(float4 c) { return (flags & F_HDR) != 0u ? float4(pq_encode(c.rgb) * 255.0, c.a) : c * 255.0; }
float4 fetch(Texture2D<float4> s, int2 q) { return enc(s.Load(int3(clamp(q, int2(0, 0), int2(osz) - 1), 0))); }
float4 bilinear(Texture2D<float4> s, float2 q) { return enc(s.SampleLevel(linearClamp, q / float2(osz), 0.0)); }
float mx3(float3 v) { return max(v.r, max(v.g, v.b)); }
float3 lp5(Texture2D<float4> s, float2 q, float step_px)
{
    const int2 c = int2(q);
    const int d = max(int(round(step_px)), 1);
    float3 a = float3(0.0, 0.0, 0.0);
    for (int k = 0; k < 5; ++k)
    {
        const int2 off = k == 0 ? int2(0, 0) : int2((k & 1) != 0 ? d : -d, k > 2 ? d : -d);
        a += fetch(s, c + off).rgb;
    }
    return a / 5.0;
}
float4 out_of(float3 c, float a)
{
    if ((flags & F_HDR) != 0u)
        return float4(pq_decode(c / 255.0), a);
    return float4(saturate(c / 255.0), a / 255.0);
}
// is a texel next to this one clearly nearer than zP? (a background sample taken right beside something nearer
// carries its color: soft edges)
bool near_edge(bool inA_, int2 q, float zP)
{
    for (int k = 0; k < 4; ++k)
    {
        const int2 n = q + (k == 0 ? int2(1, 0) : k == 1 ? int2(-1, 0) : k == 2 ? int2(0, 1) : int2(0, -1));
        if (meters(inA_ ? rzA(n) : rzB(n)) < zP * 0.8 - 0.1)
            return true;
    }
    return false;
}
float2 ownB_out(float2 x, float2 sc)
{
    return mB(clamp(int2(x / sc), int2(0, 0), int2(rsz) - 1)) * sc;
}
float2 ownA_out(float2 x, float2 scA)
{
    return mA(clamp(int2(x / scA), int2(0, 0), int2(rszA) - 1)) * scA;
}

[numthreads(8, 8, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    const int2 p = int2(id.xy);
    if (p.x >= int(osz.x) || p.y >= int(osz.y))
        return;
    if ((flags & F_SHOW_B) != 0u)
    {
        outImg[p] = frameB.Load(int3(p, 0));
        return;
    }
    const float2 sc = float2(osz) / float2(rsz);
    const float2 scA = float2(osz) / float2(rszA);
    const float2 lim = float2(osz);
    // Scale 4K-tuned spatial constants proportionally to output height (1080p -> 0.5, 1440p -> 0.667, 4K -> 1.0).
    const float px_sc = clamp(lim.y / 2160.0, 0.5, 1.5);
    const float px_sc2 = px_sc * px_sc;
    const int2 r = clamp(int2(float2(p) / sc), int2(0, 0), int2(rsz) - 1);
    const float2 c = float2(p) + 0.5;

    float4 v = lvl[0][r];
    if (v.w < 0.5)
        v = float4(mB(r), rzB(r), 1.0);
    bool hole = keys[uint(r.y) * rsz.x + uint(r.x)] == 0u;

    const float4 a0 = fetch(frameA, p);
    const float4 b0 = fetch(frameB, p);
    const float4 nr = t < 0.5 ? a0 : b0;
    const float du = mx3(abs(a0.rgb - b0.rgb));

    const bool fillFix = (flags & F_NOFILLFIX) == 0u;
    bool aOwn = false;
    bool exitBand = false;
    bool exitX = false;
    bool offB = false;
    float2 mAx = float2(0.0, 0.0);
    float2 seamB = float2(0.0, 0.0), seamA = float2(0.0, 0.0), seamM = float2(0.0, 0.0), seamA0 = float2(0.0, 0.0);

    if (fillFix)
    {
        const float2 mA0 = ownA_out(c, scA);
        const float2 mB0 = mB(r) * sc;
        const float max_v2 = 2560000.0 * px_sc2; // (1600 * px_sc)^2

        // Screen-exit band (B's sample for this content is off-screen): find nearest scattered texel
        // inward along B's vector, then carry perspective velocity linearly past the edge (TEST 5O b / 5Q5).
        // Checking `offB_here || exitFix` catches the upper part of the bottom exit band directly under
        // the rear bumper where B's own vector here is slower than the seam's scattered vector.
        const bool exitFix = (flags & F_NOEXITFIX) == 0u;
        if (hole && dot(mB0, mB0) > 64.0 * px_sc2)
        {
            const float2 qBt = c - (1.0 - t) * mB0;
            const bool offB_here = !(all(qBt >= float2(0.0, 0.0)) && all(qBt < lim));
            if (offB_here || exitFix)
            {
                const float2 step_dir = normalize(mB0) * (12.0 * px_sc);
                float2 q = c;
                for (int i = 0; i < 48; ++i)
                {
                    q += step_dir;
                    if (!(all(q >= float2(0.0, 0.0)) && all(q < lim)))
                        break;
                    const int2 rq = clamp(int2(q / sc), int2(0, 0), int2(rsz) - 1);
                    if (keys[uint(rq.y) * rsz.x + uint(rq.x)] != 0u)
                    {
                        const float4 gn = lvl[0][rq];
                        const float2 me = gn.xy * sc;
                        const float2 qf = c + t * me;
                        const float2 qBe = c - (1.0 - t) * me;
                        if ((offB_here || !(all(qBe >= float2(0.0, 0.0)) && all(qBe < lim)))
                            && all(qf >= float2(0.0, 0.0)) && all(qf < lim) && dot(me, me) < max_v2)
                        {
                            v = gn;
                            exitBand = true;
                            aOwn = true;
                            if (exitFix && dot(me, me) > 64.0 * px_sc2)
                            {
                                const float2 u = normalize(me);
                                const float grad_step = 48.0 * px_sc;
                                const float2 be = clamp(q - (1.0 - t) * me, float2(0.5, 0.5), lim - 0.5);
                                const float2 bi = clamp(be + grad_step * u, float2(0.5, 0.5), lim - 0.5);
                                const float2 sa = clamp(q + t * me, float2(0.5, 0.5), lim - 0.5);
                                const float2 ai = clamp(sa + grad_step * u, float2(0.5, 0.5), lim - 0.5);
                                const float lb = dot(bi - be, u), la = dot(ai - sa, u);
                                if (lb > 24.0 * px_sc && la > 24.0 * px_sc)
                                {
                                    const float2 k = (ownB_out(be, sc) - ownB_out(bi, sc)) / lb;
                                    const float den = 1.0 - (1.0 - t) * dot(k, u);
                                    if (den > 0.35)
                                    {
                                        const float lm = length(me);
                                        const float sx = clamp(dot(q - c, u) / den, 0.0, 1.5 * lm);
                                        float2 mx = me + k * sx;
                                        if (dot(mx, mx) > 6.25 * lm * lm)
                                            mx = me;
                                        const float2 qx = c + t * mx;
                                        if (all(qx >= float2(0.0, 0.0)) && all(qx < lim))
                                        {
                                            const float2 a_s = ownA_out(sa, scA);
                                            mAx = a_s + (a_s - ownA_out(ai, scA)) / la * clamp(dot(sa - qx, u), 0.0, 1.5 * lm);
                                            v = float4(mx / sc, rzA(int2(qx / scA)), gn.w);
                                            exitX = true;
                                            seamB = be;
                                            seamA = sa;
                                            seamM = me;
                                            seamA0 = a_s;
                                        }
                                    }
                                }
                            }
                        }
                        break;
                    }
                }
            }
        }

        // #182 Rule (1): holes not in exit band are warped by A's own vectors (3 fixed-point steps),
        // eliminating coarse 64x64 pyramid block stamps beside rear wheels.
        if (hole && !exitBand)
        {
            float2 mm = mA0;
            bool inside = true;
            for (int i = 0; i < 3 && inside; ++i)
            {
                const float2 q = c + t * mm;
                inside = all(q >= float2(0.0, 0.0)) && all(q < lim);
                if (inside)
                    mm = ownA_out(q, scA);
            }
            const float2 qf = c + t * mm;
            if (inside && all(qf >= float2(0.0, 0.0)) && all(qf < lim) && dot(mm, mm) < max_v2)
            {
                v = float4(mm / sc, rzA(int2(qf / scA)), v.w);
                aOwn = true;
            }
        }

        // #182 Rule (3) (fgcap-g7): protect screen-still car bumper, license plate, and taillights
        // from fast road MVs scattering up onto them from underneath.
        const float m2 = dot(v.xy * sc, v.xy * sc);
        if (m2 > 64.0 * px_sc2 && dot(mA0, mA0) < 0.02 * m2 && dot(mB0, mB0) < 0.02 * m2)
        {
            const float dA0 = rzA(int2(c / scA));
            const float dB0 = rzB(r);
            const float zA0 = meters(dA0), zB0 = meters(dB0);
            const float still_thr = (flags & F_HDR) != 0u ? 6.0 : 10.0;
            if (du < still_thr && abs(zA0 - zB0) < 0.08 * min(zA0, zB0) + 0.10)
            {
                v = float4(lerp(mA0, mB0, t) / sc, max(dA0, dB0), 1.0);
                hole = false;
                exitBand = false;
                exitX = false;
                aOwn = true;
            }
        }
    }
    else
    {
        // Legacy fallback when LARP_MVFG_OFF=nofillfix is set (preserved for A/B comparison).
        if (hole && (flags & F_NOCORE) == 0u)
        {
            float2 M = v.xy;
            const float2 pr = c / sc, rlim = float2(rsz);
            for (int it = 0; it < 4 && !offB; ++it)
            {
                const float2 d = (1.0 - t) * M;
                float2 q = pr - d;
                const bool out_ = !(all(q >= float2(0.0, 0.0)) && all(q < rlim));
                if (out_)
                {
                    float s = 1.0;
                    if (q.x < 0.5)
                        s = min(s, (pr.x - 0.5) / max(d.x, 1e-3));
                    if (q.x > rlim.x - 0.5)
                        s = min(s, (pr.x - (rlim.x - 0.5)) / min(d.x, -1e-3));
                    if (q.y < 0.5)
                        s = min(s, (pr.y - 0.5) / max(d.y, 1e-3));
                    if (q.y > rlim.y - 0.5)
                        s = min(s, (pr.y - (rlim.y - 0.5)) / min(d.y, -1e-3));
                    q = pr - max(s, 0.0) * d;
                }
                const int2 iq = clamp(int2(q), int2(0, 0), int2(rsz) - 1);
                const float2 n = mB(iq);
                if (out_ && length(n - M) < 0.25 * length(M) + 2.0)
                {
                    offB = true;
                    v.xyz = float3(n, rzB(iq));
                }
                M = n;
            }
        }
        if (hole && !offB && (flags & F_NOGAP) == 0u)
        {
            float2 cm = v.xy;
            float3 best = v.xyz, near_ = v.xyz;
            float best_z = -1.0, near_r = 1e30;
            for (int it = 0; it < 5; ++it)
            {
                const float2 q = (c / sc + t * cm) * (sc / scA);
                const bool in_ = all(q >= float2(0.0, 0.0)) && all(q < float2(rszA));
                const int2 iq = clamp(int2(q), int2(0, 0), int2(rszA) - 1);
                const float2 am = mA(iq);
                const float ad = rzA(iq);
                const float rr = length(am - cm);
                if (in_ && rr < near_r)
                {
                    near_r = rr;
                    near_ = float3(cm, ad);
                }
                if (in_ && rr < max(2.0, 0.25 * length(cm)) && meters(ad) > best_z)
                {
                    best_z = meters(ad);
                    best = float3(cm, ad);
                }
                cm = am;
            }
            v.xyz = best_z >= 0.0 ? best : near_;
        }
    }

    const float2 m = v.xy * sc;
    const float2 qA = c + t * m;
    const float2 qB = c - (1.0 - t) * m;
    const float4 cA = bilinear(frameA, qA);
    const float4 cB = bilinear(frameB, qB);
    const bool inA = all(qA >= float2(0.0, 0.0)) && all(qA < lim);
    // TEST 5Q2/5Q3: 4 px edge tolerance on scattered (non-hole) pixels so the exit-band seam
    // does not drop a 1 px line along the bottom/right edge.
    const float2 tolB = (!hole && (flags & F_NOEDGETOL) == 0u) ? float2(4.0 * px_sc, 4.0 * px_sc) : float2(0.0, 0.0);
    const bool inB = all(qB >= -tolB) && all(qB < lim + tolB);

    bool visA = inA;
    bool velRejA = false;
    bool mvRejB = false;
    float softA = 1.0;
    float2 mA_land = float2(1e4, 1e4);
    const bool visB0 = !hole && inB;

    if (visA)
    {
        const int2 ra = clamp(int2(qA / scA), int2(0, 0), int2(rszA) - 1);
        mA_land = mA(ra);
        const float dA = rzA(ra);
        const float zA = meters(dA), zP = meters(v.z);
        const float far_k = (flags & F_NOCORE) == 0u ? length(m) / (150.0 * px_sc) : 0.0;
        visA = zA > zP * 0.97 - 0.05 && zA < zP * (1.3 + far_k) + 1.0;

        // build 22: reject A when an adjacent texel at ra is clearly nearer than zP (soft bumper/tire/outline edge).
        if (visA && (flags & F_NOFRINGE) == 0u)
        {
            float dn = dA;
            for (int k = 0; k < 4; ++k)
            {
                const int2 qn = ra + (k == 0 ? int2(1, 0) : k == 1 ? int2(-1, 0) : k == 2 ? int2(0, 1) : int2(0, -1));
                dn = max(dn, rzA(qn));
            }
            visA = meters(dn) > zP * 0.90 - 0.05;
        }

        const float m2f = dot(m, m);
        const float2 mA_out = mA_land * scA;
        const float2 mref = exitX ? mAx : m;

        // MVFG_R5_MOTION: a bumper just above the asphalt or a tire on the road sits at almost the same
        // depth as the road. Reject A if its own motion at the landing point disagrees (even inside holes).
        if (visA && fillFix && m2f > 16.0 * px_sc2)
        {
            visA = length(mA_out - mref) <= max(6.0 * px_sc, 0.45 * length(mref));
        }

        if (!fillFix && visA && visB0)
        {
            const float lim_m = max(4.0, 0.6 * length(v.xy));
            softA = 1.0 - saturate((length(mA_land - v.xy) - lim_m) / (0.5 * lim_m));
        }

        // #182 Rule (2): strict MV consistency check on A evaluated EVEN IF depth/r5 already cleared visA
        // and EVEN WHEN aOwn == true (a converged fixed-point hole satisfies mA(qf) == m; large disagreement
        // proves qA landed on another object like the bumper/plate/tire!).
        if (fillFix && m2f > 16.0 * px_sc2)
        {
            const float limA = 0.35 * length(mref) + 8.0 * px_sc;
            bool other = length(mA_out - mref) > limA;
            if (exitBand && !other)
            {
                for (int k = 0; k < 4 && !other; ++k)
                {
                    const int2 qn = clamp(ra + int2(k == 0 ? 2 : (k == 1 ? -2 : 0), k == 2 ? 2 : (k == 3 ? -2 : 0)),
                                          int2(0, 0), int2(rszA) - 1);
                    other = length(mA(qn) * scA - mref) > limA;
                }
            }
            if (other)
            {
                visA = false;
                velRejA = true;
            }
        }
    }

    bool visB = visB0;
    if (fillFix && visB && dot(m, m) > 16.0 * px_sc2)
    {
        const float2 mB_land = ownB_out(clamp(qB, float2(0.5, 0.5), lim - 0.5), sc);
        if (length(mB_land - m) > 0.25 * length(m) + 6.0 * px_sc)
        {
            visB = false;
            mvRejB = true;
        }
    }

    // Character / object outline fringe removal on camera turns.
    if (visA && visB && (flags & F_NOFRINGE) == 0u)
    {
        const float zE = meters(v.z);
        const bool eA = near_edge(true, int2(qA / scA), zE);
        const bool eB = near_edge(false, int2(clamp(qB, float2(0.5, 0.5), lim - 0.5) / sc), zE);
        if (eA && !eB)
            visA = false;
        else if (eB && !eA)
            visB = false;
    }

    // Near the frame edge, fade out the approaching boundary sample.
    const float few = ((flags & F_NOCORE) == 0u ? 200.0 : 48.0) * px_sc;
    const float fA = saturate(min(min(qA.x, lim.x - qA.x), min(qA.y, lim.y - qA.y)) / few);
    const float fB = saturate(min(min(qB.x, lim.x - qB.x), min(qB.y, lim.y - qB.y)) / few);
    const float shA = visA ? (1.0 - t) * softA * max(fA, 0.02) : 0.0;
    const float shB = visB ? t * max(fB, 0.02) : 0.0;
    const float wNone = inA != inB ? (inA ? 1.0 : 0.0) : 1.0 - t;
    float wA = (shA + shB) > 0.0 ? shA / (shA + shB) : wNone;

    // #182 Rule (2) + MVFG_R6_EDGE: never resurrect a rejected bumper/plate sample at the bottom edge
    // when B is off-screen, and never resurrect a velocity- or depth-rejected foreground occluder!
    bool rejectBoth = false;
    if (fillFix && !visA && !visB && !(inA && inB))
    {
        // MVFG_R6_EDGE: road under rear bumper near bottom edge (B off-screen, A rejected) -> nearer real frame.
        rejectBoth = true;
    }
    const bool rejFill = fillFix && !visA && !visB && (velRejA || mvRejB);
    if (!rejectBoth && rejFill)
    {
        if (!velRejA && inA && meters(rzA(int2(qA / scA))) > meters(v.z) * 0.90 - 0.05)
            wA = 1.0;
        else if (!mvRejB && inB && !hole)
            wA = 0.0;
        else
            rejectBoth = true;
    }
    else if (!rejectBoth && fillFix && !visA && !visB && inA && inB)
    {
        // Neither sample passed depth while both are on-screen: take the farther surface (smaller rz = road),
        // or the nearer real frame if both landed on a much nearer foreground occluder (car/wheel).
        const float dA_fb = rzA(int2(qA / scA));
        const float dB_fb = rzB(int2(clamp(qB, float2(0.5, 0.5), lim - 0.5) / sc));
        if (meters(min(dA_fb, dB_fb)) < meters(v.z) * 0.90 - 0.05)
            rejectBoth = true;
        else
            wA = dA_fb <= dB_fb ? 1.0 : 0.0;
    }

    // ---------------- bumper-holes r17 / r18 shadow hold (gated by Pass 8 TEST 5V travel cue) ----------------
    const uint driveWord = driveState[0];
    const float carD = asfloat(driveState[1]);
    const float2 carM = float2(asfloat(driveState[2]), asfloat(driveState[3])) * sc;
    const bool driving = (driveWord & 0xFFu) != 0u || (flags & F_HOLDALWAYS) != 0u;
    const bool holdOn = (flags & F_NOSHADOWHOLD) == 0u && driving;
    const bool r17on = (flags & F_NOTEMPORAL) == 0u && visA && visB;
    const bool r18on = holdOn && (visA != visB);

    bool tReject = false;
    const float tap_off = 8.0 * px_sc;
    const float m_len = length(m);
    if ((r17on || r18on) && !rejectBoth && m_len > 2.0 * px_sc)
    {
        const float4 lone = visA ? cA : cB;
        const float err = r17on ? mx3(abs(cA.rgb - cB.rgb)) : min(mx3(abs(lone.rgb - a0.rgb)), mx3(abs(lone.rgb - b0.rgb)));
        const float half_m = 0.5 * m_len / px_sc;
        const float relax = min(30.0, max(0.0, half_m - 6.0));
        const float tol = min(71.0, max(25.0, 0.75 * du) + relax);
        tReject = err > (r17on ? tol : min(71.0, max(25.0, 0.75 * du)))
            && err > du
            && du < 24.0;
    }

    // r18 rounds 2, 4 & 6: 4-tap neighborhood means cancel asphalt gravel grain while preserving
    // the screen-still vehicle shadow under the bumper. Scoped to the near-car lower zone
    // (within ~2.2x car distance and lower 65% of screen), fetching bA/bB once with early-out
    // when sb >= 24.0 (~93% fewer filtered fetches at 2560x1440 than running full-screen).
    if (holdOn && !tReject && !rejectBoth && carD > 0.0 && p.y >= int(lim.y * 0.35) && rzB(r) >= 0.45 * carD)
    {
        const float2 m5 = mB(r) * sc;
        const float m5_2 = dot(m5, m5);
        const bool want_r24 = (visA || visB) && m_len > 2.0 * px_sc;
        const bool want_r6 = m5_2 > 4.0 * px_sc2 && m5_2 < 1e6 * px_sc2;
        if (want_r24 || want_r6)
        {
            float3 bA = float3(0.0, 0.0, 0.0), bB = float3(0.0, 0.0, 0.0);
            for (int k = 0; k < 4; ++k)
            {
                const float2 d = float2((k & 1) != 0 ? tap_off : -tap_off, (k & 2) != 0 ? tap_off : -tap_off);
                bA += bilinear(frameA, clamp(c + d, float2(0.5, 0.5), lim - 0.5)).rgb;
                bB += bilinear(frameB, clamp(c + d, float2(0.5, 0.5), lim - 0.5)).rgb;
            }
            const float sb = 0.25 * mx3(abs(bA - bB));
            if (sb < 24.0)
            {
                const float thr_b = min(71.0, max(16.0, 0.75 * sb));
                if (want_r24)
                {
                    float3 bqA = float3(0.0, 0.0, 0.0), bqB = float3(0.0, 0.0, 0.0);
                    if (visA)
                    {
                        for (int k = 0; k < 4; ++k)
                        {
                            const float2 d = float2((k & 1) != 0 ? tap_off : -tap_off, (k & 2) != 0 ? tap_off : -tap_off);
                            bqA += bilinear(frameA, clamp(qA + d, float2(0.5, 0.5), lim - 0.5)).rgb;
                        }
                    }
                    if (visB)
                    {
                        for (int k = 0; k < 4; ++k)
                        {
                            const float2 d = float2((k & 1) != 0 ? tap_off : -tap_off, (k & 2) != 0 ? tap_off : -tap_off);
                            bqB += bilinear(frameB, clamp(qB + d, float2(0.5, 0.5), lim - 0.5)).rgb;
                        }
                    }
                    const float3 bL = visA ? bqA : bqB;
                    const float eb = 0.25 * (visA && visB ? mx3(abs(bqA - bqB)) : min(mx3(abs(bL - bA)), mx3(abs(bL - bB))));
                    tReject = eb > thr_b;
                }
                if (!tReject && want_r6 && (!(want_r24 && visA && visB) || abs(t - 0.5) > 0.01 || length(m5 - m) > 2.0 * px_sc))
                {
                    float3 bqA6 = float3(0.0, 0.0, 0.0), bqB6 = float3(0.0, 0.0, 0.0);
                    for (int k = 0; k < 4; ++k)
                    {
                        const float2 d = float2((k & 1) != 0 ? tap_off : -tap_off, (k & 2) != 0 ? tap_off : -tap_off);
                        bqA6 += bilinear(frameA, clamp(c + 0.5 * m5 + d, float2(0.5, 0.5), lim - 0.5)).rgb;
                        bqB6 += bilinear(frameB, clamp(c - 0.5 * m5 + d, float2(0.5, 0.5), lim - 0.5)).rgb;
                    }
                    const float e6 = 0.25 * max(mx3(abs(bqA6 - bqB6)), min(mx3(abs(bqA6 - bA)), mx3(abs(bqB6 - bB))));
                    tReject = e6 > thr_b;
                }
            }
        }
    }

    float4 o = cA * wA + cB * (1.0 - wA);
    uint rule = 0u;
    const bool tHeld = tReject && holdOn;
    if (rejectBoth || tReject)
    {
        o = nr;
        rule = 1u;
    }
    if (tHeld && !rejectBoth)
    {
        // r18 rounds 5 & 6: follow the player vehicle's own vector with smooth A/B crossfade
        // so the under-bumper shadow tracks smoothly even while drifting/turning.
        if (dot(carM, carM) < 4096.0 * px_sc2)
        {
            const float4 ca_car = bilinear(frameA, clamp(c + t * carM, float2(0.5, 0.5), lim - 0.5));
            const float4 cb_car = bilinear(frameB, clamp(c - (1.0 - t) * carM, float2(0.5, 0.5), lim - 0.5));
            o = lerp(ca_car, cb_car, t);
            rule = 3u;
        }
        else
        {
            o = lerp(a0, b0, t);
            rule = 2u;
        }
    }

    // Legacy F_NOSHADE path: ONLY when user explicitly disables the modern shadow edge / fill_fix
    // (otherwise TEST 5J + r17/r18 replaces it without producing the frozen smear box around the car).
    if ((!fillFix || (flags & F_NOSHADOWEDGE) != 0u) && (flags & F_NOSHADE) == 0u && !tHeld && !rejectBoth)
    {
        bool want = false;
        float kdis = 1.0;
        if (visA && visB && wA > 0.05 && wA < 0.95 && (flags & (F_NOCORE | F_NOBOTH)) == 0u)
        {
            kdis = saturate((mx3(abs(cA.rgb - cB.rgb)) - 10.0) / 10.0);
            if (min(fA, fB) < 1.0)
                kdis = max(kdis, saturate((abs(wA - 0.5) * 2.0 - 0.1) / 0.8));
            want = kdis > 0.0;
        }
        else if (wA <= 0.05 && !hole && inA && inB)
            want = length(mA_land) * sc.x < 16.0 * px_sc;
        else if (wA >= 0.95 && hole && inA)
        {
            want = !inB;
            if (inB)
            {
                const float2 mBq = mB(int2(clamp(qB, float2(0.5, 0.5), lim - 0.5) / sc));
                want = length(mBq - v.xy) < 0.35 * length(v.xy) + 2.0;
                if (!want && (flags & F_NOCORE) == 0u)
                {
                    const float2 u = c - (1.0 - t) * mBq * sc;
                    want = !(all(u >= float2(0.0, 0.0)) && all(u < lim));
                }
            }
        }
        if (want)
        {
            const float3 A0 = lp5(frameA, float2(p), tap_off), B0 = lp5(frameB, float2(p), tap_off);
            const float3 d0 = abs(A0 - B0);
            const float kst = kdis * (1.0 - saturate((mx3(d0) - 6.0) / 6.0));
            if (kst > 0.0 && (flags & F_NOCORE) == 0u)
            {
                o.rgb = lerp(o.rgb, a0.rgb * (1.0 - t) + b0.rgb * t, kst);
                rule = 6u;
            }
            else if (kst > 0.0)
            {
                const float3 Aw = lp5(frameA, qA, tap_off), Bw = lp5(frameB, qB, tap_off);
                o.rgb = clamp(o.rgb + kst * ((A0 * (1.0 - t) + B0 * t) - (Aw * wA + Bw * (1.0 - wA))), 0.0, 255.0);
                rule = 6u;
            }
        }
    }

    if (offB && inA && length(mA_land) * sc.x < 24.0 * px_sc && length(mA_land - v.xy) > 0.6 * length(v.xy))
    {
        o = a0 * (1.0 - t) + b0 * t;
        rule = 6u;
    }

    // Thin near thing (pole, wire) crossing a far background.
    const float dA0_here = rzA(int2(c / scA));
    const float z0 = min(meters(dA0_here), meters(rzB(r)));
    const bool thin = visA && visB && z0 > 15.0 && meters(v.z) < z0 * 0.9;

    // When HUDLess is active (Pass 7 composites the true UI afterward), suppress legacy static-pixel
    // UI heuristics that freeze smooth asphalt / tire smoke at high speed (bumper-holes r4).
    const bool uiKnown = (flags & F_HUDLESS) != 0u && (flags & F_KEEPSTILL) == 0u;

    bool text_here = false;
    if (!uiKnown && du < 2.5 && length(m) > 2.0 * px_sc && !thin && !tHeld && !rejectBoth)
    {
        int ns = 0;
        for (int k = 0; k < 4; ++k)
        {
            const int2 n = p + (k == 0 ? int2(2, 0) : k == 1 ? int2(-2, 0) : k == 2 ? int2(0, 2) : int2(0, -2));
            ns += mx3(abs(fetch(frameA, n).rgb - fetch(frameB, n).rgb)) < 2.5 ? 1 : 0;
        }
        text_here = ns >= 3;
    }
    if (text_here)
    {
        o = (a0 + b0) * 0.5;
        rule = 4u;
    }
    else if (visA && visB && !thin && !tHeld && !rejectBoth)
    {
        const float dw = mx3(abs(cA.rgb - cB.rgb));
        // TEST 5J (86b8991d): eliminate the dark frozen smear box around the car's shadow edge at speed!
        // Pick the WARPED road sample whose luminance matches the real frame's lighting at this place,
        // so asphalt texture keeps flowing smoothly while the shadow edge stays locked to the car.
        const float3 Y = float3(0.299, 0.587, 0.114);
        const float lU = dot(lerp(a0.rgb, b0.rgb, t), Y);
        const float eA = abs(dot(cA.rgb, Y) - lU);
        const float eB = abs(dot(cB.rgb, Y) - lU);
        if ((flags & F_NOSHADOWEDGE) == 0u && du < 24.0 && dw > 20.0
            && max(eA, eB) > 20.0 && min(eA, eB) < 0.4 * max(eA, eB))
        {
            o = eA < eB ? cA : cB;
            rule = 5u;
        }
        else if (!uiKnown && du < 0.25 * dw && du < 24.0 && dw > 48.0)
        {
            o = a0 * (1.0 - t) + b0 * t;
            rule = 6u;
        }
        else if (dw > 40.0)
        {
            // bumper-holes r3/r4: pick the solid warped copy closest to the nearer real frame
            // (eliminates dark speckled rim along the shadow's outer edge & doubled lights).
            if (holdOn)
            {
                o = mx3(abs(cA.rgb - nr.rgb)) <= mx3(abs(cB.rgb - nr.rgb)) ? cA : cB;
                rule = 8u;
            }
            else
            {
                o = t < 0.5 ? cA : cB;
                rule = 7u;
            }
        }
    }

    // TEST 5Q3 / 5Q5: exit-band brightness match & 12 px seam feather along bottom/right edges at speed.
    if ((flags & F_NOSEAMFEATHER) == 0u && rule == 0u && !rejectBoth && inA && exitX && hole)
    {
        if ((flags & F_NOBANDGAIN) == 0u && dot(seamM, seamM) > 64.0 * px_sc2)
        {
            const float2 u = normalize(seamM);
            const float2 tn = float2(-u.y, u.x);
            const float lm = length(seamM), la0 = length(seamA0);
            float3 acc = float3(0.0, 0.0, 0.0);
            float n = 0.0;
            for (int i = 0; i < 10; ++i)
            {
                const float2 d = tn * ((6.0 * float(i % 5) - 12.0) * px_sc) + u * (8.0 * float(i / 5) * px_sc);
                const float2 pb = clamp(seamB + d, float2(0.5, 0.5), lim - 0.5);
                const float2 pa = clamp(seamA + d, float2(0.5, 0.5), lim - 0.5);
                if (length(ownB_out(pb, sc) - seamM) > 0.25 * lm + 6.0 * px_sc
                    || length(ownA_out(pa, scA) - seamA0) > 0.35 * la0 + 8.0 * px_sc)
                    continue;
                acc += fetch(frameB, int2(pb)).rgb - fetch(frameA, int2(pa)).rgb;
                n += 1.0;
            }
            if (n >= 4.0)
                o.rgb = max(o.rgb + clamp(acc / n, float3(-12.0, -12.0, -12.0), float3(12.0, 12.0, 12.0)), float3(0.0, 0.0, 0.0));
        }
        const float seam_px = 12.0 * px_sc;
        const float2 off = max(-qB, qB - (lim - 1.0));
        const float w = 0.5 * saturate(1.0 - max(max(off.x, off.y), 0.0) / seam_px);
        if (w > 0.0)
            o = lerp(o, bilinear(frameB, clamp(qB, float2(0.5, 0.5), lim - 0.5)), w);
    }

    outImg[p] = out_of(o.rgb, b0.a);
}
#elif PASS == 7 // ---------------- interface: the title's interface over a generated frame ----------------
// (crate::mvfg::interface) frameA the title's picture, frameB the same without its interface (crate::hudless): the
// generated frame was made from pictures without it, so where the two differ the interface is put back from the
// picture, unmoved, in proportion to the difference (its edges and translucent parts partly).
[numthreads(8, 8, 1)] void main(uint3 id : SV_DispatchThreadID)
{
    const int2 p = int2(id.xy);
    if (p.x >= int(osz.x) || p.y >= int(osz.y))
        return;
    const float4 shown = frameA.Load(int3(p, 0));
    const float3 bare = frameB.Load(int3(p, 0)).rgb;
    const float3 d = abs(shown.rgb - bare);
    float w = max(d.r, max(d.g, d.b));
    if ((flags & F_HDR) != 0u)
        w /= max(1.0, max(max(shown.r, max(shown.g, shown.b)), max(bare.r, max(bare.g, bare.b))));
    w = saturate(w * 64.0);
    if (w > 0.0)
        outImg[p] = lerp(outImg[p], shown, w);
}
#endif
