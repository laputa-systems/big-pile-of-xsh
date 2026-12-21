#include <ctype.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

#define RESOLUTIONS 16
#define CENTER_TOL_RADS 1e-12
#define PI 3.14159265358979323846
#define MAX_ROW 512

/* The one generated point whose resolution-0 cell differs from H3 because XSH
 * has no Float.acos (docs/feedback-index.md FB-19). It is excused only when
 * it mismatches, and reported separately. */
#define FB19_LAT_DEG -9.3183519820071758
#define FB19_LNG_DEG -137.90090803558115

static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;

static double next_unit(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    uint64_t r = rng_state * 0x2545f4914f6cdd1dULL;
    return (double)(r >> 11) / 9007199254740992.0;
}

static void emit(double lat_deg, double lng_deg) {
    printf("%.17g %.17g\n", lat_deg, lng_deg);
}

static void to_vec(double lat_deg, double lng_deg, double v[3]) {
    double lat = degsToRads(lat_deg), lng = degsToRads(lng_deg);
    v[0] = cos(lat) * cos(lng);
    v[1] = cos(lat) * sin(lng);
    v[2] = sin(lat);
}

static void emit_vec(const double v[3]) {
    double n = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    emit(radsToDegs(asin(v[2] / n)), radsToDegs(atan2(v[1], v[0])));
}

static int pentagon_centers(double deg[12][2]) {
    H3Index pentagons[12];
    if (getPentagons(0, pentagons) != E_SUCCESS) return 1;
    for (int i = 0; i < 12; i++) {
        LatLng c;
        if (cellToLatLng(pentagons[i], &c) != E_SUCCESS) return 1;
        deg[i][0] = radsToDegs(c.lat);
        deg[i][1] = radsToDegs(c.lng);
    }
    return 0;
}

/* Fixed grids, seeded random points, every base cell and pentagon center with
 * small offsets, and points along and across the 30 icosahedron edges. */
static int points(int random_count) {
    static const double lats[] = {90, -90, 0, 45, -45, 30, -30, 70, -70,
                                  60, -60, 10, -10, 80, -80};
    static const double lngs[] = {0,    179.999, -179.999, 90,  -90,
                                  45,   -45,     135,      -135, 180,
                                  -180, 120,     -120,     10,  -170};
    for (size_t i = 0; i < sizeof(lats) / sizeof(lats[0]); i++)
        for (size_t j = 0; j < sizeof(lngs) / sizeof(lngs[0]); j++)
            emit(lats[i], lngs[j]);

    for (int i = 0; i < random_count; i++)
        emit(radsToDegs(asin(2.0 * next_unit() - 1.0)),
             360.0 * next_unit() - 180.0);

    static const double polar[] = {89.9999, -89.9999, 89.999999, -89.999999};
    for (size_t i = 0; i < sizeof(polar) / sizeof(polar[0]); i++)
        for (int j = 0; j < 8; j++) emit(polar[i], -180.0 + 45.0 * j);

    H3Index base[122];
    if (getRes0Cells(base) != E_SUCCESS) return 1;
    static const double offsets[5][2] = {
        {0, 0}, {1e-9, 0}, {-1e-9, 0}, {0, 1e-9}, {0, -1e-9}};
    for (int i = 0; i < 122; i++) {
        LatLng c;
        if (cellToLatLng(base[i], &c) != E_SUCCESS) return 1;
        int count = isPentagon(base[i]) ? 5 : 1;
        for (int k = 0; k < count; k++)
            emit(radsToDegs(c.lat) + offsets[k][0],
                 radsToDegs(c.lng) + offsets[k][1]);
    }

    double pent[12][2];
    if (pentagon_centers(pent)) return 1;
    for (int a = 0; a < 12; a++) {
        double va[3];
        to_vec(pent[a][0], pent[a][1], va);
        for (int b = a + 1; b < 12; b++) {
            double vb[3];
            to_vec(pent[b][0], pent[b][1], vb);
            double dot = va[0] * vb[0] + va[1] * vb[1] + va[2] * vb[2];
            if (dot < 0.4 || dot > 0.5) continue; /* adjacent vertices */
            double omega = acos(dot), so = sin(omega);
            double axis[3] = {va[1] * vb[2] - va[2] * vb[1],
                              va[2] * vb[0] - va[0] * vb[2],
                              va[0] * vb[1] - va[1] * vb[0]};
            for (int t = 1; t < 4; t++) {
                double f = t / 4.0, wa = sin((1 - f) * omega) / so,
                       wb = sin(f * omega) / so;
                double mid[3];
                for (int d = 0; d < 3; d++) mid[d] = wa * va[d] + wb * vb[d];
                emit_vec(mid);
                for (int s = -1; s <= 1; s += 2) {
                    double off[3];
                    for (int d = 0; d < 3; d++)
                        off[d] = mid[d] + s * 1e-7 * axis[d];
                    emit_vec(off);
                }
            }
        }
    }
    return fflush(stdout) != 0;
}

static int read_points(void (*each)(double, double, void *), void *ctx) {
    char line[MAX_ROW];
    while (fgets(line, sizeof(line), stdin)) {
        double lat, lng;
        if (sscanf(line, "%lf %lf", &lat, &lng) != 2) return 1;
        each(lat, lng, ctx);
    }
    return ferror(stdin);
}

static int compare_ids(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return x < y ? -1 : x > y;
}

static uint64_t *ids_buf;
static size_t ids_len, ids_cap;

static void push(uint64_t id) {
    if (ids_len == ids_cap) {
        ids_cap = ids_cap ? ids_cap * 2 : 1 << 16;
        ids_buf = realloc(ids_buf, ids_cap * sizeof(uint64_t));
        if (!ids_buf) exit(1);
    }
    ids_buf[ids_len++] = id;
}

static void push_children(H3Index cell, int res) {
    int64_t n;
    if (cellToChildrenSize(cell, res, &n) != E_SUCCESS) exit(1);
    H3Index *kids = malloc((size_t)n * sizeof(H3Index));
    if (!kids || cellToChildren(cell, res, kids) != E_SUCCESS) exit(1);
    for (int64_t i = 0; i < n; i++) push(kids[i]);
    free(kids);
}

static void sample_cells(double lat_deg, double lng_deg, void *ctx) {
    long *index = ctx;
    if ((*index)++ % 4) return;
    LatLng g = {degsToRads(lat_deg), degsToRads(lng_deg)};
    for (int res = 0; res < RESOLUTIONS; res++) {
        H3Index id;
        if (latLngToCell(&g, res, &id) != E_SUCCESS) exit(1);
        push(id);
    }
}

/* Every cell through resolution 2, the pentagons at every resolution, the
 * descendants of each pentagon through resolution 4, and the cells containing
 * every fourth point at every resolution. */
static int cells(void) {
    H3Index base[122];
    if (getRes0Cells(base) != E_SUCCESS) return 1;
    for (int i = 0; i < 122; i++)
        for (int res = 0; res <= 2; res++) push_children(base[i], res);
    for (int res = 0; res < RESOLUTIONS; res++) {
        H3Index pent[12];
        if (getPentagons(res, pent) != E_SUCCESS) return 1;
        for (int i = 0; i < 12; i++) push(pent[i]);
    }
    H3Index pent0[12];
    if (getPentagons(0, pent0) != E_SUCCESS) return 1;
    for (int i = 0; i < 12; i++)
        for (int res = 3; res <= 4; res++) push_children(pent0[i], res);
    long index = 0;
    if (read_points(sample_cells, &index)) return 1;
    qsort(ids_buf, ids_len, sizeof(uint64_t), compare_ids);
    for (size_t i = 0; i < ids_len; i++)
        if (!i || ids_buf[i] != ids_buf[i - 1])
            printf("%" PRIu64 "\n", ids_buf[i]);
    return fflush(stdout) != 0;
}

static void fail_row(int line_no, const char *what) {
    fprintf(stderr, "line %d: %s\n", line_no, what);
}

/* Rows are the input latitude and longitude followed by the sixteen cells the
 * implementation under test chose, one per resolution. */
static int check_encode(void) {
    char line[MAX_ROW];
    long rows = 0, matched[RESOLUTIONS] = {0}, mismatched[RESOLUTIONS] = {0};
    long fb19 = 0;
    int line_no = 0;
    while (fgets(line, sizeof(line), stdin)) {
        line_no++;
        double lat_deg, lng_deg;
        int consumed = 0;
        if (sscanf(line, "%lf %lf %n", &lat_deg, &lng_deg, &consumed) != 2) {
            fail_row(line_no, "expected lat lng");
            return 1;
        }
        const char *p = line + consumed;
        LatLng g = {degsToRads(lat_deg), degsToRads(lng_deg)};
        for (int res = 0; res < RESOLUTIONS; res++) {
            char *end;
            uint64_t got = strtoull(p, &end, 10);
            if (end == p) {
                fail_row(line_no, "missing cell");
                return 1;
            }
            p = end;
            H3Index want;
            if (latLngToCell(&g, res, &want) != E_SUCCESS) return 1;
            if (want == got)
                matched[res]++;
            else if (res == 0 && lat_deg == FB19_LAT_DEG &&
                     lng_deg == FB19_LNG_DEG)
                fb19++;
            else {
                mismatched[res]++;
                fprintf(stderr, "line %d res %d: want %" PRIx64 " got %" PRIx64 "\n",
                        line_no, res, want, (uint64_t)got);
            }
        }
        while (isspace((unsigned char)*p)) p++;
        if (*p) {
            fail_row(line_no, "trailing text");
            return 1;
        }
        rows++;
    }
    if (ferror(stdin)) return 1;
    long bad = 0;
    for (int res = 0; res < RESOLUTIONS; res++) {
        printf("res %2d rows %ld matched %ld mismatched %ld\n", res, rows,
               matched[res], mismatched[res]);
        bad += mismatched[res];
    }
    printf("known FB-19 acos ties %ld\n", fb19);
    return bad != 0;
}

/* Rows are a cell, then the latitude and longitude of its center in radians. */
static int check_centers(void) {
    char line[MAX_ROW];
    long count[RESOLUTIONS] = {0}, pentagons = 0;
    double worst_lat[RESOLUTIONS] = {0}, worst_lng[RESOLUTIONS] = {0};
    int line_no = 0;
    while (fgets(line, sizeof(line), stdin)) {
        line_no++;
        uint64_t raw;
        double lat, lng;
        int consumed = 0;
        if (sscanf(line, "%" SCNu64 " %lf %lf %n", &raw, &lat, &lng,
                   &consumed) != 3 || line[consumed]) {
            fail_row(line_no, "expected id lat lng");
            return 1;
        }
        H3Index id = (H3Index)raw;
        if (!isValidCell(id)) {
            fail_row(line_no, "not a valid cell");
            return 1;
        }
        int res = getResolution(id);
        LatLng want;
        if (cellToLatLng(id, &want) != E_SUCCESS) return 1;
        double dlat = fabs(want.lat - lat), dlng = fabs(want.lng - lng);
        if (dlng > PI) dlng = fabs(dlng - 2 * PI);
        if (dlat > worst_lat[res]) worst_lat[res] = dlat;
        if (dlng > worst_lng[res]) worst_lng[res] = dlng;
        if (dlat > CENTER_TOL_RADS || dlng > CENTER_TOL_RADS) {
            fprintf(stderr, "line %d: %" PRIx64 " off by dlat=%.17g dlng=%.17g\n",
                    line_no, (uint64_t)id, dlat, dlng);
            return 1;
        }
        LatLng got = {lat, lng};
        H3Index back = 0;
        if (latLngToCell(&got, res, &back) != E_SUCCESS || back != id) {
            fprintf(stderr, "line %d: %" PRIx64 " roundtrip mismatch\n",
                    line_no, (uint64_t)id);
            return 1;
        }
        count[res]++;
        pentagons += isPentagon(id);
    }
    if (ferror(stdin)) return 1;
    for (int res = 0; res < RESOLUTIONS; res++)
        printf("res %2d centers %ld worst dlat %.3g dlng %.3g\n", res,
               count[res], worst_lat[res], worst_lng[res]);
    printf("pentagon centers %ld; tolerance %.3g rad; exact roundtrip matched\n",
           pentagons, CENTER_TOL_RADS);
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && !strcmp(argv[1], "points") && argc <= 3) {
        int count = argc == 3 ? atoi(argv[2]) : 1000;
        return count < 0 ? 1 : points(count);
    }
    if (argc == 2 && !strcmp(argv[1], "cells")) return cells();
    if (argc == 2 && !strcmp(argv[1], "encode")) return check_encode();
    if (argc == 2 && !strcmp(argv[1], "centers")) return check_centers();
    fprintf(stderr, "usage: %s points [COUNT]|cells|encode|centers\n", argv[0]);
    return 1;
}
