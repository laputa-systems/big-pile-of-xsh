"""Compare the zones of a pinned tzdata release with Python's zoneinfo.

Python reads the same compiled files with its own reader and evaluates their rules itself.
Usage: PYTHONTZPATH=DIRECTORY python3.14 reference/tzdata.py DIRECTORY XSH WORK
"""

import datetime
import subprocess
import sys
import zoneinfo
from pathlib import Path

UTC = datetime.UTC
WINDOWS = ((1905, 1935), (1936, 1966), (1967, 1997), (1998, 2028), (2029, 2059), (2071, 2100))


def second(year: int) -> int:
    return int(datetime.datetime(year, 1, 1, tzinfo=UTC).timestamp())


def offset(zone: zoneinfo.ZoneInfo, at: int) -> int:
    return round(datetime.datetime.fromtimestamp(at, zone).utcoffset().total_seconds())


def changes(zone: zoneinfo.ZoneInfo, first: int, last: int) -> list[int]:
    """Every change of offset, found by looking at each fifth day and halving."""
    found = []
    step = 5 * 86400
    before = offset(zone, first)
    for at in range(first + step, last, step):
        after = offset(zone, at)
        if after != before:
            low, high = at - step, at
            while high - low > 1:
                middle = (low + high) // 2
                if offset(zone, middle) == before:
                    low = middle
                else:
                    high = middle
            found.append(high)
            before = after
    return found


def resolved(zone: zoneinfo.ZoneInfo, civil: datetime.datetime) -> int:
    return int(civil.replace(tzinfo=zone, fold=0).timestamp())


def main() -> None:
    directory, xsh, work = sys.argv[1:]
    names = sorted(zoneinfo.available_timezones() - {"posixrules", "Factory", "localtime"})
    queries, expected = [], []
    seen: dict[bytes, str] = {}
    points = 0
    for name in names:
        data = (Path(directory) / name).read_bytes()
        zone = zoneinfo.ZoneInfo.no_cache(name)
        # A link has the bytes of its zone. One window shows that its name works.
        windows = WINDOWS[3:4] if data in seen else WINDOWS
        seen.setdefault(data, name)
        for first, last in windows:
            line = f"zone {name} {first} {last}"
            queries.append(line)
            expected.append(line)
            start, end = second(first), second(last + 1)
            turns = changes(zone, start, end) if len(windows) > 1 else []
            days = range(start, end, 397 * 86400 + 12345)
            for at in sorted({*days, start, end - 1, *(turn + d for turn in turns for d in (-1, 0, 1799))}):
                if not start <= at < end:
                    continue
                civil = datetime.datetime.fromtimestamp(at, zone).replace(tzinfo=None, fold=0)
                back = resolved(zone, civil)
                if start <= back < end:
                    queries.append(f"at {at}")
                    expected.append(f"{civil} {back}")
                    points += 1
            for turn in turns:
                # Half an hour after the old local time of the change: skipped or repeated for most.
                wall = turn + offset(zone, turn - 1) + 1800
                civil = datetime.datetime.fromtimestamp(wall, UTC).replace(tzinfo=None)
                back = resolved(zone, civil)
                if start <= back < end:
                    queries.append(f"local {wall}")
                    expected.append(f"{civil} {back}")
                    points += 1
    path = Path(work) / "zone-queries"
    path.write_text("\n".join(queries) + "\n")
    ran = subprocess.run([xsh, "reference/zone_times.xsh", directory, path], stdout=subprocess.PIPE, text=True, check=True)
    actual = ran.stdout.splitlines()
    zone_line = ""
    for query, want, got in zip(queries, expected, actual, strict=True):
        zone_line = query if query.startswith("zone") else zone_line
        if want != got:
            sys.exit(f"{zone_line}, {query}: Python {want}, XSH {got}")
    print(f"{points} times in {len(names)} zones of tzdata match, {len(seen)} of them distinct")


if __name__ == "__main__":
    main()
