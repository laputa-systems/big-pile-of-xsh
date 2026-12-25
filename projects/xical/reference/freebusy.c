/* Prints the busy time of calendars as libical sees it: computed from their events, or read from
 * the VFREEBUSY that read_busy.xsh wrote.
 * Usage: freebusy FROM TO FILE... */
#include "ical.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct period { icaltime_t start, end; };
struct periods { struct period *items; size_t count; };
struct search { icaltime_t from, to; struct periods busy, tentative; };

static void found(icalcomponent *event, const struct icaltime_span *span, void *data)
{
    struct search *search = data;
    /* libical calls a tentative event free whatever its TRANSP is. */
    int tentative = icalcomponent_get_status(event) == ICAL_STATUS_TENTATIVE;
    icalproperty *transparency = icalcomponent_get_first_property(event, ICAL_TRANSP_PROPERTY);
    if (!span->is_busy && !(tentative && (!transparency || icalproperty_get_transp(transparency) == ICAL_TRANSP_OPAQUE))) return;
    struct period period = {span->start, span->end};
    if (period.start < search->from) period.start = search->from;
    if (period.end > search->to) period.end = search->to;
    if (period.end <= period.start) return;
    struct periods *list = tentative ? &search->tentative : &search->busy;
    list->items = realloc(list->items, (list->count + 1) * sizeof *list->items);
    if (!list->items) exit(1);
    list->items[list->count++] = period;
}

/* The periods of a VFREEBUSY, as written: they have to be in order and apart already. */
static void read_component(icalcomponent *component, struct search *search)
{
    for (icalproperty *line = icalcomponent_get_first_property(component, ICAL_FREEBUSY_PROPERTY); line;
         line = icalcomponent_get_next_property(component, ICAL_FREEBUSY_PROPERTY)) {
        icalparameter *kind = icalproperty_get_first_parameter(line, ICAL_FBTYPE_PARAMETER);
        if (!kind) exit(1);
        struct icalperiodtype value = icalproperty_get_freebusy(line);
        struct period period = {icaltime_as_timet(value.start), icaltime_as_timet(value.end)};
        struct periods *list = icalparameter_get_fbtype(kind) == ICAL_FBTYPE_BUSY ? &search->busy : &search->tentative;
        if (list == &search->tentative && icalparameter_get_fbtype(kind) != ICAL_FBTYPE_BUSYTENTATIVE) exit(1);
        if (list->count && period.start <= list->items[list->count - 1].end) exit(1);
        list->items = realloc(list->items, (list->count + 1) * sizeof *list->items);
        if (!list->items) exit(1);
        list->items[list->count++] = period;
    }
}

static int order(const void *left, const void *right)
{
    const struct period *a = left, *b = right;
    return a->start < b->start ? -1 : a->start > b->start;
}

static void print(const char *kind, struct periods *list)
{
    if (list->count) qsort(list->items, list->count, sizeof *list->items, order);
    for (size_t i = 0; i < list->count;) {
        struct period period = list->items[i++];
        while (i < list->count && list->items[i].start <= period.end) {
            if (list->items[i].end > period.end) period.end = list->items[i].end;
            i++;
        }
        printf("%s %lld %lld\n", kind, (long long)period.start, (long long)period.end);
    }
    free(list->items);
}

int main(int argc, char **argv)
{
    if (argc < 4) return 2;
    struct search window = {.from = atoll(argv[1]), .to = atoll(argv[2])};
    /* An event that began before the window reaches into it, so libical looks from earlier on. */
    struct icaltimetype from = icaltime_from_timet_with_zone(window.from - 10 * 86400, 0, icaltimezone_get_utc_timezone());
    struct icaltimetype to = icaltime_from_timet_with_zone(window.to, 0, icaltimezone_get_utc_timezone());
    for (int i = 3; i < argc; i++) {
        FILE *file = fopen(argv[i], "rb");
        if (!file) return 1;
        static char text[1 << 20];
        size_t size = fread(text, 1, sizeof text - 1, file);
        fclose(file);
        text[size] = 0;
        icalcomponent *calendar = icalparser_parse_string(text);
        if (!calendar) return 1;
        struct search search = window;
        for (icalcomponent *event = icalcomponent_get_first_component(calendar, ICAL_VEVENT_COMPONENT); event;
             event = icalcomponent_get_next_component(calendar, ICAL_VEVENT_COMPONENT))
            icalcomponent_foreach_recurrence(event, from, to, found, &search);
        icalcomponent *written = icalcomponent_get_first_component(calendar, ICAL_VFREEBUSY_COMPONENT);
        if (written) read_component(written, &search);
        printf("%s\n", strrchr(argv[i], '/') ? strrchr(argv[i], '/') + 1 : argv[i]);
        print("busy", &search.busy);
        print("tentative", &search.tentative);
        icalcomponent_free(calendar);
    }
    return 0;
}
