#include <ical.h>
#include <stdio.h>
#include <string.h>

struct recurrence_case {
    const char *name;
    const char *dtstart;
    const char *rrule;
    size_t count;
    long long expected[6];
};

static const struct recurrence_case cases[] = {
    {"daily_spring_gap", "20240309T023000", "FREQ=DAILY;COUNT=4", 4,
     {1709969400, 1710055800, 1710138600, 1710225000}},
    {"daily_fall_fold", "20241102T013000", "FREQ=DAILY;COUNT=4", 4,
     {1730525400, 1730611800, 1730701800, 1730788200}},
    {"weekly_interval_byday", "20240304T023000", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;COUNT=5", 5,
     {1709537400, 1710055800, 1710743400, 1711261800, 1711953000}},
    {"daily_byday_filter", "20240304T090000", "FREQ=DAILY;BYDAY=MO,WE;COUNT=4", 4,
     {1709560800, 1709733600, 1710162000, 1710334800}},
    {"daily_leap_2024", "20240228T120000", "FREQ=DAILY;COUNT=4", 4,
     {1709139600, 1709226000, 1709312400, 1709398800}},
    {"daily_nonleap_2023", "20230228T120000", "FREQ=DAILY;COUNT=3", 3,
     {1677603600, 1677690000, 1677776400}},
    {"weekly_leap_thursday", "20240222T090000", "FREQ=WEEKLY;BYDAY=TH;COUNT=3", 3,
     {1708610400, 1709215200, 1709820000}},
    {"weekly_plain_interval", "20240304T023000", "FREQ=WEEKLY;INTERVAL=2;COUNT=3", 3,
     {1709537400, 1710743400, 1711953000}},
    {"daily_interval", "20240101T000000", "FREQ=DAILY;INTERVAL=3;COUNT=3", 3,
     {1704085200, 1704344400, 1704603600}},
    {"monthly_31st", "20240131T120000", "FREQ=MONTHLY;COUNT=5", 5,
     {1706720400, 1711900800, 1717171200, 1722441600, 1725120000}},
    {"monthly_31st_interval2", "20240831T120000", "FREQ=MONTHLY;INTERVAL=2;COUNT=4", 4,
     {1725120000, 1730390400, 1735664400, 1756659600}},
    {"monthly_30th", "20240130T120000", "FREQ=MONTHLY;COUNT=4", 4,
     {1706634000, 1711814400, 1714492800, 1717084800}},
    {"monthly_nonleap_29th", "20230129T120000", "FREQ=MONTHLY;COUNT=4", 4,
     {1675011600, 1680109200, 1682787600, 1685379600}},
    {"monthly_leap_interval", "20240229T120000", "FREQ=MONTHLY;INTERVAL=12;COUNT=3", 3,
     {1709226000, 1835456400, 1961686800}},
    {"monthly_leap_century", "20960229T120000", "FREQ=MONTHLY;INTERVAL=12;COUNT=2", 2,
     {3981373200, 4233747600}},
    {"monthly_interval3", "20240115T090000", "FREQ=MONTHLY;INTERVAL=3;COUNT=4", 4,
     {1705327200, 1713186000, 1721048400, 1728997200}},
    {"monthly_spring_gap", "20240110T023000", "FREQ=MONTHLY;COUNT=4", 4,
     {1704871800, 1707550200, 1710055800, 1712730600}},
    {"monthly_fall_fold", "20240903T013000", "FREQ=MONTHLY;COUNT=4", 4,
     {1725341400, 1727933400, 1730611800, 1733207400}},
};

struct observed {
    const struct recurrence_case *item;
    size_t index;
    int mismatch;
};

static void collect(icalcomponent *comp, const struct icaltime_span *span, void *data) {
    (void)comp;
    struct observed *out = (struct observed *)data;
    if (out->index >= out->item->count || span->start != out->item->expected[out->index]) {
        out->mismatch = 1;
        return;
    }
    out->index += 1;
}

static const char *calendar_prefix =
    "BEGIN:VCALENDAR\r\n"
    "VERSION:2.0\r\n"
    "PRODID:-//xical//synthetic//EN\r\n"
    "BEGIN:VTIMEZONE\r\n"
    "TZID:XICAL/Synthetic\r\n"
    "BEGIN:DAYLIGHT\r\n"
    "TZOFFSETFROM:-0500\r\n"
    "TZOFFSETTO:-0400\r\n"
    "TZNAME:EDT\r\n"
    "DTSTART:20240310T020000\r\n"
    "END:DAYLIGHT\r\n"
    "BEGIN:STANDARD\r\n"
    "TZOFFSETFROM:-0400\r\n"
    "TZOFFSETTO:-0500\r\n"
    "TZNAME:EST\r\n"
    "DTSTART:20241103T020000\r\n"
    "END:STANDARD\r\n"
    "END:VTIMEZONE\r\n"
    "BEGIN:VEVENT\r\n"
    "UID:xical-%s\r\n"
    "DTSTAMP:20240101T000000Z\r\n"
    "DTSTART;TZID=XICAL/Synthetic:%s\r\n"
    "RRULE:%s\r\n"
    "END:VEVENT\r\n"
    "END:VCALENDAR\r\n";

int main(void) {
    size_t total = 0;
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const struct recurrence_case *item = &cases[i];
        char calendar[2048];
        int length = snprintf(calendar, sizeof(calendar), calendar_prefix, item->name,
                              item->dtstart, item->rrule);
        if (length <= 0 || (size_t)length >= sizeof(calendar)) return 1;
        icalcomponent *root = icalparser_parse_string(calendar);
        if (!root) return 1;
        icalcomponent *event = icalcomponent_get_first_component(root, ICAL_VEVENT_COMPONENT);
        if (!event) {
            icalcomponent_free(root);
            return 1;
        }

        icaltimezone *utc = icaltimezone_get_utc_timezone();
        struct icaltimetype start = icaltime_from_timet_with_zone(946684800, 0, utc);
        struct icaltimetype end = icaltime_from_timet_with_zone(4300000000, 0, utc);
        struct observed out = {item, 0, 0};
        icalcomponent_foreach_recurrence(event, start, end, collect, &out);
        icalcomponent_free(root);
        if (out.mismatch || out.index != item->count) return 1;
        total += out.index;
    }

    printf("libical matched %zu synthetic recurrence cases and %zu occurrences\n",
           sizeof(cases) / sizeof(cases[0]), total);
    return 0;
}
