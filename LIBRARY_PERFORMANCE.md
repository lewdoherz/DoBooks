# Library performance

Run `flutter test --no-pub -r expanded tool/shelf_benchmark_test.dart` from the repository root. The tool creates 1,000 and 10,000 synthetic titles in memory. It does not need a server, real books or a connection to the user's library.

For each size the tool runs recent sorting, a three-term search, duplicate detection and edition suggestions in that order. It prints the elapsed microseconds for each initial call and the median of nine repetitions. Initial calls can reuse data produced by earlier operations. Run in the same Flutter environment when comparing commits. The figures measure catalog logic only. They exclude UI rendering, device storage and network requests.

## Windows development run

The table compares the 0.35.0 preview with the first 0.36 changes on the same workstation using 10,000 titles. Values are milliseconds.

| Operation | First, 0.35 | First, revised | Median, 0.35 | Median, revised |
| --- | ---: | ---: | ---: | ---: |
| Recent sort | 143.1 | 13.4 | 134.5 | 7.5 |
| Three-term search | 15.1 | 24.5 | 14.7 | 3.7 |
| Duplicate detection | 203.8 | 213.1 | 198.2 | 4.4 |
| Related editions | 507.4 | 84.4 | 501.3 | 1.1 |

The first search and duplicate check took longer while building cached labels. Repeated operations benefited from reusing those strings. The tests check the results and leave timing thresholds out of CI because host load varies.

## Correctness checks

Run `flutter test --no-pub test/large_shelf_test.dart` for edits, duplicate detection, edition families and a temporary 130-book online catalog with sparse settings. The test exercises migration of legacy progress and changes between reloads. The directory index stays in memory only for the current refresh. If enumeration fails, per-file reads remain available.
