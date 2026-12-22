/* Compare the native calendar modules with libical on the files in fixtures/.
 *
 * reference/read_calendars.xsh prints the fields it read from each file and writes two
 * copies: one that keeps every line and one whose VEVENTs were rebuilt from typed
 * values. This program prints the same fields from libical's own parse and
 * requires equal output, then requires libical to read both copies as it reads
 * the original. fixtures/invalid/verdicts.txt states what each side says about
 * every invalid or disputed file; both sides are checked against it. */
#include <ical.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static void fail(const char *format, ...) {
    va_list args;
    va_start(args, format);
    fprintf(stderr, "calendar comparison: ");
    vfprintf(stderr, format, args);
    fputc('\n', stderr);
    va_end(args);
    exit(1);
}

static struct icaltimetype utc_time(long long seconds) {
    return icaltime_from_timet_with_zone((icaltime_t)seconds, 0, icaltimezone_get_utc_timezone());
}

static char *read_file(const char *path) {
    FILE *file = fopen(path, "rb");
    if (!file) fail("cannot open %s", path);
    size_t used = 0, size = 1 << 16;
    char *data = malloc(size);
    for (;;) {
        if (!data) fail("out of memory");
        size_t got = fread(data + used, 1, size - used - 1, file);
        if (!got) break;
        used += got;
        if (size - used < 2) data = realloc(data, size *= 2);
    }
    fclose(file);
    data[used] = 0;
    return data;
}

static void print_civil(FILE *out, const char *label, struct icaltimetype time, const char *tzid) {
    fprintf(out, "%s ", label);
    if (icaltime_is_date(time)) {
        fprintf(out, "date");
    } else if (icaltime_is_utc(time)) {
        fprintf(out, "utc");
    } else if (tzid) {
        fprintf(out, "zoned[%s]", tzid);
    } else {
        fprintf(out, "floating");
    }
    fprintf(out, " %04d-%02d-%02d %02d:%02d:%02d\n", time.year, time.month, time.day, time.hour,
            time.minute, time.second);
}

static void print_time(FILE *out, const char *label, icalproperty *prop) {
    print_civil(out, label, icalvalue_get_datetime(icalproperty_get_value(prop)),
                icalproperty_get_parameter_as_string(prop, "TZID"));
}

/* Events whose end libical cannot place, because it keeps only the local time and
 * that time occurs twice when the clock goes back. */
static size_t repeated_ends;

static long long instant_of(struct icaltimetype time) {
    return (long long)icaltime_as_timet_with_zone(time, time.zone);
}

static void print_text(FILE *out, const char *label, const char *text) {
    fprintf(out, "%s ", label);
    for (; *text; ++text) {
        if (*text == '\n') {
            fputs("<LF>", out);
        } else {
            fputc(*text, out);
        }
    }
    fputc('\n', out);
}

static void print_property(FILE *out, icalproperty *prop) {
    const char *name = icalproperty_get_property_name(prop);
    fprintf(out, "property ");
    for (const char *c = name; *c; ++c) fputc(*c >= 'a' && *c <= 'z' ? *c - 32 : *c, out);
    fputc('\n', out);
    for (icalparameter *param = icalproperty_get_first_parameter(prop, ICAL_ANY_PARAMETER); param;
         param = icalproperty_get_next_parameter(prop, ICAL_ANY_PARAMETER)) {
        if (icalparameter_isa(param) == ICAL_VALUE_PARAMETER) continue;
        char *text = icalparameter_as_ical_string_r(param);
        int in_name = 1;
        fprintf(out, "parameter ");
        /* Quotes only delimit values, which cannot contain one. */
        for (char *c = text; *c; ++c) {
            if (*c == '=') in_name = 0;
            if (*c == '"') continue;
            fputc(in_name && *c >= 'a' && *c <= 'z' ? *c - 32 : *c, out);
        }
        fputc('\n', out);
        icalmemory_free_buffer(text);
    }
    switch (icalproperty_isa(prop)) {
    case ICAL_SUMMARY_PROPERTY:
    case ICAL_DESCRIPTION_PROPERTY:
    case ICAL_LOCATION_PROPERTY:
    case ICAL_COMMENT_PROPERTY:
        print_text(out, "text", icalvalue_get_text(icalproperty_get_value(prop)));
        break;
    case ICAL_UID_PROPERTY:
        print_text(out, "text", icalproperty_get_uid(prop));
        break;
    case ICAL_X_PROPERTY: {
        /* libical holds the decoded text of an X- property and writes it unescaped. */
        char *value = icalproperty_get_value_as_string_r(prop);
        print_text(out, "text", value);
        icalmemory_free_buffer(value);
        break;
    }
    case ICAL_DURATION_PROPERTY:
        break;
    default: {
        char *value = icalproperty_get_value_as_string_r(prop);
        fprintf(out, "value %s\n", value);
        icalmemory_free_buffer(value);
    }
    }
}

static void print_event(FILE *out, icalcomponent *event) {
    print_text(out, "uid", icalcomponent_get_uid(event));
    print_time(out, "stamp", icalcomponent_get_first_property(event, ICAL_DTSTAMP_PROPERTY));
    icalproperty *start = icalcomponent_get_first_property(event, ICAL_DTSTART_PROPERTY);
    icalproperty *end = icalcomponent_get_first_property(event, ICAL_DTEND_PROPERTY);
    icalproperty *duration = icalcomponent_get_first_property(event, ICAL_DURATION_PROPERTY);
    if (start) {
        print_time(out, "start", start);
    } else {
        fprintf(out, "start none\n");
    }
    if (end) {
        print_time(out, "end", end);
    } else if (duration) {
        struct icaldurationtype d = icalproperty_get_duration(duration);
        fprintf(out, "duration %s %u %u %u %u %u\n", d.is_neg ? "true" : "false", d.weeks, d.days,
                d.hours, d.minutes, d.seconds);
    } else {
        fprintf(out, "end none\n");
    }
    if (!start) {
        fprintf(out, "ends none\n");
        return;
    }
    struct icaltimetype first = icalcomponent_get_dtstart(event), last = icalcomponent_get_dtend(event);
    long long ends = last.zone ? instant_of(last) : 0;
    if (duration && last.zone && !icaltime_is_date(last)) {
        /* RFC 5545 section 3.3.6 makes hours, minutes and seconds exact, so the end is
         * that long after the instant the weeks and days lead to. */
        struct icaldurationtype d = icalproperty_get_duration(duration), whole = d;
        whole.hours = whole.minutes = whole.seconds = 0;
        long long exact = instant_of(icalduration_extend(first, whole)) + d.hours * 3600LL +
                          d.minutes * 60LL + d.seconds;
        if (d.hours || d.minutes || d.seconds) {
            /* libical also writes an end inside a gap as a time the zone skips. */
            icaltimezone *zone = (icaltimezone *)last.zone;
            last = icaltime_convert_to_zone(last, icaltimezone_get_utc_timezone());
            last = icaltime_convert_to_zone(last, zone);
        }
        if (exact != ends) {
            struct icaltimetype again = icaltime_convert_to_zone(utc_time(exact), (icaltimezone *)last.zone);
            if (icaltime_compare_date_only(again, last) || again.hour != last.hour || again.minute != last.minute)
                fail("libical ends %s at another local time", icalcomponent_get_uid(event));
            ends = exact;
            ++repeated_ends;
        }
    }
    print_civil(out, "ends", last, icalproperty_get_parameter_as_string(end ? end : start, "TZID"));
    if (first.zone && !icaltime_is_date(first)) {
        fprintf(out, "instants %lld %lld\n", instant_of(first), ends);
    } else {
        fprintf(out, "instants none\n");
    }
}

static void print_component(FILE *out, icalcomponent *component, int depth) {
    fprintf(out, "component %d %s\n", depth, icalcomponent_get_component_name(component));
    for (icalproperty *prop = icalcomponent_get_first_property(component, ICAL_ANY_PROPERTY); prop;
         prop = icalcomponent_get_next_property(component, ICAL_ANY_PROPERTY)) {
        print_property(out, prop);
    }
    if (icalcomponent_isa(component) == ICAL_VEVENT_COMPONENT) print_event(out, component);
    /* libical moves each VTIMEZONE it reads to the front, which reverses them. The
     * fixtures keep theirs first, so reading them backwards restores file order. */
    icalcomponent *zones[16], *child;
    size_t count = 0;
    child = icalcomponent_get_first_component(component, ICAL_VTIMEZONE_COMPONENT);
    for (; child; child = icalcomponent_get_next_component(component, ICAL_VTIMEZONE_COMPONENT)) {
        if (count == 16) fail("too many zones in one calendar");
        zones[count++] = child;
    }
    while (count) print_component(out, zones[--count], depth + 1);
    child = icalcomponent_get_first_component(component, ICAL_ANY_COMPONENT);
    for (; child; child = icalcomponent_get_next_component(component, ICAL_ANY_COMPONENT)) {
        if (icalcomponent_isa(child) != ICAL_VTIMEZONE_COMPONENT) print_component(out, child, depth + 1);
    }
}

/* icalrestriction_check reports "VLOCATION" for every VALARM without PROXIMITY, even
 * when it holds no VLOCATION, so that one message is not counted. */
static size_t count_problems(icalcomponent *component) {
    size_t count = 0;
    for (icalproperty *prop = icalcomponent_get_first_property(component, ICAL_XLICERROR_PROPERTY);
         prop; prop = icalcomponent_get_next_property(component, ICAL_XLICERROR_PROPERTY)) {
        count += !strstr(icalproperty_get_xlicerror(prop), "restrictions for VLOCATION");
    }
    for (icalcomponent *child = icalcomponent_get_first_component(component, ICAL_ANY_COMPONENT);
         child; child = icalcomponent_get_next_component(component, ICAL_ANY_COMPONENT)) {
        count += count_problems(child);
    }
    return count;
}

/* What libical says about a file: no calendar at all, a calendar with recorded
 * parse errors or broken RFC 5545/5546 restrictions, or a clean calendar. */
static const char *verdict(const char *path) {
    char *text = read_file(path);
    icalcomponent *root = icalparser_parse_string(text);
    free(text);
    const char *result = "accepted";
    if (!root || icalcomponent_isa(root) != ICAL_VCALENDAR_COMPONENT) {
        result = "rejected";
    } else {
        icalrestriction_check(root);
        if (count_problems(root)) result = "flagged";
    }
    if (root) icalcomponent_free(root);
    return result;
}

static icalcomponent *parse_clean(const char *path) {
    if (strcmp(verdict(path), "accepted")) fail("libical does not accept %s", path);
    char *text = read_file(path);
    icalcomponent *root = icalparser_parse_string(text);
    free(text);
    return root;
}

static int by_text(const void *left, const void *right) {
    return strcmp(*(char *const *)left, *(char *const *)right);
}

/* Print what libical reads, with each component's properties sorted because the
 * rebuilt copy writes the typed properties first. */
static void print_sorted(FILE *out, icalcomponent *component) {
    char *lines[256];
    size_t count = 0;
    for (icalproperty *prop = icalcomponent_get_first_property(component, ICAL_ANY_PROPERTY); prop;
         prop = icalcomponent_get_next_property(component, ICAL_ANY_PROPERTY)) {
        if (count == 256) fail("too many properties in one component");
        lines[count++] = icalproperty_as_ical_string_r(prop);
    }
    qsort(lines, count, sizeof(lines[0]), by_text);
    fprintf(out, "%s\n", icalcomponent_get_component_name(component));
    for (size_t i = 0; i < count; ++i) {
        fputs(lines[i], out);
        icalmemory_free_buffer(lines[i]);
    }
    for (icalcomponent *child = icalcomponent_get_first_component(component, ICAL_ANY_COMPONENT);
         child; child = icalcomponent_get_next_component(component, ICAL_ANY_COMPONENT)) {
        print_sorted(out, child);
    }
    fprintf(out, "end\n");
}

static char *sorted_text(icalcomponent *component) {
    char *text = NULL;
    size_t size = 0;
    FILE *out = open_memstream(&text, &size);
    print_sorted(out, component);
    fclose(out);
    return text;
}

static void compare_text(const char *what, const char *expected, const char *actual) {
    size_t line = 1, start = 0;
    for (size_t i = 0;; ++i) {
        if (expected[i] != actual[i]) {
            fail("%s differs at line %zu\n  libical: %.*s\n  native:  %.*s", what, line,
                 (int)strcspn(expected + start, "\n"), expected + start,
                 (int)strcspn(actual + start, "\n"), actual + start);
        }
        if (!expected[i]) return;
        if (expected[i] == '\n') {
            ++line;
            start = i + 1;
        }
    }
}

static char *run_native(const char *project, const char *group) {
    char command[4096], *work = realpath(".", NULL);
    int length = snprintf(command, sizeof(command),
                          "cd '%s' && xsh reference/read_calendars.xsh -- '%s/%s' fixtures/%s/*.ics > '%s/%s.txt'",
                          project, work, group, group, work, group);
    if (length < 0 || (size_t)length >= sizeof(command)) fail("paths are too long");
    if (mkdir(group, 0777) || system(command)) fail("the native reader failed on %s", group);
    free(work);
    char output[64];
    snprintf(output, sizeof(output), "%s.txt", group);
    return read_file(output);
}

/* Check both sides against the recorded verdicts. */
static void compare_invalid(const char *project) {
    char path[4096];
    char *native = run_native(project, "invalid");
    size_t files = 0, rows = 0, accepted = 0;
    for (char *at = strstr(native, "file "); at; at = strstr(at + 1, "\nfile ")) ++files;
    snprintf(path, sizeof(path), "%s/fixtures/invalid/verdicts.txt", project);
    char *table = read_file(path);
    char *position = NULL;
    for (char *line = strtok_r(table, "\n", &position); line; line = strtok_r(NULL, "\n", &position)) {
        if (*line == '#') continue;
        char name[64], error[64], reference[16], expected[256];
        if (sscanf(line, "%63s %63s %15s", name, error, reference) != 3) fail("bad row: %s", line);
        snprintf(expected, sizeof(expected), "file %s.ics\nerror %s\n", name, error);
        if (!strstr(native, expected)) fail("the native verdict on %s is not %s", name, error);
        snprintf(path, sizeof(path), "%s/fixtures/invalid/%s.ics", project, name);
        if (strcmp(verdict(path), reference)) {
            fail("libical says %s to %s, not %s", verdict(path), name, reference);
        }
        accepted += !strcmp(reference, "accepted");
        ++rows;
    }
    if (rows != files) fail("%zu rows for %zu invalid files", rows, files);
    printf("%zu invalid calendars refused; libical refuses or flags %zu and accepts %zu\n", rows,
           rows - accepted, accepted);
    free(table);
    free(native);
}

/* Files libical flags and this library keeps, because it does not read the property. */
static void compare_unchecked(const char *project) {
    char path[4096];
    size_t files = 0;
    char *native = run_native(project, "unchecked");
    if (strstr(native, "\nerror ")) fail("the native reader refuses an unchecked file");
    for (char *line = strtok(native, "\n"); line; line = strtok(NULL, "\n")) {
        if (strncmp(line, "file ", 5)) continue;
        snprintf(path, sizeof(path), "%s/fixtures/unchecked/%s", project, line + 5);
        if (strcmp(verdict(path), "flagged")) fail("libical does not flag %s", path);
        ++files;
    }
    if (!files) fail("no unchecked files");
    free(native);
    printf("libical flags %zu calendars that the native modules keep unchecked\n", files);
}

static void compare_calendars(const char *project) {
    /* By default libical replaces unregistered names with an error and loses them. */
    ical_set_unknown_token_handling_setting(ICAL_ASSUME_IANA_TOKEN);
    char path[4096];
    char *native = run_native(project, "valid");
    char *expected = NULL;
    size_t size = 0, files = 0, fields = 0;
    FILE *out = open_memstream(&expected, &size);
    char *names = strdup(native);
    for (char *line = strtok(names, "\n"); line; line = strtok(NULL, "\n")) {
        if (strncmp(line, "file ", 5)) continue;
        const char *name = line + 5;
        ++files;
        snprintf(path, sizeof(path), "%s/fixtures/valid/%s", project, name);
        icalcomponent *original = parse_clean(path);
        fprintf(out, "file %s\n", name);
        print_component(out, original, 0);

        snprintf(path, sizeof(path), "valid/%s", name);
        icalcomponent *copy = parse_clean(path);
        char *before = icalcomponent_as_ical_string_r(original);
        char *after = icalcomponent_as_ical_string_r(copy);
        compare_text(path, before, after);
        icalmemory_free_buffer(before);
        icalmemory_free_buffer(after);

        snprintf(path, sizeof(path), "valid/typed-%s", name);
        icalcomponent *typed = parse_clean(path);
        before = sorted_text(original);
        after = sorted_text(typed);
        compare_text(path, before, after);
        free(before);
        free(after);
        icalcomponent_free(original);
        icalcomponent_free(copy);
        icalcomponent_free(typed);
    }
    fclose(out);
    free(names);
    compare_text("the parsed fields", expected, native);
    for (char *c = native; *c; ++c) fields += *c == '\n';
    if (!files) fail("no valid files");
    free(native);
    free(expected);
    printf("libical matched %zu calendars in %zu parsed fields and both emitted copies; "
           "%zu more ends differ as documented\n",
           files, fields - files - repeated_ends, repeated_ends);
    compare_invalid(project);
    compare_unchecked(project);
}
