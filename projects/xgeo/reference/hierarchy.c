/* Reference rows for reference/hierarchy.xsh.
 *
 * `hierarchy generate` writes the queries. `hierarchy < queries` writes the answers of the
 * linked H3 library. H3 checks resolution arguments but not the cell itself, so an
 * invalid cell usually succeeds with a meaningless index. The rule applied here is: a
 * resolution error H3 reports comes first, then "invalid" where isValidCell is false,
 * then whatever H3 returned. How often H3 accepted an invalid cell goes to stderr. */
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

#define MAX_CHILDREN 1000000

static uint64_t rng_state = 0x9e3779b97f4a7c15ULL;
static long accepted_invalid = 0;

static uint64_t next_word(void) {
    rng_state ^= rng_state >> 12;
    rng_state ^= rng_state << 25;
    rng_state ^= rng_state >> 27;
    return rng_state * 0x2545f4914f6cdd1dULL;
}

static H3Index make_cell(int res, int base, const int *digits) {
    H3Index h = (1ULL << 59) | ((uint64_t)res << 52) | ((uint64_t)base << 45);
    for (int r = 1; r <= 15; r++)
        h |= (uint64_t)(r <= res ? digits[r - 1] : 7) << (3 * (15 - r));
    return h;
}

/* Digits after a pentagon base cell start with zeros half of the time, which reaches
 * the deleted direction's neighborhood at depth. */
static H3Index random_cell(int res, int base) {
    int digits[15] = {0};
    H3Index h;
    do {
        int zeros = next_word() >> 63 ? 0 : (int)(next_word() % (unsigned)(res + 1));
        for (int r = 0; r < res; r++) digits[r] = r < zeros ? 0 : (int)((next_word() >> 8) % 7);
        h = make_cell(res, base, digits);
    } while (!isValidCell(h));
    return h;
}

static void levels(H3Index h) { printf("levels %" PRId64 "\n", (int64_t)h); }
static void children(H3Index h, int res) { printf("children %" PRId64 " %d\n", (int64_t)h, res); }
static void place(H3Index h, int res, int64_t pos) {
    printf("place %" PRId64 " %d %" PRId64 "\n", (int64_t)h, res, pos);
}

static void places(H3Index h) {
    int own = getResolution(h);
    for (int res = own; res <= 15; res++) {
        int64_t size;
        if (cellToChildrenSize(h, res, &size)) exit(1);
        int64_t some[] = {-1, 0, 1, size / 6, size / 2, size - 1, size,
                          (int64_t)(next_word() >> 1) % size, INT64_MIN, INT64_MAX};
        for (size_t i = 0; i < sizeof(some) / sizeof(some[0]); i++) place(h, res, some[i]);
    }
    place(h, own - 1, 0);
    place(h, -1, 0);
    place(h, 16, 0);
}

static int generate(void) {
    H3Index base[122], pentagons[12];
    if (getRes0Cells(base)) return 1;
    for (int i = 0; i < 122; i++) {
        levels(base[i]);
        for (int res = 0; res <= 3; res++) children(base[i], res);
        places(base[i]);
    }
    for (int res = 0; res <= 15; res++) {
        if (getPentagons(res, pentagons)) return 1;
        for (int i = 0; i < 12; i++) {
            levels(pentagons[i]);
            for (int finer = res; finer <= res + 3 && finer <= 16; finer++) children(pentagons[i], finer);
            places(pentagons[i]);
            if (res == 15) continue;
            H3Index near[7] = {0};
            if (cellToChildren(pentagons[i], res + 1, near)) return 1;
            for (int j = 0; j < 7; j++)
                if (near[j]) levels(near[j]);
        }
    }
    children(base[4], 6);
    children(base[5], 6);
    children(base[5], 7);
    children(base[5], 8);
    children(base[4], 15);
    for (int res = 0; res <= 15; res++) {
        for (int i = 0; i < 244; i++) {
            H3Index h = random_cell(res, i % 122);
            levels(h);
            levels(h ^ (1ULL << (next_word() % 64)));
            if (i % 8 == 0) {
                children(h, res - 1);
                children(h, res + 1);
                children(h, res + 2);
                places(h);
            }
        }
    }
    static const uint64_t bad[] = {
        0, UINT64_MAX, 1, 0x7fffffffffffffffULL, 0x8000000000000000ULL,
        0x80f5fffffffffffULL,  /* base cell 122 */
        0x80fffffffffffffULL,  /* base cell 127 */
        0x81093ffffffffffULL,  /* pentagon base cell 4, deleted direction */
        0x8108fffffffffffULL,  /* resolution 1 with an unused digit in use */
        0x85184927ffffffeULL,  /* an unused digit that is not 7 */
        0x115283473fffffffULL}; /* a directed edge */
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        levels(bad[i]);
        for (int res = -1; res <= 16; res++) {
            children(bad[i], res);
            place(bad[i], res, 0);
            place(bad[i], res, -1);
        }
    }
    return fflush(stdout) != 0;
}

static const char *resolution_error(H3Error error) {
    if (error == E_RES_DOMAIN) return "resolution";
    if (error == E_RES_MISMATCH) return "mismatch";
    return NULL;
}

static void show(H3Index h, H3Error error, int64_t value) {
    const char *name = resolution_error(error);
    if (name) {
        printf(" %s", name);
    } else if (!isValidCell(h)) {
        if (!error) accepted_invalid++;
        printf(" invalid");
    } else if (error == E_DOMAIN) {
        printf(" position");
    } else if (error) {
        fprintf(stderr, "unexpected H3 error %u for %" PRIx64 "\n", error, h);
        exit(1);
    } else {
        printf(" %" PRId64, value);
    }
}

static int answer(void) {
    char line[128], op[16];
    long level_rows = 0, child_rows = 0, child_cells = 0, place_rows = 0;
    while (fgets(line, sizeof(line), stdin)) {
        int64_t id, pos = 0;
        int res = 0;
        if (sscanf(line, "%15s %" SCNd64 " %d %" SCNd64, op, &id, &res, &pos) < 2) return 1;
        H3Index h = (H3Index)id;
        if (!strcmp(op, "levels")) {
            level_rows++;
            printf("%" PRId64, id);
            for (res = -1; res <= 16; res++) {
                H3Index out = 0;
                int64_t size = 0, where = 0;
                H3Error error = cellToParent(h, res, &out);
                show(h, error, (int64_t)out);
                error = cellToChildrenSize(h, res, &size);
                show(h, error, size);
                error = cellToCenterChild(h, res, &out);
                show(h, error, (int64_t)out);
                error = cellToChildPos(h, res, &where);
                show(h, error, where);
            }
            putchar('\n');
        } else if (!strcmp(op, "children")) {
            child_rows++;
            printf("%" PRId64 " %d", id, res);
            int64_t size = 0;
            H3Error error = cellToChildrenSize(h, res, &size);
            if (error || !isValidCell(h)) {
                show(h, error, 0);
                putchar('\n');
            } else if (size > MAX_CHILDREN) {
                puts(" limit"); /* the native limit, not an H3 error */
            } else {
                H3Index *cells = calloc((size_t)size, sizeof(H3Index));
                if (!cells || cellToChildren(h, res, cells)) return 1;
                printf(" %" PRId64 "\n", size);
                for (int64_t i = 0; i < size; i++) printf("%" PRId64 "\n", (int64_t)cells[i]);
                child_cells += size;
                free(cells);
            }
        } else {
            place_rows++;
            H3Index out = 0;
            H3Error error = childPosToCell(pos, h, res, &out);
            printf("place %" PRId64 " %d %" PRId64, id, res, pos);
            show(h, error, (int64_t)out);
            putchar('\n');
        }
    }
    fprintf(stderr,
            "hierarchy: %ld cells by 18 resolutions by 4 functions, %ld child lists with %ld cells, "
            "%ld positions, %ld answers where H3 accepted an invalid cell\n",
            level_rows, child_rows, child_cells, place_rows, accepted_invalid);
    return fflush(stdout) != 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "generate")) return generate();
    return argc == 1 ? answer() : 2;
}
