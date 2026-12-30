# Display-math lookup and input baseline (#343)

Compared `60d75f15` with `4cfaf22d` on one Mac14,6 running macOS 27.2.1, Swift 6.3.3, arm64 debug, configured at 120 Hz, 2× scale. This is one instrumented run per scenario. Each burst comprises 12 synthetic dispatches at a requested 30 ms cadence. The table reports workspace dispatch duration in milliseconds. With only 12 dispatches, the nearest-rank p95, p99 and maximum coincide. These values describe synthetic dispatch only. Hardware input latency and display presentation remain unmeasured.

## Measurements

| Layout | Position | Input | Before p50 | Before p95/max | After p50 | After p95/max | Owner visits | Math records | Cleanup checks | Repair records |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| adjacent | start | latin | 5.658 | 7.421 | 2.107 | 6.011 | 0 | 0 | 0 | 0 |
| adjacent | start | hangul | 2.069 | 9.417 | 3.800 | 8.393 | 0 | 0 | 0 | 0 |
| adjacent | middle | latin | 720.284 | 739.070 | 20.888 | 22.024 | 2301 | 640 | 7868 | 36036 |
| adjacent | middle | hangul | 1.932 | 730.455 | 1.533 | 21.110 | 980 | 273 | 3372 | 12012 |
| adjacent | end | latin | 2.664 | 5.649 | 4.003 | 6.859 | 0 | 0 | 13000 | 0 |
| adjacent | end | hangul | 0.905 | 2.233 | 2.064 | 6.269 | 0 | 0 | 5000 | 0 |
| sparse | start | latin | 4.040 | 7.634 | 3.580 | 6.523 | 0 | 0 | 0 | 0 |
| sparse | start | hangul | 2.880 | 9.415 | 2.812 | 10.669 | 0 | 0 | 0 | 0 |
| sparse | middle | latin | 3.830 | 11.003 | 3.873 | 9.091 | 702 | 169 | 6725 | 7 |
| sparse | middle | hangul | 2.300 | 14.341 | 2.432 | 10.997 | 428 | 71 | 2594 | 7 |
| sparse | end | latin | 3.323 | 6.243 | 3.648 | 7.554 | 0 | 0 | 13000 | 0 |
| sparse | end | hangul | 1.228 | 2.884 | 2.521 | 7.483 | 0 | 0 | 5000 | 0 |

Counters are cumulative for a burst on the second revision only. The original recorder lacked these fields. The midpoint is immediately before an opening delimiter, so inserting text can trigger structural repair. The end position is in prose after all equations. The index and the cleanup of old layout metadata have separate costs. Native and workspace pairs passed their respective integrity checks, including workspace save/reopen and Undo/Redo. No trace samples were dropped. No graph compile, sampling or bitmap phases were recorded.

## Interpreting the counters

At the synthetic midpoint, the first insert changes a delimiter. The 36,036 repair checks for 12 Latin events show that the delimiter repair path can still cover the contiguous run. Ordinary insertion inside an intact four-line math group in a 480-record fixture required one repair check, down from 959 before the stable-body shortcut. A direct lookup in 1,000 adjacent three-line groups now returns the three owning records instead of the full 3,000. It visits 39 tree nodes on this fixture.

The end-of-document trace exposed 13,000 old-group checks across 13 render passes with no math records in view. Follow-up `7b9890de` uses binary search for each disjoint scope. The regression with 512 groups previously visited 512 old groups for the end position and did 519 checks for both endpoints. The same test now verifies fewer than 100 and 150 checks respectively. When a group is dissolved, replacing the old sorted list still costs a linear pass. The counter includes that pass. The timing table predates this follow-up.

## Reproduction

The source has exactly 230,544 characters and 1,000 three-line blocks. Generate both files in a fresh temporary directory on each revision using the same Python code.

```python
from pathlib import Path

prose = "겨울 저녁의 강가에서 아이는 물결을 바라보았다. " * 3 + "\n"
eq = "$$\ny=x+1\n$$\n"
for shape, body in [("adjacent", eq * 1000), ("sparse", (eq + prose * 2) * 1000)]:
    left = (prose * 3500)[:(230544 - len(body)) // 2 - 1] + "\n"
    source = left + body + (prose * 3500)[:230544 - len(left) - len(body)]
    assert len(source) == 230544
    Path(shape + ".md").write_text(source, encoding="utf-8")
```

From a clean checkout with the fixture directory in `FIXTURES`, run the isolated benchmark.

```sh
for shape in adjacent sparse; do
    scripts/benchmark-editor-input.sh --local-document "$FIXTURES/$shape.md" \
        --positions start,middle,end --traces latin,hangul --timings immediate \
        --repetitions 1 --output "$FIXTURES/$(git rev-parse --short HEAD)-$shape"
done
```
