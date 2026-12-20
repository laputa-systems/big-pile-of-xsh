#include <ctype.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h3api.h"

#define CENTER_TOL_RADS 1e-12

static int ids(void) {
    for (int base = 0; base < 122; base++) {
        int digits[15] = {0};
        H3Index id;
        if (constructCell(0, base, digits, &id) != E_SUCCESS) return 1;
        if (!isValidCell(id) || getResolution(id) != 0 ||
            getBaseCellNumber(id) != base)
            return 1;
        printf("%" PRIu64 "\n", id);
    }
    return fflush(stdout) != 0;
}

static int check(FILE *in) {
    char line[256];
    int seen[122] = {0};
    int line_no = 0;
    int count = 0;
    double worst_lat = 0.0;
    double worst_lng = 0.0;

    while (fgets(line, sizeof(line), in)) {
        line_no++;
        uint64_t raw;
        double lat, lng;
        int consumed = 0;
        if (sscanf(line, "%" SCNu64 " %lf %lf %n", &raw, &lat, &lng,
                   &consumed) != 3) {
            fprintf(stderr, "line %d: expected id lat lng\n", line_no);
            return 1;
        }
        for (const char *p = line + consumed; *p; p++) {
            if (!isspace((unsigned char)*p)) {
                fprintf(stderr, "line %d: trailing text\n", line_no);
                return 1;
            }
        }
        if (!isfinite(lat) || !isfinite(lng)) {
            fprintf(stderr, "line %d: nonfinite coordinate\n", line_no);
            return 1;
        }
        H3Index id = (H3Index)raw;
        if (!isValidCell(id) || getResolution(id) != 0) {
            fprintf(stderr, "line %d: not a valid resolution-0 cell\n",
                    line_no);
            return 1;
        }
        int base = getBaseCellNumber(id);
        if (base < 0 || base >= 122 || seen[base]) {
            fprintf(stderr, "line %d: duplicate or invalid base cell\n",
                    line_no);
            return 1;
        }
        seen[base] = 1;

        LatLng expected;
        if (cellToLatLng(id, &expected) != E_SUCCESS) {
            fprintf(stderr, "line %d: reference cellToLatLng failed\n",
                    line_no);
            return 1;
        }
        double dlat = fabs(expected.lat - lat);
        double dlng = fabs(expected.lng - lng);
        if (dlat > worst_lat) worst_lat = dlat;
        if (dlng > worst_lng) worst_lng = dlng;
        if (dlat > CENTER_TOL_RADS || dlng > CENTER_TOL_RADS) {
            fprintf(stderr,
                    "line %d: base %d off by dlat=%.17g dlng=%.17g\n",
                    line_no, base, dlat, dlng);
            return 1;
        }

        LatLng got = {lat, lng};
        H3Index roundtrip = 0;
        if (latLngToCell(&got, 0, &roundtrip) != E_SUCCESS ||
            roundtrip != id) {
            fprintf(stderr, "line %d: base %d roundtrip mismatch\n", line_no,
                    base);
            return 1;
        }
        count++;
    }
    if (ferror(in)) {
        fprintf(stderr, "read error\n");
        return 1;
    }
    for (int base = 0; base < 122; base++) {
        if (!seen[base]) {
            fprintf(stderr, "missing base cell %d\n", base);
            return 1;
        }
    }
    if (count != 122) {
        fprintf(stderr, "expected 122 centers, got %d\n", count);
        return 1;
    }
    printf("checked 122 centers within %.3g rad; worst dlat=%.17g "
           "dlng=%.17g; exact roundtrip matched\n",
           CENTER_TOL_RADS, worst_lat, worst_lng);
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && (!strcmp(argv[1], "generate") || !strcmp(argv[1], "ids")))
        return ids();
    if (argc == 1) return check(stdin);
    if (argc == 2 && !strcmp(argv[1], "check")) return check(stdin);
    if (argc == 3 && !strcmp(argv[1], "check")) {
        FILE *in = fopen(argv[2], "r");
        if (!in) {
            perror(argv[2]);
            return 1;
        }
        int status = check(in);
        if (fclose(in) != 0) {
            perror(argv[2]);
            return 1;
        }
        return status;
    }
    fprintf(stderr, "usage: %s [generate | ids | check [FILE]]\n", argv[0]);
    return 1;
}
