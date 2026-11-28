# moonsearch benchmark results

Generated: `2026-11-28T10:37:04+00:00`

## Dataset

| Field | Value |
| --- | --- |
| Label | `private-workspace-1m` |
| Roots | `~/Documents/workspace/app`<br>`~/Documents/workspace/dashou-plugin`<br>`~/Documents/workspace/plugin` |
| Entries | 1,030,289 |
| Folders / files | 93,693 / 936,596 |
| Names (unique) | 171,486 |
| Database | 60.6 MiB |
| Format | `MSDB 3.3` |

## Environment

| Field | Value |
| --- | --- |
| cpu | Apple M4 Pro |
| memory | 48.0 GiB |
| os | 26.6.2 |
| platform | macOS-26.6.2-arm64-arm-64bit |
| machine | arm64 |
| moon | moon 0.1.20261126 (ccd306a 2026-11-26) |
| commit | 1b92b27-dirty |

## Index build

| Metric | Target | Measured | Status |
| --- | --- | --- | --- |
| Scan + build + write | 92.7 s (90 s at 1M) | 32.4 s | PASS |
| Build peak RSS (information) | n/a | 558.4 MiB | n/a |

Build statistics from `index --stats`:

- `scan_ms`: 30794
- `database_bytes`: 63524666
- `names`: 1030289
- `name_bytes`: 16522382
- `extensions`: 265
- `hidden`: 4494
- `ranges`: size=1030289 mtime=1030289 depth=1030289 childcount=93693 parent=1030286
- `trigram`: 44019 keys, 14393418 postings, 9045 short names, 3 stop-grams, 57573672 B

## Database load

| Metric | Target | Measured | Status |
| --- | --- | --- | --- |
| Read MSDB into memory | 824 ms (800 ms at 1M) | 198 ms | PASS |
| Query-time peak RSS | 400 MiB at 1M | 303.0 MiB | PASS |

## Engine latency

Engine numbers come from `moonsearch-bench`: one database load, then `moonsearch/core/bench` samples the query path in-process with a monotonic clock. The median is shown; the raw JSON has min/max/mean.

| Query | Target | Bitmap median | Scan median | Matches | Status |
| --- | --- | --- | --- | --- | --- |
| `ext:jpg` | 1 ms | 38.4 µs | 50.00 ms | 73 | PASS |
| `ext:jpg size:>1mb` | 5 ms | 347.1 µs | 60.63 ms | 2 | PASS |
| `ext:jpg size:>1mb dm:lastweek` | 8 ms | 3.71 ms | 64.73 ms | 0 | PASS |
| `report` | 20 ms | 80.6 µs | 54.11 ms | 419 | PASS |
| `report pdf` | 40 ms | 284.1 µs | 57.39 ms | 0 | PASS |
| `*.pdf` | 120 ms | 87.73 ms | 82.70 ms | 4 | PASS |
| `source map` | 40 ms | 13.29 ms | 55.28 ms | 2,445 | PASS |
| `count ext:mp4` | 1.0 ms | 38.7 µs | n/a | 25 | PASS |
| empty query, `-n 20` | 1.0 ms | 38.6 µs | 42.1 µs | 1,030,289 | PASS |

## CLI wall time

Each CLI invocation loads the database and formats results, so this column is the user-visible cost, not the engine cost above. Median of 3 runs after one warm-up.

| Command | Target (engine) | Median wall | Min wall | Status |
| --- | --- | --- | --- | --- |
| `search 'ext:jpg'` | 1.0 ms | 232.2 ms | 230.1 ms | n/a (includes load) |
| `search 'ext:jpg size:>1mb'` | 5.0 ms | 226.8 ms | 219.3 ms | n/a (includes load) |
| `search 'ext:jpg size:>1mb dm:lastweek'` | 8.0 ms | 204.0 ms | 202.5 ms | n/a (includes load) |
| `search 'report'` | 20.0 ms | 232.8 ms | 232.7 ms | n/a (includes load) |
| `search 'report pdf'` | 40.0 ms | 204.9 ms | 199.1 ms | n/a (includes load) |
| `search '*.pdf'` | 120.0 ms | 345.2 ms | 320.8 ms | n/a (includes load) |
| `search 'source map'` | 40.0 ms | 252.3 ms | 250.1 ms | n/a (includes load) |
| `count 'ext:mp4'` | 1.0 ms | 222.5 ms | 222.3 ms | n/a (includes load) |
| `search -n 20 ''` | 1.0 ms | 221.4 ms | 219.9 ms | n/a (includes load) |

## Index size

| Section | Bytes |
| --- | --- |
| roots | 209 |
| excludes | 4 |
| names | 2,704,679 |
| folders | 3,185,562 |
| files | 24,351,496 |
| order | 4,121,156 |
| dict | 1,646,568 |
| ranges | 10,049,334 |
| parent-paths | 1,569,369 |
| postings | 15,895,997 |
| checksum | 8 |
| **total** | **63,524,666** |

RANGES field entry counts (values are delta-varint encoded):

| Field | Entries |
| --- | ---: |
| size | 1,030,289 |
| mtime | 1,030,289 |
| depth | 1,030,289 |
| childcount | 93,693 |
| parent | 1,030,286 |

Base (serialized NAMES + entry records): 28.8 MiB. Index extra: 31.7 MiB of the base (1.10×; plan budget 1.5×). Total / base: 2.10×.
Raw NamePool base (name bytes + entry records): 42.0 MiB. Index extra: 18.6 MiB of the base (0.44×; plan budget 1.5×).

## Notes

- Targets are from MIGRATION_PLAN.md section 10.1 and are scaled by entry count for build/load/RSS rows.
- Each engine sample calls `exec_indexed` / `exec_scan_with`, so query compilation is included just as it is in a CLI invocation.
- `report pdf` has no matches in this tree; it still measures two independent trigram groups.
- `dm:lastweek` resolves against the local time zone at run time.
- Re-run with `--rebuild-index` to regenerate the database and the build row.
