#include "calendar.c"
#include "zones.c"
#include "occurrences.c"

int main(void) {
    const char *cases[] = {
        "SUMMARY:Bastille Day Party\r\n",
        "DESCRIPTION:Meet at 12:30\\, please\r\n",
        "DTSTART;VALUE=DATE:19970714\r\n",
        "ATTENDEE;CN=\"Doe, John:Team;Lead\":mailto:jdoe@example.com\r\n",
        "ATTENDEE;CN=\"Doe, John\";ROLE=REQ-PARTICIPANT:mailto:j@x\r\n",
        "ATTENDEE;MEMBER=\"mailto:a@x\",\"mailto:b@x\":mailto:c@x\r\n",
        "DESCRIPTION;ALTREP=\"cid:part1@example.org\":The meeting\r\n",
        "ATTENDEE;CN=\"\":mailto:a@example.com\r\n",
        "ATTENDEE;CN=John Doe:mailto:jdoe@example.com\r\n",
        "DESCRIPTION:Line 1\\nLine 2\\, please\\; end\\\\\r\n",
        "DESCRIPTION:café\\, naïve\r\n",
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        icalproperty *property = icalproperty_new_from_string(cases[i]);
        if (!property) return 1;
        char *output = icalproperty_as_ical_string_r(property);
        int same = output && strcmp(output, cases[i]) == 0;
        if (output) icalmemory_free_buffer(output);
        icalproperty_free(property);
        if (!same) return 1;
    }

    const char *rejected[] = {
        "DTSTART;VALUE=DATE\r\n",
        "DTSTART;VALUE:19970714\r\n",
        "DTSTART;=DATE:19970714\r\n",
        "DTSTART;VALUE=DATE;:19970714\r\n",
        "BAD NAME;CN=a:value\r\n",
    };
    for (size_t i = 0; i < sizeof(rejected) / sizeof(rejected[0]); ++i) {
        icalproperty *property = icalproperty_new_from_string(rejected[i]);
        if (property) {
            icalproperty_free(property);
            return 1;
        }
    }

    printf("libical matched %zu serialized content lines and rejected %zu malformed cases\n",
           sizeof(cases) / sizeof(cases[0]), sizeof(rejected) / sizeof(rejected[0]));

    /* dev/oracle compiles this file by its absolute path, project/reference/check.c. */
    char project[] = __FILE__;
    for (int levels = 0; levels < 2; ++levels) {
        char *slash = strrchr(project, '/');
        if (!slash) return 1;
        *slash = 0;
    }
    compare_calendars(project);
    compare_zones(project);
    compare_occurrences(project);
    return 0;
}
