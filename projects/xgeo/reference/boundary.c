/* Checks reference/boundary.xsh against H3's cellToBoundary.
 *
 * `boundary generate` writes cell IDs. `boundary QUERIES < ROWS` requires one native row
 * per ID, in order, with H3's vertex count and vertex order, each vertex within
 * TOLERANCE_RADS of H3's, and "invalid" exactly where isValidCell is false.
 *
 * `boundary show ID...` prints H3's rows; tests/boundary_test.xsh holds some of them. */
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

/* 6.4 micrometers. The run prints the shortest side seen and H3's own rounding. */
#define TOLERANCE_RADS 1e-12

static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;

static uint64_t next_word(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    return rng_state * 0x2545f4914f6cdd1dULL;
}

static double next_unit(void) { return (double)(next_word() >> 11) / 9007199254740992.0; }

static void emit(H3Index h) { printf("%" PRId64 "\n", (int64_t)h); }

static int emit_children(H3Index h, int res) {
    int64_t size;
    if (cellToChildrenSize(h, res, &size)) return 1;
    H3Index *cells = calloc((size_t)size, sizeof(H3Index));
    if (!cells || cellToChildren(h, res, cells)) return 1;
    for (int64_t i = 0; i < size; i++) emit(cells[i]);
    free(cells);
    return 0;
}

static int emit_point(LatLng g) {
    for (int res = 0; res <= 15; res++) {
        H3Index h;
        if (latLngToCell(&g, res, &h)) return 1;
        emit(h);
    }
    return 0;
}

static void to_vec(LatLng g, double v[3]) {
    v[0] = cos(g.lat) * cos(g.lng);
    v[1] = cos(g.lat) * sin(g.lng);
    v[2] = sin(g.lat);
}

/* Angle between two nearby points, from the chord, so longitudes near a pole or on
 * either side of the antimeridian compare correctly. */
static double apart(LatLng a, LatLng b) {
    double u[3], v[3];
    to_vec(a, u);
    to_vec(b, v);
    return sqrt((u[0] - v[0]) * (u[0] - v[0]) + (u[1] - v[1]) * (u[1] - v[1]) +
                (u[2] - v[2]) * (u[2] - v[2]));
}

static int generate(void) {
    H3Index base[122], pentagons[12];
    LatLng corner[12];
    if (getRes0Cells(base)) return 1;
    for (int res = 0; res <= 3; res++)
        for (int i = 0; i < 122; i++)
            if (emit_children(base[i], res)) return 1;
    for (int res = 4; res <= 15; res++) {
        if (getPentagons(res, pentagons)) return 1;
        for (int i = 0; i < 12; i++) {
            H3Index parent;
            if (cellToParent(pentagons[i], res - 2, &parent) || emit_children(parent, res)) return 1;
        }
    }
    if (getPentagons(0, pentagons)) return 1;
    for (int i = 0; i < 12; i++)
        if (cellToLatLng(pentagons[i], &corner[i])) return 1;
    /* Random points on the 30 icosahedron edges: sides that cross faces. */
    for (int a = 0; a < 12; a++) {
        for (int b = a + 1; b < 12; b++) {
            double u[3], v[3], m[3];
            to_vec(corner[a], u);
            to_vec(corner[b], v);
            double dot = u[0] * v[0] + u[1] * v[1] + u[2] * v[2];
            if (dot < 0.4 || dot > 0.5) continue;
            for (int n = 0; n < 24; n++) {
                double t = next_unit(), norm = 0;
                for (int d = 0; d < 3; d++) m[d] = (1 - t) * u[d] + t * v[d];
                for (int d = 0; d < 3; d++) norm += m[d] * m[d];
                LatLng g = {asin(m[2] / sqrt(norm)), atan2(m[1], m[0])};
                if (emit_point(g)) return 1;
            }
        }
    }
    static const double fixed[][2] = {{90, 0}, {-90, 0}, {89.999999, 77}, {-89.999999, -103},
        {0, 180}, {0, -179.9999999}, {52.5, 179.9999999}, {-41.25, -180}, {0, 0}};
    for (size_t i = 0; i < sizeof(fixed) / sizeof(fixed[0]); i++) {
        LatLng g = {degsToRads(fixed[i][0]), degsToRads(fixed[i][1])};
        if (emit_point(g)) return 1;
    }
    for (int i = 0; i < 1000; i++) {
        LatLng g = {asin(2 * next_unit() - 1), 2 * M_PI * next_unit() - M_PI};
        if (emit_point(g)) return 1;
    }
    for (int i = 0; i < 500; i++) {
        LatLng g = {asin(2 * next_unit() - 1), 2 * M_PI * next_unit() - M_PI};
        H3Index h;
        if (latLngToCell(&g, i % 16, &h)) return 1;
        emit(h ^ (1ULL << (next_word() % 64)));
    }
    return fflush(stdout) != 0;
}

/* How far apart H3 itself puts a corner shared by a cell and its neighbor. */
static double reference_spread(H3Index h, const CellBoundary *own) {
    H3Index near[7] = {0};
    double worst = 0;
    if (gridDisk(h, 1, near)) exit(1);
    for (int v = 0; v < own->numVerts; v++) {
        int shared = 0;
        for (int n = 0; n < 7; n++) {
            CellBoundary other;
            if (!near[n] || near[n] == h) continue;
            if (cellToBoundary(near[n], &other)) exit(1);
            double best = 10;
            for (int w = 0; w < other.numVerts; w++) best = fmin(best, apart(own->verts[v], other.verts[w]));
            if (best < 1e-9) {
                shared++;
                worst = fmax(worst, best);
            }
        }
        if (!shared) {
            fprintf(stderr, "no neighbor shares vertex %d of %" PRIx64 "\n", v, h);
            exit(1);
        }
    }
    return worst;
}

static int check(const char *path) {
    FILE *queries = fopen(path, "r");
    char query[64], row[1024];
    long rows = 0, invalid = 0, vertices = 0, same_bits = 0, by_count[11] = {0}, by_res[16] = {0};
    double worst = 0, spread = 0, shortest = 10;
    if (!queries) return 2;
    while (fgets(query, sizeof(query), queries)) {
        rows++;
        if (!fgets(row, sizeof(row), stdin)) {
            fprintf(stderr, "row %ld missing\n", rows);
            return 1;
        }
        char *at;
        int64_t id = strtoll(query, NULL, 10);
        H3Index h = (H3Index)id;
        if (strtoll(row, &at, 10) != id) {
            fprintf(stderr, "row %ld is for another cell\n", rows);
            return 1;
        }
        if (!isValidCell(h)) {
            if (strcmp(at, " invalid\n")) {
                fprintf(stderr, "invalid cell %" PRIx64 " accepted\n", h);
                return 1;
            }
            invalid++;
            continue;
        }
        CellBoundary want;
        if (cellToBoundary(h, &want)) return 1;
        char *end;
        long count = strtol(at, &end, 10);
        if (end == at || count != want.numVerts) {
            fprintf(stderr, "%" PRIx64 ": %ld vertices, H3 has %d\n", h, count, want.numVerts);
            return 1;
        }
        for (int v = 0; v < want.numVerts; v++) {
            LatLng got;
            at = end;
            got.lat = strtod(at, &end);
            if (end == at) return 1;
            at = end;
            got.lng = strtod(at, &end);
            if (end == at) return 1;
            double off = apart(got, want.verts[v]);
            if (!(off <= TOLERANCE_RADS)) {
                fprintf(stderr, "%" PRIx64 " vertex %d is %g rad from H3\n", h, v, off);
                return 1;
            }
            worst = fmax(worst, off);
            vertices++;
            shortest = fmin(shortest, apart(want.verts[v], want.verts[(v + 1) % want.numVerts]));
            same_bits += got.lat == want.verts[v].lat && got.lng == want.verts[v].lng;
        }
        if (*end != '\n') return 1;
        by_count[want.numVerts]++;
        by_res[getResolution(h)]++;
        if (rows % 16 == 0) spread = fmax(spread, reference_spread(h, &want));
    }
    if (fgets(row, sizeof(row), stdin)) {
        fprintf(stderr, "extra row\n");
        return 1;
    }
    printf("boundary: %ld rows, %ld invalid, %ld vertices, %ld with H3's exact coordinates, worst %g rad\n", rows,
           invalid, vertices, same_bits, worst);
    printf("boundary: H3 places a corner shared by neighbors up to %g rad apart\n", spread);
    printf("boundary: shortest side %g rad\n", shortest);
    printf("boundary: cells by vertex count:");
    for (int i = 0; i < 11; i++)
        if (by_count[i]) printf(" %d:%ld", i, by_count[i]);
    printf("\nboundary: cells by resolution:");
    for (int i = 0; i < 16; i++) printf(" %ld", by_res[i]);
    putchar('\n');
    return rows == 0;
}

static int show(int count, char **ids) {
    for (int i = 0; i < count; i++) {
        CellBoundary b;
        H3Index h = (H3Index)strtoll(ids[i], NULL, 10);
        if (!isValidCell(h) || cellToBoundary(h, &b)) return 1;
        printf("%s %d", ids[i], b.numVerts);
        for (int v = 0; v < b.numVerts; v++) printf(" %.17g %.17g", b.verts[v].lat, b.verts[v].lng);
        putchar('\n');
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc > 2 && !strcmp(argv[1], "show")) return show(argc - 2, argv + 2);
    if (argc != 2) return 2;
    return strcmp(argv[1], "generate") ? check(argv[1]) : generate();
}
