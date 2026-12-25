"""Write calendars whose busy time libical and xical both compute.

Usage: python3.14 reference/freebusy.py NEW_YORK.ics DIRECTORY
"""

import random
import sys
from pathlib import Path

RULES = ("FREQ=DAILY", "FREQ=DAILY;INTERVAL=3", "FREQ=WEEKLY;BYDAY={day}", "FREQ=WEEKLY;INTERVAL=2", "FREQ=MONTHLY", "FREQ=YEARLY", None, None)
LENGTHS = ("PT15M", "PT45M", "PT1H", "PT3H", "PT26H", "P1D", "P2DT4H", None)


def event(rng: random.Random, uid: int) -> list[str]:
    # 2024-01-01 was a Monday, so day n of that month names its weekday.
    day = rng.randrange(1, 29)
    form = rng.choice(("utc", "zone", "zone", "date"))
    lines = ["BEGIN:VEVENT", f"UID:{uid}", "DTSTAMP:20240101T000000Z"]
    # Between 05:00 and 20:00, so that no local time is skipped or repeated.
    clock = f"T{rng.randrange(5, 21):02}{rng.choice(('00', '15', '30'))}00"
    length = rng.choice(LENGTHS)
    match form:
        case "utc":
            lines.append(f"DTSTART:202401{day:02}{clock}Z")
        case "zone":
            lines.append(f"DTSTART;TZID=America/New_York:202401{day:02}{clock}")
        case _:
            lines.append(f"DTSTART;VALUE=DATE:202401{day:02}")
            length = rng.choice(("P1D", "P3D", None))
    if length:
        lines.append(f"DURATION:{length}")
    rule = rng.choice(RULES)
    if rule:
        lines.append("RRULE:" + rule.format(day=("MO", "TU", "WE", "TH", "FR", "SA", "SU")[(day - 1) % 7]))
    if (transparent := rng.choice(("TRANSPARENT", "OPAQUE", None, None))):
        lines.append(f"TRANSP:{transparent}")
    if (status := rng.choice(("CONFIRMED", "TENTATIVE", "CANCELLED", None, None))):
        lines.append(f"STATUS:{status}")
    return [*lines, "END:VEVENT"]


def main() -> None:
    zone = Path(sys.argv[1]).read_text().replace("\r\n", "\n")
    zone = zone[zone.index("BEGIN:VTIMEZONE") : zone.index("END:VTIMEZONE") + len("END:VTIMEZONE")].split("\n")
    rng = random.Random(20261225)
    for number in range(150):
        events = [line for uid in range(rng.randrange(1, 9)) for line in event(rng, uid)]
        lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//xical//free busy//EN", *zone, *events, "END:VCALENDAR"]
        (Path(sys.argv[2]) / f"busy-{number:03}.ics").write_bytes("".join(f"{line}\r\n" for line in lines).encode())


if __name__ == "__main__":
    main()
