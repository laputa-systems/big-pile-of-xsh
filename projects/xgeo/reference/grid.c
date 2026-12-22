/* Reference rows for reference/grid.xsh.
 *
 * `grid generate` writes the queries. `grid < queries` writes H3's answers: for a disk one
 * row per distance with that ring's cells sorted by ID, because H3 does not specify an
 * order, and for a pair whether the cells are neighbors. A distance H3 rejects comes first,
 * then "invalid" where isValidCell is false, because H3 does not check the cell.
 *
 * Rings come from gridDiskDistances. gridRing has to agree unless it lists a cell twice.
 * At resolution 1 and distances 12 to 16 its fast walk around the globe can miss every
 * pentagon and close on itself. At distance 12 it then returns, for example, 72 entries
 * with 61 cells for a ring of 50. */
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

#define MAX_DISTANCE 576 /* the native limit, not an H3 one */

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

static void disk(H3Index h, int k) { printf("disk %" PRId64 " %d\n", (int64_t)h, k); }
static void pair(H3Index a, H3Index b) { printf("pair %" PRId64 " %" PRId64 "\n", (int64_t)a, (int64_t)b); }

static void disks_of_children(H3Index h, int res, int k) {
    int64_t size;
    if (cellToChildrenSize(h, res, &size)) fail("children size", h);
    H3Index *cells = calloc((size_t)size, sizeof(H3Index));
    if (!cells || cellToChildren(h, res, cells)) fail("children", h);
    for (int64_t i = 0; i < size; i++) disk(cells[i], k);
    free(cells);
}

/* The cell with every cell within two steps, which has neighbors and near misses. */
static void pairs_around(H3Index h) {
    H3Index near[19] = {0};
    if (gridDisk(h, 2, near)) fail("pairs", h);
    for (int i = 0; i < 19; i++)
        if (near[i]) pair(h, near[i]);
}

static H3Index random_cell(int res) {
    LatLng g = {asin(2 * next_unit() - 1), 2 * M_PI * next_unit() - M_PI};
    H3Index h;
    if (latLngToCell(&g, res, &h)) fail("random cell", 0);
    return h;
}

static int generate(void) {
    H3Index base[122], pentagons[12];
    if (getRes0Cells(base)) return 1;
    for (int res = 0; res <= 3; res++)
        for (int i = 0; i < 122; i++) disks_of_children(base[i], res, 1);
    for (int i = 0; i < 122; i++) {
        disk(base[i], 0);
        disk(base[i], 3);
        disk(base[i], 12); /* the whole grid and empty rings after it */
        pairs_around(base[i]);
    }
    for (int res = 1; res <= 15; res++) {
        if (getPentagons(res, pentagons)) return 1;
        for (int i = 0; i < 12; i++) {
            H3Index parent;
            if (cellToParent(pentagons[i], res > 1 ? res - 2 : 0, &parent)) return 1;
            disks_of_children(parent, res, 2);
            disk(pentagons[i], 5);
            pairs_around(pentagons[i]);
            H3Index near[7] = {0};
            if (gridDisk(pentagons[i], 1, near)) return 1;
            for (int j = 0; j < 7; j++) {
                if (near[j]) disk(near[j], 4);
                if (near[j]) pairs_around(near[j]);
            }
        }
        for (int i = 0; i < 200; i++) {
            H3Index h = random_cell(res);
            disk(h, i % 4);
            if (i % 8 == 0) pairs_around(h);
        }
    }
    /* Points on the 30 icosahedron edges. */
    if (getPentagons(0, pentagons)) return 1;
    for (int a = 0; a < 12; a++) {
        for (int b = a + 1; b < 12; b++) {
            LatLng p, q;
            if (cellToLatLng(pentagons[a], &p) || cellToLatLng(pentagons[b], &q)) return 1;
            double u[3] = {cos(p.lat) * cos(p.lng), cos(p.lat) * sin(p.lng), sin(p.lat)};
            double v[3] = {cos(q.lat) * cos(q.lng), cos(q.lat) * sin(q.lng), sin(q.lat)};
            double dot = u[0] * v[0] + u[1] * v[1] + u[2] * v[2];
            if (dot < 0.4 || dot > 0.5) continue;
            for (int res = 0; res <= 15; res++) {
                double t = next_unit(), m[3];
                for (int d = 0; d < 3; d++) m[d] = (1 - t) * u[d] + t * v[d];
                LatLng g = {atan2(m[2], sqrt(m[0] * m[0] + m[1] * m[1])), atan2(m[1], m[0])};
                H3Index h;
                if (latLngToCell(&g, res, &h)) return 1;
                disk(h, 3);
            }
        }
    }
    static const double fixed[][2] = {{90, 0}, {-90, 0}, {0, 180}, {0, -179.9999999}, {52.5, 180}, {0, 0}};
    for (size_t i = 0; i < sizeof(fixed) / sizeof(fixed[0]); i++) {
        for (int res = 0; res <= 15; res++) {
            LatLng g = {degsToRads(fixed[i][0]), degsToRads(fixed[i][1])};
            H3Index h;
            if (latLngToCell(&g, res, &h)) return 1;
            disk(h, 2);
        }
    }
    disk(0x8108bffffffffffULL, 12); /* where gridRing repeats cells */
    disk(random_cell(1), 40);
    disk(random_cell(2), 40);
    disk(random_cell(9), 60);
    for (int res = 4; res <= 7; res++) {
        if (getPentagons(res, pentagons)) return 1;
        disk(pentagons[res], 12);
    }
    for (int i = 0; i < 400; i++) {
        H3Index h = random_cell(i % 16), flipped = h ^ (1ULL << (next_word() % 64));
        disk(flipped, i % 3 - 1);
        pair(h, flipped);
        pair(flipped, h);
        pair(h, random_cell(i % 16));
        pair(h, random_cell((i + 1) % 16));
        if (i < 16) {
            disk(h, -1);
            disk(h, INT_MIN);
            disk(h, MAX_DISTANCE + 1);
            disk(h, INT_MAX);
        }
    }
    static const uint64_t bad[] = {0, UINT64_MAX, 0x80f5fffffffffffULL, 0x81093ffffffffffULL, 0x115283473fffffffULL};
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        for (int k = -1; k <= 1; k++) disk(bad[i], k);
        pair(bad[i], bad[i]);
        pair(bad[i], base[0]);
        pair(base[0], bad[i]);
    }
    return fflush(stdout) != 0;
}

static int by_id(const void *a, const void *b) {
    H3Index x = *(const H3Index *)a, y = *(const H3Index *)b;
    return (x > y) - (x < y);
}

static long disks = 0, cells = 0, short_disks = 0, whole = 0, pairs = 0, adjacent = 0, twice = 0;

static void answer_disk(H3Index h, int k) {
    int64_t size;
    H3Error error = maxGridDiskSize(k, &size);
    printf("disk %" PRId64 " %d", (int64_t)h, k);
    if (error == E_DOMAIN) {
        puts(" distance");
        return;
    }
    if (error) fail("disk size", h);
    if (!isValidCell(h)) {
        puts(" invalid");
        return;
    }
    if (k > MAX_DISTANCE) {
        puts(" limit");
        return;
    }
    putchar('\n');
    disks++;
    H3Index *found = calloc((size_t)size, sizeof(H3Index)), *ring = calloc((size_t)size, sizeof(H3Index)),
            *again = calloc((size_t)size, sizeof(H3Index));
    int *distance = calloc((size_t)size, sizeof(int));
    if (!found || !ring || !again || !distance) fail("memory", h);
    if (gridDiskDistances(h, k, found, distance)) fail("gridDiskDistances", h);
    int64_t total = 0;
    for (int d = 0; d <= k; d++) {
        int64_t count = 0, other = 0, room = d ? 6 * d : 1;
        for (int64_t i = 0; i < size; i++)
            if (found[i] && distance[i] == d) ring[count++] = found[i];
        qsort(ring, (size_t)count, sizeof(H3Index), by_id);
        memset(again, 0, (size_t)room * sizeof(H3Index));
        if (gridRing(h, d, again)) fail("gridRing", h);
        for (int64_t i = 0; i < room; i++)
            if (again[i]) again[other++] = again[i];
        qsort(again, (size_t)other, sizeof(H3Index), by_id);
        if (other != count || memcmp(ring, again, (size_t)count * sizeof(H3Index))) {
            int64_t repeated = 0;
            for (int64_t i = 1; i < other; i++) repeated += again[i] == again[i - 1];
            if (!repeated) fail("gridRing differs", h);
            twice++;
        }
        if (d == 1 && count != (isPentagon(h) ? 5 : 6)) fail("neighbor count", h);
        printf("%" PRId64 " ", count);
        for (int64_t i = 0; i < count; i++) printf(i ? " %" PRId64 : "%" PRId64, (int64_t)ring[i]);
        putchar('\n');
        total += count;
    }
    int64_t grid;
    if (getNumCells(getResolution(h), &grid)) fail("grid size", h);
    cells += total;
    short_disks += total < size && total < grid;
    whole += total == grid;
    free(found);
    free(ring);
    free(again);
    free(distance);
}

static void answer_pair(H3Index a, H3Index b) {
    printf("pair %" PRId64 " %" PRId64, (int64_t)a, (int64_t)b);
    if (!isValidCell(a) || !isValidCell(b)) {
        puts(" invalid");
        return;
    }
    int out = 0;
    H3Error error = areNeighborCells(a, b, &out);
    if (error == E_RES_MISMATCH) {
        puts(" mismatch");
    } else if (error) {
        fail("areNeighborCells", a);
    } else {
        puts(out ? " true" : " false");
        adjacent += out;
    }
    pairs++;
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "generate")) return generate();
    if (argc != 1) return 2;
    char line[128], op[8];
    while (fgets(line, sizeof(line), stdin)) {
        int64_t a, b;
        if (sscanf(line, "%7s %" SCNd64 " %" SCNd64, op, &a, &b) != 3) return 1;
        if (!strcmp(op, "disk"))
            answer_disk((H3Index)a, (int)b);
        else
            answer_pair((H3Index)a, (H3Index)b);
    }
    fprintf(stderr,
            "grid: %ld disks with %ld cells, %ld short of a full disk because of a pentagon, "
            "%ld covering the whole grid, %ld rings where gridRing repeats cells, "
            "%ld pairs of valid cells, %ld of them neighbors\n",
            disks, cells, short_disks, whole, twice, pairs, adjacent);
    return fflush(stdout) != 0;
}
