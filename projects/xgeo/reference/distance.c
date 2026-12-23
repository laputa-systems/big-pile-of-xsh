/* Reference rows for reference/distance.xsh.
 *
 * `distance generate` writes pairs of cells. `distance < pairs` writes H3's distance between them and
 * the cells of its path, in H3's order. "invalid" stands where isValidCell is false for either
 * cell, because H3 does not check them. `distance search COUNT` lays out paths between random
 * cells near pentagons at resolutions 1 through 6 until it has COUNT of them, writes the pairs
 * H3 refuses and reports the reasons. */
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

#define MAX_PATH_CELLS 1000000 /* the native limit, not an H3 one */

static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;

static uint64_t next_word(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    return rng_state * 0x2545f4914f6cdd1dULL;
}

static double next_unit(void) { return (double)(next_word() >> 11) / 9007199254740992.0; }

static void fail(const char *what, H3Index h) {
    fprintf(stderr, "%s: %" PRIx64 "\n", what, h);
    exit(1);
}

/* Distances have no size limit, so long ones go without their path. */
static void pair(const char *op, H3Index a, H3Index b) {
    printf("%s %" PRId64 " %" PRId64 "\n", op, (int64_t)a, (int64_t)b);
}

static H3Index random_cell(int res) {
    LatLng g = {asin(2 * next_unit() - 1), 2 * M_PI * next_unit() - M_PI};
    H3Index h;
    if (latLngToCell(&g, res, &h)) fail("random cell", 0);
    return h;
}

/* A cell within about `rads` of another one. */
static H3Index nearby(H3Index h, double rads) {
    LatLng g;
    if (cellToLatLng(h, &g)) fail("center", h);
    double angle = 2 * M_PI * next_unit(), r = rads * next_unit();
    double p[3] = {cos(g.lat) * cos(g.lng), cos(g.lat) * sin(g.lng), sin(g.lat)};
    double n[3] = {-sin(g.lat) * cos(g.lng), -sin(g.lat) * sin(g.lng), cos(g.lat)};
    double e[3] = {-sin(g.lng), cos(g.lng), 0}, q[3];
    for (int d = 0; d < 3; d++) q[d] = cos(r) * p[d] + sin(r) * (cos(angle) * n[d] + sin(angle) * e[d]);
    LatLng to = {atan2(q[2], hypot(q[0], q[1])), atan2(q[1], q[0])};
    H3Index out;
    if (latLngToCell(&to, getResolution(h), &out)) fail("nearby", h);
    return out;
}

static void all_pairs(int res, const H3Index *cells, int64_t count) {
    for (int64_t i = 0; i < count; i++)
        for (int64_t j = 0; j < count; j++)
            if (cells[i] && cells[j]) pair("path", cells[i], cells[j]);
    (void)res;
}

static int generate(void) {
    H3Index base[122], pentagons[12];
    if (getRes0Cells(base)) return 1;
    all_pairs(0, base, 122);
    for (int res = 1; res <= 15; res++) {
        if (getPentagons(res, pentagons)) return 1;
        for (int i = 0; i < 12; i++) {
            /* Every pair within two steps of a pentagon, where the grid has its gap. */
            H3Index near[19] = {0};
            if (gridDisk(pentagons[i], 2, near)) return 1;
            all_pairs(res, near, 19);
            /* Longer lines through the pentagon's base cell and into its neighbors. */
            double reach = 0.3 * pow(7, -0.5 * res) * (res < 3 ? 1 : 30);
            for (int j = 0; j < 40; j++) {
                H3Index a = nearby(pentagons[i], reach);
                pair("path", a, nearby(pentagons[i], reach));
                pair("distance", a, nearby(pentagons[i], 0.4));
                pair("distance", nearby(pentagons[i], 0.2), nearby(pentagons[i], 0.4));
            }
        }
        for (int i = 0; i < 400; i++) {
            H3Index a = random_cell(res);
            pair("path", a, nearby(a, 0.25 * pow(7, -0.5 * res) * 60));
            pair("distance", a, nearby(a, 0.3));
            if (i % 8 == 0) pair("distance", a, random_cell(res));
        }
    }
    /* Lines that pass a pentagon without ending in its base cell, some of which H3 refuses. */
    if (getPentagons(0, pentagons)) return 1;
    for (int i = 0; i < 12; i++) {
        for (int j = 0; j < 600; j++) {
            H3Index middle;
            if (cellToCenterChild(pentagons[i], 1 + j % 5, &middle)) return 1;
            pair("path", nearby(middle, 0.5), nearby(middle, 0.5));
        }
    }
    for (int i = 0; i < 122; i++) {
        /* Coarse lines all over the globe. */
        for (int j = 0; j < 40; j++) {
            H3Index a, b;
            if (cellToCenterChild(base[i], 2, &a)) return 1;
            a = nearby(a, 0.3);
            b = nearby(a, 0.4);
            pair("path", a, b);
            pair("path", b, a);
        }
    }
    static const double poles[][2] = {{90, 0}, {-90, 0}, {0, 180}, {40, -179.99999}};
    for (int i = 0; i < 4; i++) {
        for (int res = 0; res <= 15; res++) {
            LatLng g = {degsToRads(poles[i][0]), degsToRads(poles[i][1])};
            H3Index h;
            if (latLngToCell(&g, res, &h)) return 1;
            for (int j = 0; j < 10; j++) pair("path", nearby(h, pow(7, -0.5 * res) * 3), nearby(h, pow(7, -0.5 * res) * 3));
        }
    }
    for (int i = 0; i < 200; i++) {
        H3Index h = random_cell(i % 16), flipped = h ^ (1ULL << (next_word() % 64));
        pair("distance", h, flipped);
        pair("distance", flipped, h);
        pair("path", h, random_cell((i + 1) % 16));
    }
    /* Lines H3 cannot lay out from either end. The first is from its own tests, the others came
     * from a random search near pentagons at resolutions 1 through 6. */
    static const int64_t refused[][2] = {
        {0x8411b61ffffffff, 0x84016d3ffffffff},     {599320274428493823, 599712281462308863},
        {602962094236631039, 603264974256603135}, {598410758195249151, 597945879525064703},
        {603813540901421055, 603708395941265407}, {605614764688670719, 606319720756412415},
        {590102255630286847, 590001719035822079}, {605622294840082431, 605428147822788607},
        {590584803795927039, 590946680560418815}};
    for (size_t i = 0; i < sizeof(refused) / sizeof(refused[0]); i++) {
        pair("path", (H3Index)refused[i][0], (H3Index)refused[i][1]);
        pair("path", (H3Index)refused[i][1], (H3Index)refused[i][0]);
    }
    pair("path", 0x820807fffffffffULL, 0x8208e7fffffffffULL); /* one it can only lay out from the far end */
    H3Index a = random_cell(13);
    pair("path", a, nearby(a, 1e-3));
    static const uint64_t bad[] = {0, UINT64_MAX, 0x80f5fffffffffffULL, 0x81093ffffffffffULL, 0x115283473fffffffULL};
    for (int i = 0; i < 5; i++) {
        pair("path", bad[i], bad[i]);
        pair("path", base[0], bad[i]);
        pair("distance", bad[i], base[0]);
    }
    return fflush(stdout) != 0;
}

static int search(long wanted) {
    long found = 0, failed = 0, pentagon = 0;
    H3Index pentagons[6][12];
    for (int res = 1; res <= 6; res++)
        if (getPentagons(res, pentagons[res - 1])) return 1;
    for (long i = 0; found < wanted; i++) {
        int res = 1 + (int)(i % 6);
        H3Index near = pentagons[res - 1][next_word() % 12], a = nearby(near, 0.5), b = nearby(near, 0.5);
        int64_t size;
        if (gridPathCellsSize(a, b, &size)) continue;
        H3Index *path = calloc((size_t)size, sizeof(H3Index));
        if (!path) fail("memory", a);
        H3Error error = gridPathCells(a, b, path);
        free(path);
        if (!error) {
            found++;
            continue;
        }
        if (error == E_FAILED) failed++;
        else if (error == E_PENTAGON) pentagon++;
        else fail("unexpected error", a);
        pair("path", a, b);
    }
    fprintf(stderr, "distance search: %ld paths, %ld refused with E_FAILED and %ld with E_PENTAGON\n", found, failed,
            pentagon);
    return fflush(stdout) != 0;
}

static long measured = 0, undefined = 0, paths = 0, cells = 0, bent = 0, limited = 0, longest = 0;

static void print_error(H3Error error, H3Index h) {
    if (error == E_RES_MISMATCH) puts(" mismatch");
    else if (error == E_FAILED) puts(" undefined");
    else if (error == E_PENTAGON) puts(" pentagon");
    else fail("unexpected error", h);
}

static void answer(const char *op, H3Index a, H3Index b) {
    printf("%s %" PRId64 " %" PRId64, op, (int64_t)a, (int64_t)b);
    if (!isValidCell(a) || !isValidCell(b)) {
        puts(" invalid");
        return;
    }
    int64_t distance, size;
    H3Error error = gridDistance(a, b, &distance);
    if (error) {
        undefined += error == E_FAILED;
        print_error(error, a);
        return;
    }
    measured++;
    if (distance > longest) longest = distance;
    printf(" %" PRId64, distance);
    if (op[0] == 'd') {
        putchar('\n');
        return;
    }
    if (gridPathCellsSize(a, b, &size) || size != distance + 1) fail("path size", a);
    if (size > MAX_PATH_CELLS) {
        limited++;
        puts(" limit");
        return;
    }
    H3Index *path = calloc((size_t)size, sizeof(H3Index));
    if (!path) fail("memory", a);
    error = gridPathCells(a, b, path);
    if (error) {
        bent++;
        print_error(error, a);
    } else {
        for (int64_t i = 0; i < size; i++) printf(" %" PRId64, (int64_t)path[i]);
        putchar('\n');
        paths++;
        cells += size;
    }
    free(path);
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "generate")) return generate();
    if (argc == 3 && !strcmp(argv[1], "search")) return search(atol(argv[2]));
    if (argc != 1) return 2;
    char line[128], op[16];
    while (fgets(line, sizeof(line), stdin)) {
        int64_t a, b;
        if (sscanf(line, "%15s %" SCNd64 " %" SCNd64, op, &a, &b) != 3) return 1;
        answer(op, (H3Index)a, (H3Index)b);
    }
    fprintf(stderr,
            "distance: %ld distances (longest %ld) and %ld pairs without one, %ld paths with %ld cells, "
            "%ld paths H3 refuses, %ld over the native limit\n",
            measured, longest, undefined, paths, cells, bent, limited);
    return fflush(stdout) != 0;
}
