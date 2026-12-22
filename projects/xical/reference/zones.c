/* Compare zones resolved from fixtures/zones with libical's reading of the same
 * VTIMEZONEs. libical picks the sample times: it scans for every offset change,

 * then samples UTC and local times around each one and across the years between.
 *
 * One disagreement is expected. When a zone's first onset turns the clock back,
 * libical takes the second occurrence of the repeated local times. RFC 5545
 * section 3.3.5 says the first, which is also what libical does at every later
 * onset, so the native answer must be earlier by exactly the length of the fold. */
static const struct {
    const char *zone;
    long long from, to;
} first_fold = {"XICAL/South", 1207445400, 1207447200};


struct sample {
    int local;
    long long seconds;
};

/* Seconds of civil fields counted as if they were UTC. */
static long long as_utc(struct icaltimetype time) {
    time.zone = icaltimezone_get_utc_timezone();
    return (long long)icaltime_as_timet(time);
}

static int offset_at(icaltimezone *zone, long long seconds) {
    struct icaltimetype time = utc_time(seconds);
    int daylight;
    return icaltimezone_get_utc_offset_of_utc_time(zone, &time, &daylight);
}

static size_t sample_zone(const char *file, icaltimezone *zone, long long from, long long to,
                          FILE *samples, FILE *expected) {
    static const long long near[] = {-86400, -7200, -3601, -1800, -1, 0, 1, 1800, 3599, 3600, 7200, 86400};
    size_t count = 0;
    int offset = offset_at(zone, from);
    for (long long at = from; at < to; at += 86400) {
        long long picks[32];
        size_t picked = 0;
        int next = offset_at(zone, at + 86400);
        /* One ordinary time of day, different each day, about every 23 days. */
        if (at / 86400 % 23 == 0) picks[picked++] = at + at / 86400 * 7919 % 86400;
        if (next != offset) {
            long long low = at, high = at + 86400;
            while (high - low > 1) {
                long long middle = (low + high) / 2;
                if (offset_at(zone, middle) == offset) {
                    low = middle;
                } else {
                    high = middle;
                }
            }
            for (size_t i = 0; i < sizeof(near) / sizeof(near[0]); ++i) picks[picked++] = high + near[i];
            offset = next;
        }
        for (size_t i = 0; i < picked; ++i) {
            struct icaltimetype utc = utc_time(picks[i]);
            struct icaltimetype local = icaltime_convert_to_zone(utc, zone);
            const char *tzid = icaltimezone_get_tzid(zone);
            fprintf(samples, "%s %s utc %lld\n", file, tzid, picks[i]);
            fprintf(expected, "%04d-%02d-%02d %02d:%02d:%02d\n", local.year, local.month, local.day,
                    local.hour, local.minute, local.second);
            /* The local clock before and after a change differ, so ask about both. */
            int offsets[2] = {offset_at(zone, picks[i] - 86400), offset_at(zone, picks[i])};
            for (int j = 0; j < 1 + (offsets[0] != offsets[1]); ++j) {
                struct icaltimetype wall = utc_time(picks[i] + offsets[j]);
                wall.zone = zone;
                fprintf(samples, "%s %s local %lld\n", file, tzid, picks[i] + offsets[j]);
                ++count;
                fprintf(expected, "%lld\n", (long long)icaltime_as_timet_with_zone(wall, zone));
            }
            ++count;
        }
    }
    return count;
}

static void compare_zones(const char *project) {
    static const struct {
        const char *file;
        int first, last;
    } spans[] = {
        {"changed_rules.ics", 1965, 2060},      {"counted.ics", 2008, 2016},
        {"ended_rules.ics", 1998, 2012},        {"fixed.ics", 1984, 1990},
        {"last_sundays.ics", 1979, 2040},       {"listed_dates.ics", 1880, 1997},
        {"new_year.ics", 1998, 2030},           {"southern_half_hour.ics", 2006, 2110},
        {"weekdays.ics", 1999, 2030},
    };
    char path[4096], command[8192];
    size_t total = 0;
    FILE *samples = fopen("samples.txt", "w"), *expected = fopen("expected.txt", "w");
    if (!samples || !expected) fail("cannot write samples");
    for (size_t i = 0; i < sizeof(spans) / sizeof(spans[0]); ++i) {
        snprintf(path, sizeof(path), "%s/fixtures/zones/%s", project, spans[i].file);
        icalcomponent *root = parse_clean(path);
        icalcomponent *source = icalcomponent_get_first_component(root, ICAL_VTIMEZONE_COMPONENT);
        icaltimezone *zone = icaltimezone_new();
        if (!icaltimezone_set_component(zone, icalcomponent_clone(source))) fail("no zone in %s", path);
        struct icaltimetype from = icaltime_null_time(), to = icaltime_null_time();
        from.year = spans[i].first;
        to.year = spans[i].last;
        from.month = from.day = to.month = to.day = 1;
        total += sample_zone(spans[i].file, zone, as_utc(from), as_utc(to), samples, expected);
        icaltimezone_free(zone, 1);
        icalcomponent_free(root);
    }
    fclose(samples);
    fclose(expected);
    char *work = realpath(".", NULL);
    snprintf(command, sizeof(command),
             "cd '%s' && xsh reference/convert_times.xsh -- fixtures/zones '%s/samples.txt' > '%s/converted.txt'",
             project, work, work);
    free(work);
    if (system(command)) fail("the native conversion failed");
    char *sampled = read_file("samples.txt");
    char *left = read_file("expected.txt"), *right = read_file("converted.txt");
    size_t differences = 0, disputed = 0;
    char *a = left, *b = right, *s = sampled;
    while (*a && *b) {
        size_t m = strcspn(a, "\n"), n = strcspn(b, "\n"), k = strcspn(s, "\n");
        char zone[64], kind[8];
        long long seconds;
        if (sscanf(s, "%*s %63s %7s %lld", zone, kind, &seconds) != 3) fail("bad sample");
        if (!strcmp(zone, first_fold.zone) && !strcmp(kind, "local") && seconds >= first_fold.from &&
            seconds < first_fold.to) {
            if (atoll(a) - atoll(b) != first_fold.to - first_fold.from) fail("%.*s is not disputed", (int)k, s);
            ++disputed;
        } else if (m != n || memcmp(a, b, m)) {
            if (differences++ < 40) {
                fprintf(stderr, "%.*s: libical %.*s native %.*s\n", (int)k, s, (int)m, a, (int)n, b);
            }
        }
        a += m + 1;
        b += n + 1;
        s += k + 1;
    }
    if (*a || *b) fail("the native conversion stopped early");
    if (differences) fail("%zu of %zu converted times differ", differences, total);
    printf("libical matched %zu converted times in %zu VTIMEZONE definitions; %zu more differ as documented\n",
           total - disputed, sizeof(spans) / sizeof(spans[0]), disputed);
    if (!disputed) fail("no sample reached the disputed fold");
    free(sampled);
    free(left);
    free(right);
}
