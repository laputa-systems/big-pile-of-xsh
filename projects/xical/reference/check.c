#include <ical.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    const char *cases[] = {
        "SUMMARY:Bastille Day Party\r\n",
        "DESCRIPTION:Meet at 12:30\\, please\r\n",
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
    puts("libical matched both serialized content lines");
}
