/* Reference for examples/aggregate.xsh.
 *
 * `aggregate generate N` writes N synthetic points in degrees, most of them in clusters that
 * include both poles, the antimeridian and a pentagon. `aggregate RES PARENT < points` counts
 * them per cell with H3 and prints the rows the example has to print. */
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;

static double next_unit(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    return (double)((rng_state * 0x2545f4914f6cdd1dULL) >> 11) / 9007199254740992.0;
}

static int by_id(const void *a, const void *b) {
    H3Index x = *(const H3Index *)a, y = *(const H3Index *)b;
    return (x > y) - (x < y);
}

static void put_counts(H3Index *cells, size_t count, int res) {
    qsort(cells, count, sizeof(H3Index), by_id);
    for (size_t i = 0, start = 0; i < count; i++) {
        if (i + 1 == count || cells[i + 1] != cells[i]) {
            printf("%d %" PRId64 " %zu\n", res, (int64_t)cells[i], i + 1 - start);
            start = i + 1;
        }
    }
}

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    if (!strcmp(argv[1], "generate")) {
        static const double centers[][2] = {{48.1, 11.6}, {64.7, 10.5}, {89.9, 0}, {-89.9, 90}, {-17.5, 179.99}, {0, 0}};
        long count = atol(argv[2]);
        for (long i = 0; i < count; i++) {
            const double *c = centers[i % 6];
            double lat = c[0] + (next_unit() + next_unit() - 1) * 2, lng = c[1] + (next_unit() + next_unit() - 1) * 2;
            if (i % 7 == 0) {
                lat = 180 * next_unit() - 90;
                lng = 360 * next_unit() - 180;
            }
            if (fabs(lat) > 90) lat = copysign(180 - fabs(lat), lat);
            if (lng > 180) lng -= 360;
            printf("%.9f %.9f\n", lat, lng);
        }
        return fflush(stdout) != 0;
    }
    int res = atoi(argv[1]), parent = atoi(argv[2]);
    size_t count = 0, room = 1024;
    H3Index *cells = malloc(room * sizeof(H3Index));
    LatLng g;
    while (cells && scanf("%lf %lf", &g.lat, &g.lng) == 2) {
        if (count == room) cells = realloc(cells, (room *= 2) * sizeof(H3Index));
        if (!cells) break;
        g = (LatLng){degsToRads(g.lat), degsToRads(g.lng)};
        if (latLngToCell(&g, res, &cells[count++])) return 1;
    }
    if (!cells) return 1;
    put_counts(cells, count, res);
    /* Parents straight from the cells, not from the rows above. */
    for (size_t i = 0; i < count; i++)
        if (cellToParent(cells[i], parent, &cells[i])) return 1;
    put_counts(cells, count, parent);
    free(cells);
    return fflush(stdout) != 0;
}
