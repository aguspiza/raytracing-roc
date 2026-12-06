// The path of one pixel's first sample in raytracing-c, as bit patterns, to
// find where the Roc port first differs (main.roc's `trace` prints the same
// lines). Includes raytracing-c's main.c as it is.
//   gcc -O3 -ffp-contract=off tools/trace.c -o trace -lm && ./trace 721 598
#define main ray_main
#include "../raytracing-c/main.c"
#undef main

static uint32_t bits(float f) { uint32_t b; memcpy(&b, &f, 4); return b; }
static void pv(const char *name, V3 v) { printf(" %s=%u,%u,%u", name, bits(v.x), bits(v.y), bits(v.z)); }

int main(int argc, char **argv) {
    int x = atoi(argv[1]), y = atoi(argv[2]);
    float pi = 3.14159265f, angle = 20.0f * pi / 180.0f / 2.0f;
    printf("constants pi=%u lens=%u tilt=%u 0.0001=%u 255.99=%u 0.95=%u 0.8=%u 0.9=%u 0.01=%u 1.5=%u 0.4=%u 0.7=%u 0.6=%u t_min=%u angle=%u tan=%u\n",
           bits(pi), bits(0.005f), bits(0.2f), bits(0.0001f), bits(255.99f), bits(0.95f), bits(0.8f), bits(0.9f),
           bits(0.01f), bits(1.5f), bits(0.4f), bits(0.7f), bits(0.6f), bits(T_MIN), bits(angle), bits(tanf(angle)));
    build_scene();
    Cam c = new_cam(vec(-1.0f, 1.0f, 18.0f), vec(0.0f, 1.0f, -1.0f));
    printf("spheres %d", n);
    pv("corner", c.corner);
    pv("hor", c.hor);
    pv("vert", c.vert);
    printf("\n");
    uint32_t s = rng_hash((uint32_t)(y * W + x + 1));
    uint32_t d = in_disk(next2(s));
    Ray ray = cam_ray(&c, ((float)x + u(s)) / (float)W, ((float)y + u(next(s))) / (float)H, vec2_of(d));
    s = next2(d);
    V3 acc = ONE;
    float t;
    for (int bounce = 0; bounce < 49; bounce++) {
        printf("bounce %d s=%u", bounce, s);
        pv("a", ray.a);
        pv("b", ray.b);
        int i = hit(ray, &t);
        printf(" hit=%d t=%u\n", i, bits(t));
        if (i < 0) break;
        V3 b = ray.b;
        V3 p = add(ray.a, scale(b, t));
        V3 nrm = divk(sub(p, vec(ox[i], oy[i], oz[i])), rad[i]);
        Mat m = mats[i];
        if (m.kind == LAMBERTIAN) {
            uint32_t cs = in_sphere(s);
            V3 target = add(add(p, nrm), vec3_of(cs));
            ray = (Ray){p, sub(target, p)};
            acc = mul(acc, m.albedo);
            s = next3(cs);
        } else if (m.kind == METALIC) {
            uint32_t cs = in_sphere(s);
            V3 dd = add(reflect(unit_of(b), nrm), scale(vec3_of(cs), m.param));
            s = next3(cs);
            if (dot(dd, nrm) <= 0.0f) { printf("dead\n"); break; }
            ray = (Ray){p, dd};
            acc = mul(acc, m.albedo);
        } else {
            float refraction = m.param;
            float bn = dot(b, nrm);
            int inside = bn > 0.0f;
            V3 out = inside ? neg(nrm) : nrm;
            float ni = inside ? refraction : 1.0f / refraction;
            float cos0 = 0.0f - bn / len(b);
            float cosine = inside ? 0.0f - cos0 * refraction : cos0;
            V3 nv = unit_of(b);
            float dt = dot(nv, out);
            float disc = 1.0f - ni * ni * (1.0f - dt * dt);
            float sch = schlick(cosine, refraction);
            int through = disc > 0.0f && u(s) > sch;
            printf("  glass cosine=%u schlick=%u u=%u disc=%u through=%d\n", bits(cosine), bits(sch), bits(u(s)), bits(disc), through);
            V3 dd = through ? sub(scale(sub(nv, scale(out, dt)), ni), scale(out, sqrtf(disc))) : reflect(b, nrm);
            ray = (Ray){p, dd};
            s = next(s);
        }
    }
    return 0;
}
