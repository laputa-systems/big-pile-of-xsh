/* Reference rows for reference/coverage.xsh.
 *
 * `coverage generate` writes queries. `coverage < queries` writes H3's answers. H3 does not
 * specify the order of compactCells or of a polygon's cells, so those are sorted by ID.
 * uncompactCells keeps H3's order.
 *
 * Where H3 does not check its input, the query is answered by the native rule and the
 * summary counts how often H3 returned success all the same: cells for which isValidCell is
 * false ("invalid"), cells of several resolutions ("mismatch") and repeated cells
 * ("duplicate") in compactCells, vertices that are no coordinate ("latlng") and loops around a
 * pole ("polygon").
 *
 * Polygon cells come from polygonToCellsExperimental in center mode. Two other answers check it.
 * polygonToCells is another algorithm for the same question. It has to find the same cells,
 * except that it may miss some when a loop crosses the antimeridian. At resolutions 0 through 3
 * every cell center of the globe is also tested against the loops by even-odd counting on
 * unrolled longitudes, which shares no code with H3.
 *
 * A loop that crosses the antimeridian and also reaches longitude 0 is answered "polygon" as
 * well. H3 accepts it, and the same containment test counts how often its cells are wrong. */
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

#define MAX_LIST 1000000 /* the native limit, not an H3 one */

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

static void *grab(int64_t count, size_t size) {
    void *p = calloc((size_t)(count ? count : 1), size);
    if (!p) fail("memory", (H3Index)count);
    return p;
}

static H3Index at(double lat, double lng, int res) {
    LatLng g = {lat, lng};
    H3Index h;
    if (latLngToCell(&g, res, &h)) fail("cell", 0);
    return h;
}

static H3Index random_cell(int res) { return at(asin(2 * next_unit() - 1), 2 * M_PI * next_unit() - M_PI, res); }

static void put_cells(const char *op, const H3Index *cells, int64_t count) {
    fputs(op, stdout);
    for (int64_t i = 0; i < count; i++)
        if (cells[i]) printf(" %" PRId64, (int64_t)cells[i]);
    putchar('\n');
}

static H3Index *children(H3Index h, int res, int64_t *count) {
    if (cellToChildrenSize(h, res, count)) fail("children size", h);
    H3Index *cells = grab(*count, sizeof(H3Index));
    if (cellToChildren(h, res, cells)) fail("children", h);
    return cells;
}

/* Descendants of a cell in random order with every `drop`th left out on average. */
static void compact_children(H3Index h, int levels, int drop) {
    int64_t count, kept = 0;
    H3Index *cells = children(h, getResolution(h) + levels, &count);
    for (int64_t i = 0; i < count; i++)
        if (!drop || next_word() % (uint64_t)drop) cells[kept++] = cells[i];
    for (int64_t i = kept - 1; i > 0; i--) {
        int64_t j = (int64_t)(next_word() % (uint64_t)(i + 1));
        H3Index t = cells[i];
        cells[i] = cells[j];
        cells[j] = t;
    }
    put_cells("compact", cells, kept);
    free(cells);
}

static void compact_disk(H3Index h, int k) {
    int64_t count;
    if (maxGridDiskSize(k, &count)) fail("disk size", h);
    H3Index *cells = grab(count, sizeof(H3Index)), *packed = grab(count, sizeof(H3Index));
    if (gridDisk(h, k, cells)) fail("disk", h);
    put_cells("compact", cells, count);
    int64_t kept = 0;
    for (int64_t i = 0; i < count; i++)
        if (cells[i]) cells[kept++] = cells[i];
    if (compactCells(cells, packed, kept)) fail("compact disk", h);
    char op[32];
    snprintf(op, sizeof(op), "uncompact %d", getResolution(h));
    put_cells(op, packed, kept);
    free(cells);
    free(packed);
}

static void generate_sets(void) {
    H3Index base[122], pentagons[12];
    if (getRes0Cells(base)) fail("base cells", 0);
    put_cells("compact", NULL, 0);
    put_cells("uncompact 3", NULL, 0);
    put_cells("compact", base, 122);
    for (int res = 1; res <= 3; res++) {
        /* The whole globe. */
        int64_t total, used = 0;
        if (getNumCells(res, &total)) fail("count", 0);
        H3Index *all = grab(total, sizeof(H3Index));
        for (int i = 0; i < 122; i++) {
            int64_t count;
            H3Index *cells = children(base[i], res, &count);
            memcpy(all + used, cells, (size_t)count * sizeof(H3Index));
            used += count;
            free(cells);
        }
        put_cells("compact", all, used);
        free(all);
    }
    for (int res = 0; res <= 15; res++) {
        if (getPentagons(res, pentagons)) fail("pentagons", 0);
        for (int i = 0; i < 12; i++) {
            for (int levels = 1; levels <= 3 && res + levels <= 15; levels++) {
                compact_children(pentagons[i], levels, 0);
                compact_children(pentagons[i], levels, 20);
            }
            compact_disk(pentagons[i], 6);
        }
        for (int i = 0; i < 10; i++) {
            H3Index h = random_cell(res);
            for (int levels = 1; levels <= 3 && res + levels <= 15; levels++)
                compact_children(h, levels, i ? 5 * i * i : 0);
            compact_disk(h, i);
            printf("uncompact %d %" PRId64 " %" PRId64 " %" PRId64 "\n", res < 13 ? res + 3 : 15, (int64_t)h,
                   (int64_t)random_cell(res < 13 ? res + 1 : 15), (int64_t)h);
            printf("uncompact %d %" PRId64 "\n", res - 1, (int64_t)h);
            printf("uncompact %d %" PRId64 "\n", 16, (int64_t)h);
            if (!i) printf("uncompact %d %" PRId64 "\n", 15, (int64_t)h); /* over the limit above resolution 8 */
        }
        int64_t count;
        H3Index h = random_cell(res);
        H3Index *cells = children(h, res < 15 ? res + 1 : 15, &count);
        cells[count - 1] = cells[0];
        put_cells("compact", cells, count);
        for (int64_t i = 0; i < count; i++) cells[i] = cells[0];
        put_cells("compact", cells, count);
        cells[0] = random_cell((res + 5) % 16);
        put_cells("compact", cells, count);
        cells[0] = h ^ (1ULL << (next_word() % 63));
        put_cells("compact", cells, count);
        put_cells("uncompact 15", cells, count);
        free(cells);
    }
}

typedef struct {
    int count;
    LatLng verts[512];
} Ring;

static double wrap(double lng) { return lng > M_PI ? lng - 2 * M_PI : lng < -M_PI ? lng + 2 * M_PI : lng; }

/* A star-shaped loop around a point. `reach` is in radians. */
static Ring ring(LatLng c, double reach, int count, double wobble) {
    Ring r = {.count = count};
    double turn = next_word() % 2 ? 1 : -1, start = next_unit();
    double p[3] = {cos(c.lat) * cos(c.lng), cos(c.lat) * sin(c.lng), sin(c.lat)};
    double n[3] = {-sin(c.lat) * cos(c.lng), -sin(c.lat) * sin(c.lng), cos(c.lat)};
    double e[3] = {-sin(c.lng), cos(c.lng), 0};
    for (int i = 0; i < count; i++) {
        double angle = turn * 2 * M_PI * (i + start) / count, d = reach * (1 - wobble * next_unit()), q[3];
        for (int k = 0; k < 3; k++) q[k] = cos(d) * p[k] + sin(d) * (cos(angle) * n[k] + sin(angle) * e[k]);
        r.verts[i] = (LatLng){atan2(q[2], hypot(q[0], q[1])), atan2(q[1], q[0])};
    }
    return r;
}

static void put_ring(const Ring *r) {
    printf(" %d", r->count);
    for (int i = 0; i < r->count; i++) printf(" %.17g %.17g", r->verts[i].lat, r->verts[i].lng);
}

static void put_polygon(int res, int cap, const Ring *outer, const Ring *holes, int count) {
    printf("polygon %d %d", res, cap);
    put_ring(outer);
    for (int i = 0; i < count; i++) put_ring(&holes[i]);
    putchar('\n');
}

static Ring degrees(int count, const double *pairs) {
    Ring r = {.count = count};
    for (int i = 0; i < count; i++) r.verts[i] = (LatLng){degsToRads(pairs[2 * i]), degsToRads(pairs[2 * i + 1])};
    return r;
}

/* One plain loop and one with holes around a point, about `cells` cells wide. */
static void polygons_at(LatLng c, int res, double cells) {
    double width = 0.17 * pow(7, -0.5 * res), reach = width * cells;
    if (reach > 0.8) reach = 0.8;
    Ring outer = ring(c, reach, 3 + (int)(next_word() % 10), 0.5);
    put_polygon(res, MAX_LIST, &outer, NULL, 0);
    outer = ring(c, reach, 5 + (int)(next_word() % 10), 0.2);
    Ring holes[2] = {ring(c, reach * 0.35, 3 + (int)(next_word() % 5), 0.4)};
    LatLng beside = outer.verts[0];
    beside.lat = c.lat + (beside.lat - c.lat) * 0.7;
    beside.lng = wrap(c.lng + wrap(beside.lng - c.lng) * 0.7);
    holes[1] = ring(beside, reach * 0.15, 4, 0.1);
    put_polygon(res, MAX_LIST, &outer, holes, 2);
}

static double random_degrees(int limit) { return 10 * ((int)(next_word() % (uint64_t)(limit / 5 + 1)) - limit / 10); }

/* Loops that cross the antimeridian, up to and past longitude 0, and tangled loops with
 * vertices on a grid of ten degrees. */
static void generate_wide_loops(const Ring *small) {
    static const double ends[] = {-1, -1e-9, 0, 1e-9, 1};
    for (int i = 0; i < 5; i++) {
        for (int side = -1; side <= 1; side += 2) {
            double lng[] = {170, -90, ends[i]}, pairs[12];
            for (int j = 0; j < 3; j++) {
                pairs[2 * j] = 0;
                pairs[10 - 2 * j] = 30;
                pairs[2 * j + 1] = pairs[11 - 2 * j] = side * lng[j];
            }
            Ring wide = degrees(6, pairs);
            for (int res = 0; res <= 2; res++) {
                put_polygon(res, MAX_LIST, &wide, NULL, 0);
                put_polygon(res, MAX_LIST, small, &wide, 1);
            }
        }
    }
    /* Where polygonToCells misses cells. */
    static const double missed[][14] = {
        {70, -110, -10, 110, -30, -150, 20, 110, 10, 40, -20, -180, -90, 130},
        {90, -180, 20, 170, 20, -160, -50, 90, -40, -110, -10, 80, -50, -180},
    };
    for (int i = 0; i < 2; i++) {
        Ring loop = degrees(7, missed[i]);
        put_polygon(1, MAX_LIST, &loop, NULL, 0);
    }
    for (int i = 0; i < 240; i++) {
        Ring loops[3];
        int count = 1 + (int)(next_word() % 3);
        for (int k = 0; k < count; k++) {
            double pairs[14];
            int size = 3 + (int)(next_word() % 5);
            for (int j = 0; j < size; j++) {
                pairs[2 * j] = random_degrees(90);
                pairs[2 * j + 1] = random_degrees(180);
            }
            loops[k] = degrees(size, pairs);
        }
        put_polygon(i % 4 ? i % 2 : 2, MAX_LIST, &loops[0], &loops[1], count - 1);
    }
}

static void generate_polygons(void) {
    H3Index pentagons[12];
    for (int res = 0; res <= 15; res++) {
        if (getPentagons(res, pentagons)) fail("pentagons", 0);
        for (int i = 0; i < 12; i++) {
            LatLng c;
            if (cellToLatLng(pentagons[i], &c)) fail("center", pentagons[i]);
            polygons_at(c, res, 5);
        }
        for (int i = 0; i < 40; i++)
            polygons_at((LatLng){asin(2 * next_unit() - 1), 2 * M_PI * next_unit() - M_PI}, res, 1 + i % 8);
        for (int i = 0; i < 8; i++) {
            /* Across the antimeridian, then near a pole without touching it where cells are small. */
            polygons_at((LatLng){(i - 3.5) * 0.35, i % 2 ? M_PI : -3.14159}, res, 5);
            double width = 0.17 * pow(7, -0.5 * res);
            polygons_at((LatLng){(i % 2 ? 1 : -1) * (M_PI_2 - 9 * width), i * 0.8 - 3}, res, 5);
        }
        for (int i = 0; i < 6; i++) {
            /* Vertices on cell centers, where a ray meets the vertex it is level with. */
            H3Index h = i < 2 ? pentagons[i + 3] : random_cell(res), cells[61] = {0};
            int distances[61];
            if (gridDiskDistances(h, 4, cells, distances)) fail("disk", h);
            LatLng c;
            if (cellToLatLng(h, &c)) fail("center", h);
            Ring outer = {0};
            double angles[61];
            for (int j = 0; j < 61; j++) {
                LatLng v;
                if (!cells[j] || distances[j] != 2 + i % 3) continue;
                if (cellToLatLng(cells[j], &v)) fail("center", cells[j]);
                double angle = atan2(v.lat - c.lat, wrap(v.lng - c.lng) * cos(c.lat));
                int k = outer.count++;
                while (k > 0 && angles[k - 1] > angle) {
                    angles[k] = angles[k - 1];
                    outer.verts[k] = outer.verts[k - 1];
                    k--;
                }
                angles[k] = angle;
                outer.verts[k] = v;
            }
            put_polygon(res, MAX_LIST, &outer, NULL, 0);
            put_polygon(res, 3, &outer, NULL, 0);
        }
        LatLng c = {0.3, -0.4};
        Ring many = ring(c, 0.17 * pow(7, -0.5 * res) * 4, 300, 0.6);
        put_polygon(res, MAX_LIST, &many, NULL, 0);
        /* One point, a line, a loop without area and a hole larger than its polygon. */
        Ring small = ring(c, 0.17 * pow(7, -0.5 * res) * 3, 4, 0), large = ring(c, 0.17 * pow(7, -0.5 * res) * 6, 6, 0);
        put_polygon(res, MAX_LIST, &small, &large, 1);
        Ring empty = {0};
        put_polygon(res, MAX_LIST, &empty, &small, 1);
        put_polygon(res, MAX_LIST, &small, &empty, 1);
        for (small.count = 3; small.count > 0; small.count--) put_polygon(res, MAX_LIST, &small, NULL, 0);
        small.count = 3;
        small.verts[2] = small.verts[0];
        put_polygon(res, MAX_LIST, &small, NULL, 0);
    }
    /* Wide boxes, where whole coarse cells lie inside. */
    static const double boxes[][8] = {
        {-30, -40, -30, 60, 45, 60, 45, -40}, {-20, 150, -20, -150, 20, -150, 20, 150},
        {10, -170, 10, 5, 80, 5, 80, -170},   {-85, -179, -85, 0, 0, 0, 0, -179},
        {-10, -180, -10, 0, 10, 0, 10, -180}, {-10, 0, -10, 180, 10, 180, 10, 0},
    };
    for (size_t i = 0; i < sizeof(boxes) / sizeof(boxes[0]); i++) {
        Ring box = degrees(4, boxes[i]);
        LatLng c = {(box.verts[0].lat + box.verts[2].lat) / 2, wrap(box.verts[0].lng + 0.4)};
        Ring hole = ring(c, 0.1, 8, 0.3);
        for (int res = 0; res <= 4; res++) {
            put_polygon(res, MAX_LIST, &box, NULL, 0);
            put_polygon(res, MAX_LIST, &box, &hole, 1);
        }
        put_polygon(15, MAX_LIST, &box, NULL, 0);
        put_polygon(5, 1000, &box, NULL, 0);
    }
    /* San Francisco with the hole from H3's own tests. */
    Ring sf = {6,
               {{0.659966917655, -2.1364398519396},
                {0.6595011102219, -2.1359434279405},
                {0.6583348114025, -2.1354884206045},
                {0.6581220034068, -2.1382437718946},
                {0.6594479998527, -2.1384597563896},
                {0.6599990002976, -2.1376771158464}}};
    Ring sf_hole = {3,
                    {{0.6595072188743, -2.1371053983433},
                     {0.6591482046471, -2.1373141048153},
                     {0.6592295020837, -2.1365222838402}}};
    for (int res = 5; res <= 10; res++) {
        put_polygon(res, MAX_LIST, &sf, NULL, 0);
        put_polygon(res, MAX_LIST, &sf, &sf_hole, 1);
    }
    for (int i = 0; i < 4; i++) {
        Ring bad = sf;
        if (i == 0) bad.verts[2].lat = 1.6;
        if (i == 1) bad.verts[2].lat = -1.6;
        if (i == 2) bad.verts[2].lng = 3.2;
        if (i == 3) bad.verts[2].lng = -5;
        put_polygon(8, MAX_LIST, &bad, NULL, 0);
        put_polygon(8, MAX_LIST, &sf, &bad, 1);
        put_polygon(i % 2 ? 16 : -1, MAX_LIST, i < 2 ? &bad : &sf, NULL, 0);
    }
    for (int i = 0; i < 8; i++) {
        Ring polar = ring((LatLng){i % 2 ? M_PI_2 - 0.1 : 0.1 - M_PI_2, i}, 0.3, 3 + i, 0);
        put_polygon(3, MAX_LIST, &polar, NULL, 0);
        put_polygon(3, MAX_LIST, &sf, &polar, 1);
    }
    generate_wide_loops(&sf);
}

static int by_id(const void *a, const void *b) {
    H3Index x = *(const H3Index *)a, y = *(const H3Index *)b;
    return (x > y) - (x < y);
}

static long packed = 0, packed_cells = 0, unpacked = 0, unpacked_cells = 0, unchecked = 0;
static long polygons = 0, polygon_cells = 0, empty = 0, traced = 0, gave_up = 0, holed = 0, limited = 0, refused = 0;
static long missing = 0, missing_cells = 0, contained = 0, on_edge = 0, wide = 0, wide_wrong = 0;

static int64_t put_sorted(H3Index *cells, int64_t size) {
    int64_t count = 0;
    for (int64_t i = 0; i < size; i++)
        if (cells[i]) cells[count++] = cells[i];
    qsort(cells, (size_t)count, sizeof(H3Index), by_id);
    printf("%" PRId64, count);
    for (int64_t i = 0; i < count; i++) printf(" %" PRId64, (int64_t)cells[i]);
    putchar('\n');
    return count;
}

static void answer_compact(H3Index *cells, int64_t count) {
    H3Index *out = grab(count, sizeof(H3Index));
    H3Error error = compactCells(cells, out, count);
    const char *reason = NULL;
    for (int64_t i = 0; i < count && !reason; i++)
        if (!isValidCell(cells[i])) reason = "invalid";
    for (int64_t i = 0; i < count && !reason; i++)
        if (getResolution(cells[i]) != getResolution(cells[0])) reason = "mismatch";
    if (!reason) {
        qsort(cells, (size_t)count, sizeof(H3Index), by_id);
        for (int64_t i = 1; i < count && !reason; i++)
            if (cells[i] == cells[i - 1]) reason = "duplicate";
    }
    if (reason) {
        unchecked += !error;
        puts(reason);
    } else if (error) {
        fail("compactCells", cells[0]);
    } else {
        packed++;
        packed_cells += count;
        put_sorted(out, count);
    }
    free(out);
}

static void answer_uncompact(const H3Index *cells, int64_t count, int res) {
    for (int64_t i = 0; i < count; i++) {
        if (!isValidCell(cells[i])) {
            puts("invalid");
            return;
        }
    }
    int64_t size;
    H3Error error = uncompactCellsSize(cells, count, res, &size);
    if (error == E_RES_MISMATCH) {
        puts("mismatch");
        return;
    }
    if (error) fail("uncompactCellsSize", (H3Index)res);
    if (size > MAX_LIST) {
        puts("limit");
        return;
    }
    H3Index *out = grab(size, sizeof(H3Index));
    if (uncompactCells(cells, count, out, size, res)) fail("uncompactCells", (H3Index)res);
    printf("%" PRId64, size);
    for (int64_t i = 0; i < size; i++) printf(" %" PRId64, (int64_t)out[i]);
    putchar('\n');
    unpacked++;
    unpacked_cells += size;
    free(out);
}

static int around_pole(const GeoLoop *loop) {
    double turned = 0;
    for (int i = 0; i < loop->numVerts; i++)
        turned += wrap(loop->verts[(i + 1) % loop->numVerts].lng - loop->verts[i].lng);
    return fabs(turned) > M_PI;
}

static int crosses_antimeridian(const GeoLoop *loop) {
    for (int i = 0; i < loop->numVerts; i++)
        if (fabs(loop->verts[(i + 1) % loop->numVerts].lng - loop->verts[i].lng) > M_PI) return 1;
    return 0;
}

static int reaches_zero(const GeoLoop *loop) {
    for (int i = 0; i < loop->numVerts; i++) {
        double a = loop->verts[i].lng, b = loop->verts[(i + 1) % loop->numVerts].lng;
        if (fabs(a - b) <= M_PI && a * b <= 0) return 1;
    }
    return 0;
}

/* 1 inside, 0 outside, -1 within 1e-9 rad of a side. The loop is unrolled from its first vertex,
 * so its longitudes never jump, and the point is tried at every full turn. */
static int in_loop(const GeoLoop *loop, LatLng p) {
    int inside = 0;
    for (int turn = -2; turn <= 2; turn++) {
        double x = p.lng + 2 * M_PI * turn, x1 = loop->numVerts ? loop->verts[0].lng : 0;
        int odd = 0;
        for (int i = 0; i < loop->numVerts; i++) {
            LatLng a = loop->verts[i], b = loop->verts[(i + 1) % loop->numVerts];
            double dx = wrap(b.lng - a.lng), dy = b.lat - a.lat, length = dx * dx + dy * dy;
            double along = length > 0 ? ((x - x1) * dx + (p.lat - a.lat) * dy) / length : 0;
            along = along < 0 ? 0 : along > 1 ? 1 : along;
            if (hypot(x - x1 - along * dx, p.lat - a.lat - along * dy) < 1e-9) return -1;
            if ((a.lat > p.lat) != (b.lat > p.lat) && x < x1 + (p.lat - a.lat) / dy * dx) odd ^= 1;
            x1 += dx;
        }
        inside |= odd;
    }
    return inside;
}

/* How many cells of the globe a sorted answer has wrong. */
static long count_wrong(const GeoPolygon *polygon, int res, const H3Index *found, int64_t count) {
    static H3Index *globe[4];
    static LatLng *centers[4];
    static int64_t sizes[4];
    if (!globe[res]) {
        H3Index base[122];
        if (getRes0Cells(base) || getNumCells(res, &sizes[res])) fail("globe", 0);
        globe[res] = grab(sizes[res], sizeof(H3Index));
        centers[res] = grab(sizes[res], sizeof(LatLng));
        for (int64_t i = 0, used = 0; i < 122; i++) {
            int64_t size;
            H3Index *cells = children(base[i], res, &size);
            memcpy(globe[res] + used, cells, (size_t)size * sizeof(H3Index));
            used += size;
            free(cells);
        }
        for (int64_t i = 0; i < sizes[res]; i++)
            if (cellToLatLng(globe[res][i], &centers[res][i])) fail("center", globe[res][i]);
    }
    long wrong = 0;
    for (int64_t i = 0; i < sizes[res]; i++) {
        int inside = in_loop(&polygon->geoloop, centers[res][i]);
        for (int k = 0; k < polygon->numHoles && inside > 0; k++) {
            int hole = in_loop(&polygon->holes[k], centers[res][i]);
            inside = hole < 0 ? -1 : !hole;
        }
        if (inside < 0)
            on_edge++;
        else
            wrong += inside != !!bsearch(&globe[res][i], found, (size_t)count, sizeof(H3Index), by_id);
    }
    return wrong;
}

static void answer_polygon(const GeoPolygon *polygon, int res, int64_t cap) {
    int64_t size;
    if (res < 0 || res > 15) {
        if (maxPolygonToCellsSizeExperimental(polygon, res, 0, &size) != E_RES_DOMAIN) fail("resolution", 0);
        puts("resolution");
        refused++;
        return;
    }
    for (int i = -1; i < polygon->numHoles; i++) {
        const GeoLoop *loop = i < 0 ? &polygon->geoloop : &polygon->holes[i];
        for (int j = 0; j < loop->numVerts; j++) {
            if (!(fabs(loop->verts[j].lat) <= M_PI_2 && fabs(loop->verts[j].lng) <= M_PI)) {
                puts("latlng");
                refused++;
                return;
            }
        }
    }
    for (int i = -1; i < polygon->numHoles; i++) {
        if (around_pole(i < 0 ? &polygon->geoloop : &polygon->holes[i])) {
            puts("polygon");
            refused++;
            return;
        }
    }
    int crosses = 0, unfit = 0;
    for (int i = -1; i < polygon->numHoles; i++) {
        const GeoLoop *loop = i < 0 ? &polygon->geoloop : &polygon->holes[i];
        crosses |= crosses_antimeridian(loop);
        unfit |= crosses_antimeridian(loop) && reaches_zero(loop);
    }
    H3Index *out = grab(cap, sizeof(H3Index));
    H3Error error = polygonToCellsExperimental(polygon, res, 0, cap, out);
    if (unfit) {
        if (error || res > 3) fail("wide loop", (H3Index)error);
        int64_t kept = 0;
        for (int64_t i = 0; i < cap; i++)
            if (out[i]) out[kept++] = out[i];
        qsort(out, (size_t)kept, sizeof(H3Index), by_id);
        wide++;
        wide_wrong += count_wrong(polygon, res, out, kept) > 0;
        puts("polygon");
        refused++;
        free(out);
        return;
    }
    if (error == E_MEMORY_BOUNDS) {
        puts("limit");
        limited++;
        free(out);
        return;
    }
    if (error) fail("polygonToCellsExperimental", (H3Index)res);
    int64_t count = put_sorted(out, cap);
    polygons++;
    polygon_cells += count;
    empty += !count;
    holed += polygon->numHoles > 0;
    if (res <= 3) {
        if (count_wrong(polygon, res, out, count)) fail("containment differs", count ? out[0] : 0);
        contained++;
    }
    /* polygonToCells needs an extent in both directions. */
    if (!maxPolygonToCellsSize(polygon, res, 0, &size)) {
        H3Index *again = grab(size, sizeof(H3Index));
        error = polygonToCells(polygon, res, 0, again);
        int64_t other = 0;
        for (int64_t i = 0; i < size && !error; i++)
            if (again[i]) again[other++] = again[i];
        qsort(again, (size_t)other, sizeof(H3Index), by_id);
        int64_t shared = 0;
        for (int64_t i = 0; i < other; i++)
            shared += bsearch(&again[i], out, (size_t)count, sizeof(H3Index), by_id) != NULL;
        if (!error && (shared != other || (other != count && !(crosses && res <= 3))))
            fail("polygonToCells differs", count ? out[0] : 0);
        if (error)
            gave_up++;
        else if (other != count)
            missing++, missing_cells += count - other;
        else
            traced++;
        free(again);
    }
    free(out);
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "generate")) {
        generate_sets();
        generate_polygons();
        return fflush(stdout) != 0;
    }
    if (argc != 1) return 2;
    char *line = NULL;
    size_t room = 0;
    while (getline(&line, &room, stdin) > 0) {
        char *save, *op = strtok_r(line, " \n", &save), *word;
        if (!strcmp(op, "polygon")) {
            int res = atoi(strtok_r(NULL, " \n", &save));
            int64_t cap = atoll(strtok_r(NULL, " \n", &save));
            GeoLoop loops[8] = {0};
            int count = 0;
            while ((word = strtok_r(NULL, " \n", &save))) {
                GeoLoop *loop = &loops[count++];
                loop->numVerts = atoi(word);
                loop->verts = grab(loop->numVerts, sizeof(LatLng));
                for (int i = 0; i < loop->numVerts; i++) {
                    loop->verts[i].lat = strtod(strtok_r(NULL, " \n", &save), NULL);
                    loop->verts[i].lng = strtod(strtok_r(NULL, " \n", &save), NULL);
                }
            }
            GeoPolygon polygon = {loops[0], count - 1, loops + 1};
            answer_polygon(&polygon, res, cap);
            for (int i = 0; i < count; i++) free(loops[i].verts);
            continue;
        }
        int res = strcmp(op, "uncompact") ? 0 : atoi(strtok_r(NULL, " \n", &save));
        H3Index *cells = grab((int64_t)strlen(save) / 2 + 1, sizeof(H3Index));
        int64_t count = 0;
        while ((word = strtok_r(NULL, " \n", &save))) cells[count++] = (H3Index)atoll(word);
        if (!strcmp(op, "compact"))
            answer_compact(cells, count);
        else
            answer_uncompact(cells, count, res);
        free(cells);
    }
    free(line);
    fprintf(stderr,
            "coverage: %ld sets with %ld cells compacted, %ld uncompacted to %ld cells, %ld unusable sets H3 accepts, "
            "%ld polygons (%ld with holes, %ld without cells) covering %ld cells, %ld of them the same from "
            "polygonToCells, %ld where it misses %ld cells and %ld where it fails, %ld over the limit, %ld refused\n"
            "coverage: containment agrees for all %ld polygons at resolutions 0-3 except %ld centers on a side; of the "
            "%ld refused for the antimeridian and longitude 0 it finds H3's cells wrong in %ld\n",
            packed, packed_cells, unpacked, unpacked_cells, unchecked, polygons, holed, empty, polygon_cells, traced,
            missing, missing_cells, gave_up, limited, refused, contained, on_edge, wide, wide_wrong);
    return fflush(stdout) != 0;
}
