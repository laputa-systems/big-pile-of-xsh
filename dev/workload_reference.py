"""Expected output of the lane workloads, computed without XSH."""

import argparse
import datetime
import hashlib
import sys
import zoneinfo
from collections.abc import Iterator
from pathlib import Path
from typing import Never


def arrow(rows: int) -> Iterator[str]:
    small = [None if i % 7 == 3 else i * 31 - 1000000 for i in range(rows)]
    large = [None if i % 11 == 5 else (i * 1000003 % 2000003 - 1000001) * 1000003 for i in range(rows)]
    for part in (slice(None), slice(rows // 4, rows // 4 + rows // 2)):
        columns = [[value for value in column[part] if value is not None] for column in (small, large)]
        yield " ".join(f"{sum(column)} {len(column)}" for column in columns)


def crdt(count: int) -> Iterator[str]:
    items: list[str] = []
    for i in range(count):
        if i % 8 == 7:
            del items[i * 5 % len(items)]
        elif i % 8 == 5:
            items[i * 3 % len(items)] = f"changed {i}"
        else:
            items.insert(i * 7 % (len(items) + 1), f"item {i}")
    yield from items


def calendar(count: int) -> Iterator[str]:
    zone = zoneinfo.ZoneInfo("America/New_York")
    start = datetime.datetime(2009, 1, 31, 9, 30, tzinfo=zone)
    monday = start - datetime.timedelta(days=start.weekday())
    daily = [start + datetime.timedelta(days=3 * i) for i in range(count)]
    weekly = [
        day
        for week in range(count)
        for weekday in (1, 5, 6)
        if (day := monday + datetime.timedelta(days=14 * week + weekday)) >= start
    ][:count]
    monthly: list[datetime.datetime] = []
    month = 0
    while len(monthly) < count // 8:
        try:
            monthly.append(start.replace(year=2009 + month // 12, month=month % 12 + 1))
        except ValueError:
            pass
        month += 1
    for found in (*daily, *weekly, *monthly):
        yield f"{found:%Y-%m-%d} {int(found.timestamp())}"


def nats(count: int) -> Iterator[str]:
    turn = 0
    for i in range(count):
        subject = f"orders.{i % 7}.{'done' if i % 5 == 4 else 'new'}"
        payload = f"order {i}"
        targets = [(1, 11)] if subject.endswith(".new") else []
        targets.append([(2, 21), (3, 31)][turn])
        turn = 1 - turn
        if subject == "orders.3.new":
            targets.append((4, 41))
        for connection, sid in targets:
            sent = f"MSG {subject} {sid} {len(payload)}\r\n{payload}\r\n"
            yield f"{connection} {sent.encode().hex()}"


LANES = {"xarrow": arrow, "xcrdt": crdt, "xical": calendar, "xnats": nats}


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> Never:
        super().error(f"{message}. See {self.prog} -h")


if __name__ == "__main__":
    parser = Parser(
        description=__doc__,
        epilog="Example: python3.14 dev/workload_reference.py xical 256",
        color=False,
    )
    revision = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()[:12]
    parser.add_argument("-v", "--version", action="version", version=f"%(prog)s 1 (sha256 {revision})")
    parser.add_argument("lane", choices=LANES, help="lane whose workload to compute")
    parser.add_argument("size", type=int, help="positive workload size")
    args = parser.parse_args(sys.argv[1:] or ["-h"])
    if args.size < 1:
        parser.error("size must be positive")
    for row in LANES[args.lane](args.size):
        print(row)
