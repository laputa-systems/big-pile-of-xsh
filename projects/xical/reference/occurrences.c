/* Compare occurrences.expand with libical over a generated grid of events.
 *
 * libical supplies every value: the local times of a rule, their instants, EXDATE
 * matches, RDATE values and the ends. This program only combines them, because
 * libical differs from RFC 5545 in the first three ways and has no notion of the last:
 *
 * - Section 3.3.10 ignores an instance whose local time a zone skips and does not
 *   count it. libical keeps it, one hour later. The rule is therefore iterated
 *   without COUNT, skipped times are dropped, and the rest are counted here.
 * - The time part of a DURATION is added to an instant, not to a local time that
 *   may occur twice (see zones.c).
 * - icalcomponent_foreach_recurrence reads an RDATE with a TZID as if it were UTC,
 *   and ends one without a length at the epoch. The property itself is read right.
 * - A RECURRENCE-ID event replaces the instance it names.
 *
 * The local time of an occurrence is the one libical gives in the zone of DTSTART.
 *
 * icalcomponent_foreach_recurrence is called for each event as well. It must agree
 * unless the event has one of the first three causes. Each is counted. */

struct occurrence {
    long long start, end, wall;
    int order;
    size_t place; /* Where the list held it, so that sorting keeps equal starts in order. */
    const char *name;
};

struct occurrences {
    struct occurrence *items;
    size_t used, size;
};

static struct {
    size_t cases, events, occurrences, skipped, late_ends, misplaced, agreed, dropped, overridden, cancelled;
    size_t excluded, added, listed, moved, elsewhere;
} tally;

static void add_occurrence(struct occurrences *list, long long start, long long end, long long wall, int order,
                           const char *name) {
    if (list->used == list->size) {
        list->size = list->size ? list->size * 2 : 256;
        list->items = realloc(list->items, list->size * sizeof(*list->items));
        if (!list->items) fail("out of memory");
    }
    list->items[list->used] = (struct occurrence){start, end, wall, order, list->used, name};
    ++list->used;
}

static int by_start(const void *left, const void *right) {
    const struct occurrence *a = left, *b = right;
    if (a->start != b->start) return a->start < b->start ? -1 : 1;
    if (a->order != b->order) return a->order - b->order;
    return a->place < b->place ? -1 : a->place > b->place;
}

static int in_window(long long start, long long end, long long from, long long to) {
    return start < to && (end > from || (start == end && start >= from));
}

/* A local time that no instant has, because the zone's clock skips it. */
static int is_skipped(struct icaltimetype time) {
    if (!time.zone || icaltime_is_utc(time) || time.is_date) return 0;
    struct icaltimetype back = icaltime_convert_to_zone(utc_time(instant_of(time)), (icaltimezone *)time.zone);
    return back.hour != time.hour || back.minute != time.minute || back.day != time.day;
}

/* Whether two zoned or UTC times are written in different zones. */
static int other_zone(struct icaltimetype left, struct icaltimetype right) {
    const char *a = icaltime_get_tzid(left), *b = icaltime_get_tzid(right);
    return strcmp(a ? a : "", b ? b : "") != 0;
}

/* The local time of an occurrence in the zone of DTSTART, counted as if it were UTC. */
static long long wall_of(struct icaltimetype time, struct icaltimetype start) {
    if (!other_zone(time, start)) return as_utc(time);
    ++tally.moved;
    return as_utc(icaltime_convert_to_zone(time, (icaltimezone *)start.zone));
}

/* The end of an occurrence: days on the local date, then elapsed seconds. */
static long long end_of(struct icaltimetype start, struct icaldurationtype length) {
    struct icaldurationtype days = length;
    days.hours = days.minutes = days.seconds = 0;
    struct icaltimetype moved = days.days || days.weeks ? icalduration_extend(start, days) : start;
    return instant_of(moved) + length.hours * 3600LL + length.minutes * 60LL + length.seconds;
}

static void collect_raw(icalcomponent *event, const struct icaltime_span *span, void *data) {
    (void)event;
    add_occurrence(data, (long long)span->start, (long long)span->end, 0, 0, "");
}

/* One event's recurrence set inside the window, before overrides. */
static void event_set(icalcomponent *event, long long from, long long to, int order,
                      struct occurrences *out) {
    const char *name = icalcomponent_get_summary(event);
    struct icaltimetype start = icalcomponent_get_dtstart(event);
    struct icaldurationtype length = icalcomponent_get_duration(event);
    struct occurrences own = {0}, raw = {0};
    size_t skipped = 0;
    icalproperty *rule = icalcomponent_get_first_property(event, ICAL_RRULE_PROPERTY);
    if (rule) {
        struct icalrecurrencetype *recur = icalrecurrencetype_clone(icalproperty_get_rrule(rule));
        int count = recur->count, seen = 0;
        recur->count = 0;
        icalrecur_iterator *iterator = icalrecur_iterator_new(recur, start);
        if (!iterator) fail("%s: libical refused the rule", name);
        for (;;) {
            struct icaltimetype time = icalrecur_iterator_next(iterator);
            if (icaltime_is_null_time(time)) break;
            long long at = instant_of(time);
            if (at >= to) break;
            if (is_skipped(time)) {
                ++skipped;
                continue;
            }
            if (count && ++seen > count) break;
            if (icalproperty_recurrence_is_excluded(event, &start, &time)) {
                ++tally.excluded;
                continue;
            }
            add_occurrence(&own, at, end_of(time, length), wall_of(time, start), order, name);
        }
        icalrecur_iterator_free(iterator);
        icalrecurrencetype_unref(recur);
    } else if (!icalproperty_recurrence_is_excluded(event, &start, &start)) {
        add_occurrence(&own, instant_of(start), end_of(start, length), as_utc(start), order, name);
    }
    size_t dates = 0;
    int zoned = 0;
    struct icaltimetype listed[64];
    for (icalproperty *date = icalcomponent_get_first_property(event, ICAL_RDATE_PROPERTY); date;
         date = icalcomponent_get_next_property(event, ICAL_RDATE_PROPERTY)) {
        if (dates == 64) fail("too many RDATE values");
        /* The parser makes one property of each value in a list. */
        listed[dates] = icalproperty_get_datetime_with_component(date, event);
        if (icaltime_is_null_time(listed[dates])) fail("%s: libical cannot read an RDATE", name);
        zoned |= listed[dates].zone && !icaltime_is_utc(listed[dates]);
        ++dates;
    }
    for (size_t i = 0; i < dates; ++i) {
        if (icalproperty_recurrence_is_excluded(event, &start, &listed[i])) continue;
        add_occurrence(&own, instant_of(listed[i]), end_of(listed[i], length), wall_of(listed[i], start), order, name);
        ++tally.added;
    }
    for (icalproperty *date = icalcomponent_get_first_property(event, ICAL_EXDATE_PROPERTY); date;
         date = icalcomponent_get_next_property(event, ICAL_EXDATE_PROPERTY)) {
        struct icaltimetype value = icalproperty_get_datetime_with_component(date, event);
        if (icaltime_is_null_time(value)) fail("%s: libical cannot read an EXDATE", name);
        tally.elsewhere += other_zone(value, start);
    }
    qsort(own.items, own.used, sizeof(*own.items), by_start);
    size_t kept = 0;
    for (size_t i = 0; i < own.used; ++i) {
        if (kept && own.items[kept - 1].start == own.items[i].start) continue;
        if (in_window(own.items[i].start, own.items[i].end, from, to)) own.items[kept++] = own.items[i];
    }
    own.used = kept;

    /* libical leaves out an event without a length at the start of its window. */
    icalcomponent_foreach_recurrence(event, utc_time(from - 1), utc_time(to), collect_raw, &raw);
    qsort(raw.items, raw.used, sizeof(*raw.items), by_start);
    kept = 0;
    for (size_t i = 0; i < raw.used; ++i) {
        if (kept && raw.items[kept - 1].start == raw.items[i].start) continue;
        if (in_window(raw.items[i].start, raw.items[i].end, from, to)) raw.items[kept++] = raw.items[i];
    }
    raw.used = kept;
    size_t starts = 0, ends = 0;
    for (size_t i = 0; i < own.used && i < raw.used; ++i) {
        starts += own.items[i].start != raw.items[i].start;
        ends += own.items[i].start == raw.items[i].start && own.items[i].end != raw.items[i].end;
    }
    starts += own.used != raw.used;
    /* A listed date that libical places as if its TZID were UTC, or ends in 1970. */
    int misplaced = dates && (zoned || icaldurationtype_is_null_duration(length));
    if (skipped) {
        ++tally.skipped;
    } else if (misplaced && (starts || ends)) {
        ++tally.misplaced;
    } else if (starts) {
        fail("%s: icalcomponent_foreach_recurrence gives %zu starts, its iterator %zu", name, raw.used, own.used);
    } else if (ends) {
        ++tally.late_ends;
    } else {
        ++tally.agreed;
    }
    for (size_t i = 0; i < own.used; ++i) {
        add_occurrence(out, own.items[i].start, own.items[i].end, own.items[i].wall, order, name);
    }
    free(own.items);
    free(raw.items);
}

static int same_uid(icalcomponent *left, icalcomponent *right) {
    return !strcmp(icalcomponent_get_uid(left), icalcomponent_get_uid(right));
}

static void expected_occurrences(icalcomponent *root, const char *line, long long from, long long to, FILE *out) {
    struct occurrences all = {0};
    icalcomponent *events[4096];
    size_t count = 0;
    for (icalcomponent *event = icalcomponent_get_first_component(root, ICAL_VEVENT_COMPONENT); event;
         event = icalcomponent_get_next_component(root, ICAL_VEVENT_COMPONENT)) {
        events[count++] = event;
    }
    for (size_t i = 0; i < count; ++i) {
        size_t before = all.used;
        event_set(events[i], from, to, (int)i, &all);
        ++tally.events;
        if (icalcomponent_get_status(events[i]) == ICAL_STATUS_CANCELLED) {
            tally.cancelled += all.used - before;
            all.used = before;
            continue;
        }
        if (icalcomponent_get_first_property(events[i], ICAL_RECURRENCEID_PROPERTY)) continue;
        /* Overrides directly follow the event they change. */
        for (size_t j = i + 1; j < count && same_uid(events[i], events[j]); ++j) {
            icalproperty *id = icalcomponent_get_first_property(events[j], ICAL_RECURRENCEID_PROPERTY);
            long long at = instant_of(icalproperty_get_datetime_with_component(id, events[j]));
            size_t kept = before;
            for (size_t k = before; k < all.used; ++k) {
                if (all.items[k].start != at) all.items[kept++] = all.items[k];
            }
            tally.overridden += all.used - kept;
            all.used = kept;
        }
    }
    qsort(all.items, all.used, sizeof(*all.items), by_start);
    fprintf(out, "%s\n", line);
    for (size_t i = 0; i < all.used; ++i) {
        fprintf(out, "%s %lld %lld %lld\n", all.items[i].name, all.items[i].start, all.items[i].end, all.items[i].wall);
    }
    tally.occurrences += all.used;
    ++tally.cases;
    free(all.items);
}

static const char zone_text[] =
    "BEGIN:VTIMEZONE\r\nTZID:XICAL/North\r\n"
    "BEGIN:DAYLIGHT\r\nTZOFFSETFROM:-0500\r\nTZOFFSETTO:-0400\r\nDTSTART:19700308T020000\r\n"
    "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU\r\nEND:DAYLIGHT\r\n"
    "BEGIN:STANDARD\r\nTZOFFSETFROM:-0400\r\nTZOFFSETTO:-0500\r\nDTSTART:19701101T020000\r\n"
    "RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n"
    "BEGIN:VTIMEZONE\r\nTZID:XICAL/South\r\n"
    "BEGIN:DAYLIGHT\r\nTZOFFSETFROM:+1030\r\nTZOFFSETTO:+1100\r\nDTSTART:19701004T020000\r\n"
    "RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=1SU\r\nEND:DAYLIGHT\r\n"
    "BEGIN:STANDARD\r\nTZOFFSETFROM:+1100\r\nTZOFFSETTO:+1030\r\nDTSTART:19710404T020000\r\n"
    "RRULE:FREQ=YEARLY;BYMONTH=4;BYDAY=1SU\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n";

static const char *const grid_rules[] = {
    "FREQ=DAILY", "FREQ=DAILY;INTERVAL=2", "FREQ=DAILY;INTERVAL=10", "FREQ=DAILY;INTERVAL=97",
    "FREQ=DAILY;BYMONTH=1,3", "FREQ=DAILY;BYDAY=MO,WE,FR", "FREQ=DAILY;INTERVAL=2;BYDAY=SU",
    "FREQ=DAILY;BYMONTHDAY=1,15,-1", "FREQ=DAILY;BYMONTHDAY=31,29", "FREQ=DAILY;BYDAY=FR;BYMONTHDAY=13",
    "FREQ=DAILY;BYDAY=TU,TH;BYSETPOS=1", "FREQ=DAILY;BYMONTH=2;BYMONTHDAY=29",
    "FREQ=DAILY;INTERVAL=3;BYMONTH=11;BYDAY=SA,SU",
    "FREQ=WEEKLY", "FREQ=WEEKLY;INTERVAL=2", "FREQ=WEEKLY;INTERVAL=3;WKST=SU", "FREQ=WEEKLY;BYDAY=SU",
    "FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=MO", "FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=SU",
    "FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU,WE;WKST=WE", "FREQ=WEEKLY;BYMONTH=3,11;BYDAY=SU,SA",
    "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", "FREQ=WEEKLY;INTERVAL=2;BYDAY=SA,SU,MO;BYSETPOS=2,-1;WKST=SU",
    "FREQ=WEEKLY;BYMONTH=12,1;BYDAY=MO,WE,SU;BYSETPOS=1", "FREQ=WEEKLY;BYMONTH=2",
    "FREQ=MONTHLY", "FREQ=MONTHLY;INTERVAL=2", "FREQ=MONTHLY;INTERVAL=5", "FREQ=MONTHLY;INTERVAL=12",
    "FREQ=MONTHLY;BYMONTHDAY=31", "FREQ=MONTHLY;BYMONTHDAY=30", "FREQ=MONTHLY;BYMONTHDAY=29",
    "FREQ=MONTHLY;BYMONTHDAY=-1", "FREQ=MONTHLY;BYMONTHDAY=-31", "FREQ=MONTHLY;BYMONTHDAY=-29,29",
    "FREQ=MONTHLY;BYMONTHDAY=1,15,-1", "FREQ=MONTHLY;BYMONTHDAY=31,-1", "FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=10,31,-5",
    "FREQ=MONTHLY;BYDAY=2SU", "FREQ=MONTHLY;BYDAY=1SU", "FREQ=MONTHLY;BYDAY=-1SU", "FREQ=MONTHLY;BYDAY=5FR",
    "FREQ=MONTHLY;BYDAY=-5FR", "FREQ=MONTHLY;BYDAY=MO", "FREQ=MONTHLY;BYDAY=MO,2TU,-1TU",
    "FREQ=MONTHLY;BYDAY=1MO,-4MO,-5MO", "FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13",
    "FREQ=MONTHLY;BYDAY=SU;BYMONTHDAY=8,9,10,11,12,13,14", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
    "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1,-1", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=23,-22",
    "FREQ=MONTHLY;BYDAY=SA,SU;BYSETPOS=3,-2", "FREQ=MONTHLY;BYMONTHDAY=1,10,20,30;BYSETPOS=2,-1",
    "FREQ=MONTHLY;BYMONTHDAY=31,30,29;BYSETPOS=1", "FREQ=MONTHLY;BYMONTH=1,3,11", "FREQ=MONTHLY;BYMONTH=2;BYMONTHDAY=29",
    "FREQ=MONTHLY;BYMONTH=2;BYDAY=5TH", "FREQ=MONTHLY;INTERVAL=2;BYMONTH=3,10;BYDAY=2SU,1SU",
    "FREQ=MONTHLY;BYMONTH=2,4;BYMONTHDAY=30,31",
    "FREQ=YEARLY", "FREQ=YEARLY;INTERVAL=2", "FREQ=YEARLY;INTERVAL=3", "FREQ=YEARLY;INTERVAL=4",
    "FREQ=YEARLY;BYMONTH=3", "FREQ=YEARLY;BYMONTH=6,2", "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29",
    "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29,-1", "FREQ=YEARLY;BYMONTH=3;BYDAY=2SU", "FREQ=YEARLY;BYMONTH=11;BYDAY=1SU",
    "FREQ=YEARLY;BYMONTH=10,3;BYDAY=-1SU,1SU", "FREQ=YEARLY;BYDAY=1MO,-1FR", "FREQ=YEARLY;BYDAY=20MO",
    "FREQ=YEARLY;BYDAY=53TH", "FREQ=YEARLY;BYDAY=-53WE", "FREQ=YEARLY;BYDAY=SU", "FREQ=YEARLY;INTERVAL=2;BYDAY=MO,10TU,-10TU",
    "FREQ=YEARLY;BYDAY=MO;BYSETPOS=1,10,-1", "FREQ=YEARLY;INTERVAL=4;BYMONTH=11;BYDAY=TU;BYMONTHDAY=2,3,4,5,6,7,8",
    "FREQ=YEARLY;BYMONTH=1,9;BYDAY=FR;BYMONTHDAY=13", "FREQ=YEARLY;BYMONTH=1,2,3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
    "FREQ=YEARLY;BYMONTH=12,1;BYMONTHDAY=31,1;BYSETPOS=-1,2", "FREQ=YEARLY;BYMONTH=4,6;BYMONTHDAY=31",
    "FREQ=YEARLY;BYMONTH=2;BYDAY=5SA", "FREQ=YEARLY;BYDAY=SA,SU;BYSETPOS=-104,104",
};
#define GRID_RULES (sizeof(grid_rules) / sizeof(grid_rules[0]))

/* How a start is written: DATE, floating, UTC, or in one of the zones at a time that
 * its clock skips once a year or that occurs twice. */
struct form {
    const char *parameter, *suffix, *zone;
    int hour, minute;
};
static const struct form forms[] = {
    {";TZID=XICAL/North", "", "XICAL/North", 2, 30}, {";TZID=XICAL/North", "", "XICAL/North", 1, 30},
    {";TZID=XICAL/South", "", "XICAL/South", 2, 15}, {"", "Z", "UTC", 23, 59},
    {";VALUE=DATE", "", NULL, 0, 0},                 {"", "", NULL, 8, 0},
};
#define FORMS (sizeof(forms) / sizeof(forms[0]))

static struct icaltimetype in_form(const struct form *form, icalcomponent *zones, int year, int month, int day) {
    struct icaltimetype time = icaltime_null_time();
    time.year = year;
    time.month = month;
    time.day = day;
    time.is_date = form->parameter[1] == 'V';
    time.hour = form->hour;
    time.minute = form->minute;
    if (!form->zone) return time;
    time.zone = *form->suffix ? icaltimezone_get_utc_timezone() : icalcomponent_get_timezone(zones, form->zone);
    if (!time.zone) fail("no zone %s", form->zone);
    return time;
}

static void time_text(FILE *out, const char *name, const struct form *form, struct icaltimetype time) {
    fprintf(out, "%s%s:%s%s\r\n", name, form->parameter, icaltime_as_ical_string(time),
            *form->suffix && !strchr(icaltime_as_ical_string(time), 'Z') ? "Z" : "");
}

/* The first times of a rule from a date on that its zone has. */
static size_t rule_times(const char *text, struct icaltimetype from, struct icaltimetype *times, size_t most) {
    struct icalrecurrencetype *rule = icalrecurrencetype_new_from_string(text);
    if (!rule) fail("libical refused %s", text);
    icalrecur_iterator *iterator = icalrecur_iterator_new(rule, from);
    size_t found = 0;
    while (iterator && found < most) {
        struct icaltimetype time = icalrecur_iterator_next(iterator);
        if (icaltime_is_null_time(time)) break;
        if (!is_skipped(time)) times[found++] = time;
    }
    if (iterator) icalrecur_iterator_free(iterator);
    icalrecurrencetype_unref(rule);
    icalerror_clear_errno();
    return found;
}

static size_t event_number;

static void begin_event(FILE *out, const char *uid) {
    fprintf(out, "BEGIN:VEVENT\r\nUID:%s\r\nDTSTAMP:20240101T000000Z\r\nSUMMARY:e%zu\r\n", uid, event_number++);
}

/* Give an event a DTEND, a DURATION or neither. */
static void write_length(FILE *out, const struct form *form, struct icaltimetype start, size_t pick) {
    int shape = (int)(pick % 5);
    if (start.is_date) {
        struct icaltimetype end = start;
        icaltime_adjust(&end, shape, 0, 0, 0);
        if (shape == 1 || shape == 2) time_text(out, "DTEND", form, end);
        if (shape == 3) fprintf(out, "DURATION:P1W\r\n");
        if (shape == 4) fprintf(out, "DURATION:P2D\r\n");
    } else {
        struct icaltimetype end = start;
        icaltime_adjust(&end, 1, 1, 0, 0);
        if (shape == 1) time_text(out, "DTEND", form, end);
        if (shape == 2) fprintf(out, "DURATION:PT30M\r\n");
        if (shape == 3) fprintf(out, "DURATION:P1DT1H30M\r\n");
        if (shape == 4) fprintf(out, "DURATION:P1D\r\n");
    }
}

/* Write one event of the grid, or return 0 when the rule has no instance to start at. */
static int write_event(FILE *out, icalcomponent *zones, const char *rule, const struct form *form,
                       struct icaltimetype from, int ending, size_t pick) {
    struct icaltimetype times[64];
    char text[512], uid[32];
    /* 2:30 on the second Sunday in March never exists in XICAL/North, and libical
     * stops following its rules after some centuries. */
    if (!rule_times(rule, from, times, 1) || times[0].year > 2105) {
        ++tally.dropped;
        return 0;
    }
    struct icaltimetype start = times[0];
    size_t known = rule_times(rule, start, times, 64);
    if (!known || icaltime_compare(times[0], start)) fail("%s does not start at its own instance", rule);
    int length = snprintf(text, sizeof(text), "%s", rule);
    size_t last = pick * 7 % known;
    if (ending == 1) {
        snprintf(text + length, sizeof(text) - length, ";COUNT=%zu", pick % 60 + 1);
    } else if (ending == 2) {
        /* UNTIL on an instance, or just before it. */
        struct icaltimetype limit = times[last];
        if (form->zone && !*form->suffix) limit = utc_time(instant_of(limit));
        if (last && pick % 2) icaltime_adjust(&limit, limit.is_date ? -1 : 0, 0, 0, limit.is_date ? 0 : -1);
        snprintf(text + length, sizeof(text) - length, ";UNTIL=%s", icaltime_as_ical_string(limit));
    }
    snprintf(uid, sizeof(uid), "u%zu", event_number);
    begin_event(out, uid);
    time_text(out, "DTSTART", form, start);
    write_length(out, form, start, pick);
    fprintf(out, "RRULE:%s\r\n", text);
    if (pick % 3 == 0) {
        for (size_t i = pick % 4; i < known && i < 24 && times[i].year < 2100; i += 5) time_text(out, "EXDATE", form, times[i]);
    }
    if (pick % 4 == 1) {
        /* One value on an instance, and one on a date the clock changes. */
        struct icaltimetype extra = times[known > 8 ? 4 : known / 2];
        if (extra.year < 2100) time_text(out, "RDATE", form, extra);
        extra.year = 2024;
        extra.month = pick % 8 == 1 ? 3 : 10;
        extra.day = pick % 8 == 1 ? 10 : 6;
        time_text(out, "RDATE", form, extra);
    }
    fprintf(out, "END:VEVENT\r\n");
    if (pick % 5 == 2) {
        for (size_t i = pick % 3; i < known && i < 12 && times[i].year < 2100; i += 4) {
            struct icaltimetype moved = times[i];
            icaltime_adjust(&moved, i % 2 ? 2 : -1, 0, 0, 0);
            begin_event(out, uid);
            time_text(out, "RECURRENCE-ID", form, times[i]);
            time_text(out, "DTSTART", form, moved);
            if (i % 3 == 1) fprintf(out, "STATUS:CANCELLED\r\n");
            fprintf(out, "END:VEVENT\r\n");
        }
    }
    return 1;
}

/* Several values in one property. */
static void time_list(FILE *out, const char *name, const struct form *form, const struct icaltimetype *times,
                      size_t count) {
    fprintf(out, "%s%s:", name, form->parameter);
    for (size_t i = 0; i < count; ++i) {
        const char *text = icaltime_as_ical_string(times[i]);
        fprintf(out, "%s%s%s", i ? "," : "", text, *form->suffix && !strchr(text, 'Z') ? "Z" : "");
    }
    fprintf(out, "\r\n");
    tally.listed += count;
}

/* Write an event whose RDATE and EXDATE hold lists, in another zone where DTSTART has one. */
static int write_lists(FILE *out, icalcomponent *zones, const char *rule, const struct form *form,
                       struct icaltimetype from, size_t pick) {
    static const struct form elsewhere[] = {
        {";TZID=XICAL/North", "", "XICAL/North", 2, 30},
        {";TZID=XICAL/South", "", "XICAL/South", 2, 45},
        {"", "Z", "UTC", 14, 0},
    };
    /* A skipped and a repeated time in each of the zones above, and two plain ones. */
    static const int changes[][2][2] = {{{3, 10}, {11, 3}}, {{10, 6}, {4, 7}}, {{3, 9}, {11, 2}}};
    struct icaltimetype times[64], values[4];
    char uid[32];
    if (!rule_times(rule, from, times, 1) || times[0].year > 2105) {
        ++tally.dropped;
        return 0;
    }
    struct icaltimetype start = times[0];
    size_t known = rule_times(rule, start, times, 64), other = pick % 3, used = 0;
    const struct form *target = form;
    if (form->zone) {
        if (!strcmp(elsewhere[other].zone, form->zone)) other = (other + 1) % 3;
        target = &elsewhere[other];
    }
    struct icaltimetype model = in_form(target, zones, 2024, 1, 1);
    snprintf(uid, sizeof(uid), "u%zu", event_number);
    begin_event(out, uid);
    time_text(out, "DTSTART", form, start);
    write_length(out, form, start, pick);
    fprintf(out, "RRULE:%s", rule);
    if (pick % 4 == 3) fprintf(out, ";COUNT=%zu", pick % 60 + 1);
    fprintf(out, "\r\n");
    if (pick % 7) {
        /* Instances of the rule, each at the same instant in the other zone. */
        for (size_t i = pick % 3; i < known && used < 3 && times[i].year < 2100; i += 2) {
            values[used++] = form->zone ? icaltime_convert_to_zone(times[i], (icaltimezone *)model.zone) : times[i];
        }
        if (used) time_list(out, "EXDATE", target, values, used);
    }
    /* A time on a clock change, one that another EXDATE or instance may name, and a repeat. */
    used = 0;
    for (size_t i = 0; i < 2; ++i) {
        values[used] = model;
        values[used].month = changes[other][(i + pick) % 2][0];
        values[used++].day = changes[other][(i + pick) % 2][1];
    }
    if (known > 3 && times[3].year < 2100) {
        values[used++] = form->zone ? icaltime_convert_to_zone(times[3], (icaltimezone *)model.zone) : times[3];
    }
    values[used] = values[0];
    ++used;
    time_list(out, "RDATE", target, values, used);
    fprintf(out, "END:VEVENT\r\n");
    return 1;
}

/* Events for questions RFC 5545 leaves open; PARITY.md names the answers.
 * The second Sunday of March 2024, and the 02:30 of that day, fall in a gap. */
static const char *const open_questions[] = {
    /* A position counts the days of the month, also one whose time is skipped. */
    "DTSTART;TZID=XICAL/North:20240114T023000\r\nRRULE:FREQ=MONTHLY;BYDAY=SU;BYSETPOS=2\r\n",
    "DTSTART;TZID=XICAL/North:20240121T023000\r\nRRULE:FREQ=MONTHLY;BYDAY=SU;BYSETPOS=3\r\n",
    "DTSTART;TZID=XICAL/North:20240121T023000\r\nRRULE:FREQ=MONTHLY;BYDAY=SU;BYSETPOS=3,-4;COUNT=9\r\n",
    /* A day from a UTC time has 24 hours, also where DTSTART's zone changes its clock. */
    "DTSTART;TZID=XICAL/North:20240301T090000\r\nDURATION:P1D\r\nRDATE:20240309T140000Z,20241102T130000Z\r\n",
    "DTSTART;TZID=XICAL/North:20240301T090000\r\nDURATION:P1D\r\n"
    "RDATE;TZID=XICAL/North:20240309T090000,20241102T090000\r\n",
    /* A cancelled event without an end, and an override of it that is not cancelled. */
    "DTSTART:20240105T090000Z\r\nRRULE:FREQ=DAILY\r\nSTATUS:CANCELLED\r\n",
    "RECURRENCE-ID:20240106T090000Z\r\nDTSTART:20240106T100000Z\r\n",
};

static void write_open_questions(FILE *out) {
    char uid[32];
    for (size_t i = 0; i < sizeof(open_questions) / sizeof(open_questions[0]); ++i) {
        if (strncmp(open_questions[i], "RECURRENCE-ID", 13)) snprintf(uid, sizeof(uid), "u%zu", event_number);
        begin_event(out, uid);
        fprintf(out, "%sEND:VEVENT\r\n", open_questions[i]);
    }
}

static long long day_start(int year, int month, int day) {
    struct icaltimetype time = icaltime_null_time();
    time.year = year;
    time.month = month;
    time.day = day;
    return as_utc(time);
}

static void open_calendar(FILE **out, size_t number, char *name, size_t size) {
    snprintf(name, size, "grid-%zu.ics", number);
    *out = fopen(name, "wb");
    if (!*out) fail("cannot write %s", name);
    fprintf(*out, "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//grid//EN\r\n%s", zone_text);
}

static void close_calendar(FILE *out, FILE *expected, FILE *cases, const char *name,
                           const long long (*windows)[2], size_t count) {
    fprintf(out, "END:VCALENDAR\r\n");
    fclose(out);
    icalcomponent *root = parse_clean(name);
    for (size_t i = 0; i < count; ++i) {
        char line[128];
        snprintf(line, sizeof(line), "%s %lld %lld", name, windows[i][0], windows[i][1]);
        fprintf(cases, "%s\n", line);
        expected_occurrences(root, line, windows[i][0], windows[i][1], expected);
    }
    icalcomponent_free(root);
}

/* Events this library refuses, with what libical makes of them in January to March
 * 2024. Each starts on Friday 2024-01-05 at 09:00 UTC and is written into a file of its own. */
static const struct {
    const char *lines, *refusal;
    size_t libical;
} refused[] = {
    {"RRULE:FREQ=YEARLY;BYMONTHDAY=5,20", "unsupported-rule:BYMONTHDAY", 2},
    {"RRULE:FREQ=WEEKLY;BYDAY=MO", "unsynced-start", 12},
    {"RRULE:FREQ=DAILY;BYHOUR=9,12;COUNT=4", "unsupported-rule:BYHOUR", 4},
    {"RRULE:FREQ=HOURLY;COUNT=5", "unsupported-rule:FREQ", 5},
    {"RRULE:FREQ=YEARLY;BYWEEKNO=1,2;BYDAY=FR", "unsupported-rule:BYWEEKNO", 2},
    {"RRULE:FREQ=YEARLY;BYYEARDAY=5,60", "unsupported-rule:BYYEARDAY", 2},
    {"RRULE:FREQ=WEEKLY;BYDAY=1FR;COUNT=3", "invalid-rule:BYDAY", 3},
    {"RRULE:FREQ=DAILY;BYSETPOS=1;COUNT=3", "invalid-rule:BYSETPOS", 3},
    {"RRULE:FREQ=DAILY;UNTIL=20240110", "invalid-rule:UNTIL", 5},
    {"RRULE:FREQ=DAILY;COUNT=2\r\nRRULE:FREQ=WEEKLY;COUNT=3", "repeated-property:RRULE", 2},
    {"RRULE:FREQ=DAILY;COUNT=5\r\nEXDATE;VALUE=DATE:20240106", "mismatched-type:EXDATE", 4},
    {"RDATE;VALUE=PERIOD:20240110T090000Z/PT1H", "unsupported-property:RDATE", 2},
    {"RRULE:FREQ=DAILY;COUNT=5\r\nEXRULE:FREQ=DAILY;INTERVAL=2;COUNT=2", "unsupported-property:EXRULE", 3},
    {"RECURRENCE-ID;RANGE=THISANDFUTURE:20240105T090000Z", "unsupported-property:RECURRENCE-ID;RANGE", 1},
    {"RRULE:FREQ=DAILY;COUNT=1000000", "rule-limit:COUNT", 87},
    {"RRULE:FREQ=DAILY;INTERVAL=1025", "rule-limit:INTERVAL", 1},
    {"RRULE:FREQ=DAILY;INTERVAL=1000000", "rule-limit:INTERVAL", 1},
    {"RRULE:FREQ=DAILY;UNTIL=20240101T000000Z", "invalid-rule:UNTIL", 0},
    {"DURATION:P3660DT87840H", "too-long", 1},
};
#define REFUSED (sizeof(refused) / sizeof(refused[0]))

/* Returns how many of them libical finds occurrences of. */
static size_t write_refused(FILE *expected, FILE *cases) {
    long long from = day_start(2024, 1, 1), to = day_start(2024, 4, 1);
    size_t expanded = 0;
    for (size_t i = 0; i < REFUSED; ++i) {
        char name[64];
        snprintf(name, sizeof(name), "refused-%zu.ics", i);
        FILE *out = fopen(name, "wb");
        if (!out) fail("cannot write %s", name);
        fprintf(out,
                "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//grid//EN\r\nBEGIN:VEVENT\r\nUID:u\r\n"
                "DTSTAMP:20240101T000000Z\r\nDTSTART:20240105T090000Z\r\n%s\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n",
                refused[i].lines);
        fclose(out);
        fprintf(cases, "%s %lld %lld\n", name, from, to);
        fprintf(expected, "%s %lld %lld\nrefused %s in u\n", name, from, to, refused[i].refusal);
        char *text = read_file(name);
        icalcomponent *root = icalparser_parse_string(text);
        icalcomponent *event = root ? icalcomponent_get_first_component(root, ICAL_VEVENT_COMPONENT) : NULL;
        if (!event) fail("libical cannot read %s", name);
        struct occurrences raw = {0};
        icalcomponent_foreach_recurrence(event, utc_time(from), utc_time(to), collect_raw, &raw);
        if (raw.used != refused[i].libical) {
            fail("%s: libical gives %zu occurrences, not %zu", refused[i].lines, raw.used, refused[i].libical);
        }
        expanded += raw.used > 0;
        free(raw.items);
        icalcomponent_free(root);
        free(text);
    }
    return expanded;
}

static void compare_occurrences(const char *project) {
    static const int seeds[][3] = {{2023, 1, 31}, {2024, 2, 29}, {2019, 7, 1}, {1999, 12, 31}};
    const long long general[][2] = {{day_start(2024, 1, 1), day_start(2026, 1, 1)}};
    const long long century[][2] = {{day_start(2095, 1, 1), day_start(2106, 1, 1)}};
    long long narrow[48][2];
    /* Windows from one second to a week long, on and around the clock changes. */
    static const long long widths[] = {1, 1800, 86400, 604800};
    static const int days[][3] = {{2024, 3, 10}, {2024, 11, 3}, {2024, 4, 6}, {2024, 10, 5}};
    for (size_t i = 0; i < 48; ++i) {
        const int *day = days[i / 12];
        narrow[i][0] = day_start(day[0], day[1], day[2]) + (long long)(i % 3) * 23400;
        narrow[i][1] = narrow[i][0] + widths[i % 12 / 3];
    }
    char zone_calendar[4096], name[64], command[8192];
    snprintf(zone_calendar, sizeof(zone_calendar),
             "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//grid//EN\r\n%sEND:VCALENDAR\r\n", zone_text);
    icalcomponent *zones = icalparser_parse_string(zone_calendar);
    FILE *expected = fopen("occurrences-expected.txt", "w"), *cases = fopen("occurrences-cases.txt", "w"), *out;
    if (!zones || !expected || !cases) fail("cannot prepare the occurrence grid");
    size_t file = 0, held = 0, pick = 0;
    open_calendar(&out, file, name, sizeof(name));
    for (size_t r = 0; r < GRID_RULES; ++r) {
        for (size_t f = 0; f < FORMS; ++f) {
            for (size_t s = 0; s < 4; ++s) {
                for (int ending = 0; ending < 3; ++ending) {
                    struct icaltimetype from = in_form(&forms[f], zones, seeds[s][0], seeds[s][1], seeds[s][2]);
                    held += write_event(out, zones, grid_rules[r], &forms[f], from, ending, pick++);
                    if (held < 120) continue;
                    close_calendar(out, expected, cases, name, general, 1);
                    open_calendar(&out, ++file, name, sizeof(name));
                    held = 0;
                }
            }
        }
    }
    close_calendar(out, expected, cases, name, general, 1);
    /* Monthly and yearly rules across 2100, which is not a leap year. */
    open_calendar(&out, ++file, name, sizeof(name));
    for (size_t r = 0; r < GRID_RULES; ++r) {
        if (strncmp(grid_rules[r], "FREQ=M", 6) && strncmp(grid_rules[r], "FREQ=Y", 6)) continue;
        for (size_t f = 0; f < FORMS; f += 2) {
            struct icaltimetype from = in_form(&forms[f], zones, 2096, 2, 29);
            write_event(out, zones, grid_rules[r], &forms[f], from, 0, pick++);
        }
    }
    close_calendar(out, expected, cases, name, century, 1);
    /* Every third rule again, through 48 short windows. */
    open_calendar(&out, ++file, name, sizeof(name));
    for (size_t r = 0; r < GRID_RULES; r += 3) {
        for (size_t f = 0; f < FORMS; ++f) {
            struct icaltimetype from = in_form(&forms[f], zones, 2023, 1, 31);
            write_event(out, zones, grid_rules[r], &forms[f], from, (int)(pick % 3), pick);
            ++pick;
        }
    }
    close_calendar(out, expected, cases, name, narrow, 48);
    /* Lists of RDATE and EXDATE values, in other zones than DTSTART's. */
    held = pick = 0;
    open_calendar(&out, ++file, name, sizeof(name));
    for (size_t r = 0; r < GRID_RULES; ++r) {
        for (size_t f = 0; f < FORMS; ++f) {
            for (size_t s = 0; s < 2; ++s) {
                struct icaltimetype from = in_form(&forms[f], zones, seeds[s][0], seeds[s][1], seeds[s][2]);
                held += write_lists(out, zones, grid_rules[r], &forms[f], from, pick++);
                if (held < 120) continue;
                close_calendar(out, expected, cases, name, general, 1);
                open_calendar(&out, ++file, name, sizeof(name));
                held = 0;
            }
        }
    }
    write_open_questions(out);
    close_calendar(out, expected, cases, name, general, 1);
    /* The calendar the agenda demo and the native tests read. */
    char *agenda;
    snprintf(command, sizeof(command), "%s/fixtures/agenda.ics", project);
    agenda = read_file(command);
    FILE *copy = fopen("agenda.ics", "wb");
    if (!copy || fputs(agenda, copy) < 0 || fclose(copy)) fail("cannot copy the agenda");
    free(agenda);
    static const char agenda_case[] = "agenda.ics 1709078400 1710720000";
    fprintf(cases, "%s\n", agenda_case);
    icalcomponent *root = parse_clean("agenda.ics");
    expected_occurrences(root, agenda_case, 1709078400, 1710720000, expected);
    icalcomponent_free(root);
    size_t expanded = write_refused(expected, cases);
    fclose(expected);
    fclose(cases);
    icalcomponent_free(zones);

    char *work = realpath(".", NULL);
    snprintf(command, sizeof(command),
             "cd '%s' && xsh reference/list_occurrences.xsh -- '%s' '%s/occurrences-cases.txt' > '%s/occurrences-native.txt'",
             project, work, work, work);
    free(work);
    if (system(command)) fail("the native expansion failed");
    char *left = read_file("occurrences-expected.txt"), *right = read_file("occurrences-native.txt");
    compare_text("occurrences", left, right);
    printf("libical matched %zu occurrences of %zu events (%zu written, %zu without a possible start) in %zu windows\n",
           tally.occurrences, tally.events, event_number, tally.dropped, tally.cases);
    printf("  %zu more events refused by name; libical finds occurrences of %zu\n", REFUSED, expanded);
    printf("  %zu excluded by EXDATE, %zu RDATE values, %zu replaced by an override, %zu cancelled\n",
           tally.excluded, tally.added, tally.overridden, tally.cancelled);
    printf("  %zu values written in lists; %zu occurrences from an RDATE in another zone than DTSTART, %zu EXDATE values in one\n",
           tally.listed, tally.moved, tally.elsewhere);
    printf("  icalcomponent_foreach_recurrence agreed for %zu events; %zu more meet a skipped time, %zu a repeated end "
           "and %zu a misplaced RDATE\n",
           tally.agreed, tally.skipped, tally.late_ends, tally.misplaced);
    if (!tally.skipped || !tally.late_ends || !tally.misplaced || !tally.overridden || !tally.cancelled || !tally.excluded ||
        !tally.listed || !tally.moved || !tally.elsewhere) {
        fail("the grid no longer reaches every case");
    }
    free(left);
    free(right);
}
