# Library performance

Run `flutter test --no-pub -r expanded tool/shelf_benchmark_test.dart` from the repository root. The tool creates 1,000 and 10,000 synthetic titles in memory. It does not need a server, real books or a connection to the user's library.

For each size the tool runs recent sorting, a three-term search, duplicate detection and edition suggestions in that order. It prints the elapsed microseconds for each initial call and the median of nine repetitions. Initial calls can reuse data produced by earlier operations. Run in the same Flutter environment when comparing commits. The figures measure catalog logic only. They exclude UI rendering, device storage and network requests.

## Preview 0.36.0

The benchmark also constructs five independent catalogs for each of the two first-use checks. Only the lookup is timed. No sorting, search or duplicate work has touched those rows. The process may have warmed up its code. These checks distinguish reuse of labels from improvements to the first lookup.

The table shows the median of three paired Windows runs with 10,000 synthetic entries. Each pair used the same updated benchmark against the library code from commit `9119428` and the release code. All runs returned 402 search hits and 424 duplicate candidates. Numbers are milliseconds. Background build and preparation work varied during the runs, so treat small differences as noise.

| Operation | Earlier 0.36 | Release |
| --- | ---: | ---: |
| Search on fresh rows | 23.4 | 10.1 |
| Duplicate detection on fresh rows | 265.9 | 32.2 |
| First recent sort | 25.3 | 28.0 |
| First search after sorting | 24.4 | 5.4 |
| Repeated search | 6.0 | 4.1 |
| Repeated duplicate detection | 9.3 | 5.7 |

The shelf checks individual title and author strings before building extra search fields. Duplicate detection uses the existing name rules with a fast path for Latin-1 and common punctuation. Other scripts use the Unicode matcher. Exact keys remain separate from suggested edition families. A matching independent copy flags all members of a linked group, regardless of shelf order.

## Earlier Windows development run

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
