#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "h3api.h"

static const double gen_lats[] = {90, -90, 0, 45, -45, 30, -30, 70, -70,
                                  60, -60, 10, -10, 80, -80};
static const double gen_lngs[] = {0,    179.999, -179.999, 90,  -90,
                                  45,   -45,     135,      -135, 180,
                                  -180, 120,     -120,     10,  -170};

static const double distance_pairs[][4] = {
    {0, 0, 0, 0},             {0, 0, 0, 90},
    {90, 0, 0, 0},            {90, 0, -90, 0},
    {0, 179.999, 0, -179.999}, {45, 45, -45, -135},
    {70, -90, -70, 90},       {60, 179.999, -60, -179.999},
    {30, 120, -30, -120},     {10, -170, -80, 170},
};

static int generate(void) {
    for (size_t i = 0; i < sizeof(gen_lats) / sizeof(gen_lats[0]); i++) {
        for (size_t j = 0; j < sizeof(gen_lngs) / sizeof(gen_lngs[0]); j++) {
            printf("%.17g %.17g\n", gen_lats[i], gen_lngs[j]);
        }
    }
    return fflush(stdout) != 0;
}

static int grid(void) {
    for (int lat = -90; lat <= 90; lat++) {
        for (int lng = -180; lng < 180; lng++) {
            printf("%d %d\n", lat, lng);
        }
    }
    return fflush(stdout) != 0;
}

static int distances(void) {
    for (size_t i = 0;
         i < sizeof(distance_pairs) / sizeof(distance_pairs[0]); i++) {
        const double *p = distance_pairs[i];
        LatLng a = {degsToRads(p[0]), degsToRads(p[1])};
        LatLng b = {degsToRads(p[2]), degsToRads(p[3])};
        printf("%.17g %.17g %.17g %.17g %.17g %.17g %.17g\n", p[0], p[1], p[2],
               p[3], greatCircleDistanceRads(&a, &b), greatCircleDistanceKm(&a, &b),
               greatCircleDistanceM(&a, &b));
    }
    return fflush(stdout) != 0;
}

static int encode_stdin(void) {
    double lat_deg, lng_deg;
    while (scanf("%lf %lf", &lat_deg, &lng_deg) == 2) {
        LatLng p = {degsToRads(lat_deg), degsToRads(lng_deg)};
        H3Index id;
        if (latLngToCell(&p, 0, &id)) {
            puts("err");
            continue;
        }
        printf("%" PRIu64 "\n", id);
    }
    return !feof(stdin) || ferror(stdin) || fflush(stdout) != 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "generate")) return generate();
    if (argc == 2 && !strcmp(argv[1], "grid")) return grid();
    if (argc == 2 && !strcmp(argv[1], "distances")) return distances();
    if (argc != 1) return 1;
    return encode_stdin();
}
