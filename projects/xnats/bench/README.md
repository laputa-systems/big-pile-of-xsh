Throughput smoke: single connection, Python client, 2000 PUBs on one subject.

Run: start the broker, then `python3 bench/bench.py <port> 2000`.

Observed 2026-12-20 (macOS arm64, release-8a71ca7db861e02176a6e5151621bd10395ed588):
2000/2000 deliveries in 0.192 s (~10.4k msg/s, poll-loop bound).
This is a correctness smoke, not a benchmark claim. L3 target is 100k msg/s.
