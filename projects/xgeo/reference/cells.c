#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include "h3api.h"

static int generate(void) {
    for (int res = 0; res <= 15; ++res) {
        for (int base = 0; base < 122; ++base) {
            int digits[15];
            for (int i = 0; i < res; ++i) digits[i] = (base + i + res) % 7;
            H3Index id;
            H3Error err = constructCell(res, base, digits, &id);
            if (err == E_DELETED_DIGIT) {
                for (int i = 0; i < res; ++i) digits[i] = 0;
                err = constructCell(res, base, digits, &id);
            }
            if (err || !isValidCell(id)) return 1;
            printf("%" PRIu64 "\n", id);
            printf("%" PRIu64 "\n", id ^ (UINT64_C(1) << ((base + res) % 63)));
        }
        const LatLng points[] = {{degsToRads(90), 0}, {degsToRads(-90), 0},
                                 {0, degsToRads(179.999)}, {0, degsToRads(-179.999)}};
        for (int i = 0; i < 4; ++i) {
            H3Index id;
            if (latLngToCell(&points[i], res, &id)) return 1;
            printf("%" PRIu64 "\n", id);
        }
    }
    return fflush(stdout) != 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "generate")) return generate();
    if (argc != 1) return 1;
    H3Index id;
    while (scanf("%" SCNu64, &id) == 1) {
        if (!isValidCell(id)) {
            puts("invalid");
            continue;
        }
        int res = getResolution(id);
        int base = getBaseCellNumber(id);
        int digits[15];
        int64_t path = 0;
        for (int i = 0; i < res; ++i) {
            if (getIndexDigit(id, i + 1, &digits[i])) return 1;
            path = path * 10 + digits[i];
        }
        printf("%d %d %" PRId64 "\n", res, base, path);
    }
    return !feof(stdin) || ferror(stdin) || fflush(stdout) != 0;
}
