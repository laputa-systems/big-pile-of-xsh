#include <stdio.h>
#include "h3api.h"

int main(void) {
    H3Index ids[] = {599405990164561919ULL, 579908820768129023ULL,
                     581109487465660415ULL, 599405990164561918ULL,
                     599405996607012863ULL, 580788430070349823ULL,
                     581113885512171519ULL, 0};
    for (int i = 0; i < 8; i++) {
        printf("%llu %d %d %d", (unsigned long long)ids[i],
               isValidCell(ids[i]), getResolution(ids[i]),
               getBaseCellNumber(ids[i]));
        if (isValidCell(ids[i])) {
            for (int res = 1; res <= getResolution(ids[i]); res++) {
                int digit;
                if (getIndexDigit(ids[i], res, &digit)) return 1;
                printf(" %d", digit);
            }
        }
        putchar('\n');
    }
}
