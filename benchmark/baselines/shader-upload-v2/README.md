# One texel per sprite reference

On a 100,000-sprite grid the new encoder cut the peak payload from **1,260,288 to 421,632 bytes** (66.5%). Median time to encode and receive a Flutter image fell from **1.31 ms to 1.07 ms** (18%). This saves about 0.24 ms of an 8.33 ms frame period. Image readiness includes asynchronous work and can overlap drawing.

**Both versions averaged 119.70 fresh draws/s in the paired foreground runs.** Both drew 1,200 consecutive generations with full sprite coverage. Each had a single 33.33 ms gap, so both missed the strict 120 Hz target.

The control is the [original batch encoder](https://github.com/LeeMatthewHiggins/megasprite/commit/1e1fedd759efbe56b3cf6208e5ac952926a26f22). The [selected implementation](https://github.com/LeeMatthewHiggins/megasprite/commit/c77ab2329566d6f14e4ded9c969a5f5857c04c48) checks for shared sizes while packing. Both use one variable-height image per generation. The [previous round](../shader-upload/README.md) covers the earlier list renderer and the introduction of reusable batches.

## What we timed

A 512 × 288 logical viewport contains 100,000 moving, disjoint opaque 1 × 1 sprites. Every tick updates every slot. The grid has 576 cells of side 16, a peak of 182 retained references per cell and one count row. With one texel per slot the payload is 576 × 183 × 4 bytes. Upload size describes the encoded bytes sent to Flutter. Actual GPU traffic may differ.

- **Control** stores destination position and size, atlas origin, source size and flags in three texels.
- **Two** pre-scans for uniform, unrotated source sizes and passes the size as a shader uniform. Atlas origins still have 16 bits per axis.
- **One** also checks for shared destination size and atlas origins within 0–255 per axis. A single RGBA texel then holds cell-relative XY and atlas XY.
- **Fused** validates those conditions while writing. A mismatch restarts with two or three texels. The next tick checks the previously incompatible slot first. Mixed source sizes, rotation and list input retain the full format. This is the version shipped in the PR.

## Upload cost, independent of display rate

Each cell shows two independent passes in microseconds. The [stage distributions](isolation.json) include p99. A temporary profile build ran all four encoder versions on the same batch at each tick, rotating which went first. Each pass warmed up for 32 ticks and measured 600. The timer starts before encoding, splits after encoding and ends when the real upload future returns an image. Scene updates, disposal and coverage verification are outside the timer. No canvas draw occurs. Percentiles are calculated separately for each stage and total.

| Encoder | Peak bytes | Encode p50 | Image ready after encode p50 | Combined p50 | Combined p95 |
|---|---:|---:|---:|---:|---:|
| Control | 1,260,288 | 1,047 / 1,049 | 282 / 278 | 1,313 / 1,310 | 1,409 / 1,393 |
| Two | 840,960 | 1,015 / 1,023 | 214 / 213 | 1,219 / 1,224 | 1,301 / 1,287 |
| One | 421,632 | 1,074 / 1,081 | 134 / 130 | 1,208 / 1,210 | 1,315 / 1,300 |
| Fused | 421,632 | 931 / 936 | 147 / 145 | 1,074 / 1,075 | 1,141 / 1,127 |

The one-texel pre-scan made the image ready sooner, but it increased encoding time. Combining the check with writing saved another 134–135 µs on the median combined time. The standalone probe in the [runbook](../../README.md) measures one checkout at a time. A [standalone check of the final build](standalone-fused.json) measured combined medians of 1,095 and 1,082 µs. The intermediate encoders were experimental builds. Only the selected adaptive encoder is in the final library.

## Frame cadence

All captures used macOS 15.6, M3 Pro, Flutter 3.44.4, Skia profile mode, DPR 2, 120 Hz and seed 42. Each renderer has two passes of 30 warm-up paints and 600 scored paints. The second pass reverses the renderer order. Rates pool fresh draws by elapsed time. The strict gate checks each shader pass individually. A repeated generation, a skipped ID, one interval over 12.5 ms or a UI or raster duration over 8.33 ms fails the gate. A clean run also requires full coverage, matching pixels and at least 119.5 fresh draws/s per pass.

### Grid only

All four builds drew 1,200 consecutive shader generations with no repeated, skipped or blank draws and no stage overruns. Each had one long paint interval near the end of the second pass, so all four failed the strict gate. The preceding frame had 20.6–27.2 ms of vsync overhead. The extra periods are estimates from paint timestamps. Flutter does not report physical frame presentation here.

| Capture | Shader fresh/s | Longest interval | Estimated missed refreshes | Atlas fresh/s by pass |
|---|---:|---:|---:|---:|
| [Control](grid-control.json) | 119.80 | 25.00 ms | 2 | 119.21 / 120.00 |
| [Two](grid-two.json) | 119.70 | 33.33 ms | 3 | 119.40 / 120.00 |
| [One](grid-one.json) | 119.80 | 25.00 ms | 2 | 119.21 / 120.00 |
| [Fused](grid-fused.json) | 119.70 | 33.33 ms | 3 | 119.60 / 120.00 |

### Full suite

These rows report just the 100k trials in the longer scatter, grid and overflow suite. A pause in the first control's 10k scatter trial led to bringing its window forward manually. Subsequent trials showed a large slowdown in the unchanged Atlas path. Running the very same two-texel binary twice also gave markedly different results. These initial runs cannot establish a sustained frame-rate improvement from changing the upload format.

| Capture | Shader fresh/s | Repeats | Skips | Long gaps | Estimated missed refreshes | Over budget | Atlas fresh/s by pass |
|---|---:|---:|---:|---:|---:|---:|---:|
| [Control](control.json) | 120.00 | 0 | 0 | 0 | 0 | 0 | 119.30 / 120.00 |
| [Two](two.json) | 73.73 | 405 | 404 | 76 | 94 | 381 | 120.10 / 35.82 |
| [Two, same build](two-repeat.json) | 118.20 | 17 | 17 | 1 | 1 | 5 | 120.06 / 43.50 |
| [One](one.json) | 107.34 | 102 | 101 | 26 | 28 | 78 | 120.00 / 48.45 |
| [Fused](fused.json) | 113.70 | 45 | 46 | 19 | 19 | 30 | 120.00 / 48.52 |

### Full suite with activation requested at launch

| Capture | Shader fresh/s | Repeats | Skips | Long gaps | Estimated missed refreshes | Over budget | Atlas fresh/s by pass |
|---|---:|---:|---:|---:|---:|---:|---:|
| [Control](active-control.json) | 119.70 | 0 | 0 | 1 | 3 | 0 | 120.00 / 120.00 |
| [Fused](active-fused.json) | 119.70 | 0 | 0 | 1 | 3 | 0 | 120.00 / 120.00 |

Each first pass averaged 119.40 fresh draws/s and had one 33.33 ms paint interval. Each second pass sustained 120.00 across 600 measured paints with clean cadence. The control and fused first passes recorded 26.10 and 29.21 ms of vsync overhead respectively on the frame before the gap. UI and raster durations for those frames were 2.00 / 0.26 ms and 2.19 / 0.24 ms. The paired runs show the same missed deadline pattern and no evidence that smaller uploads eliminate it. The timing data alone cannot establish why the delay occurred.

UI p95 was 3.23 / 3.21 ms for the control and 3.25 / 3.30 ms for the fused encoder. Raster p95 was 0.23 / 0.25 ms and 0.20 / 0.22 ms respectively. The isolated latency gain did not translate into a measurable frame-rate gain here. A useful next measurement is a platform scheduling trace around the delayed vsync callback.

## Correctness and limits

All grid captures passed the pixel controls on the first and last requested ticks. Every fresh grid shader draw reported all 100,000 sprites fully retained, with zero partial or dropped sprites. Independent headless tests checked 100,000 disjoint 2 × 2 tiles on both renderers. The deliberate overflow still detected 769 missing sprites and 3,076 incorrect pixels. The timed loop verifies coverage and generation IDs without per-frame pixel readback. A fresh asynchronous draw normally trails the request by one tick.

These results describe Flutter canvas submissions for this opaque grid on one machine. Larger tiles, heterogeneous batches, heavy overlap, transparent layers, other backends and SDF effects need their own measurements. The per-cell limit remains 255.

## Reproduce

Use the [runbook](../../README.md) with the sibling renderer checked out at the control or selected commit. Save each output before switching revisions. The reports retain source hashes from the experiment, including uncommitted variants based on the control revision. The grid-only and activated comparisons used disposable paired checkouts to exclude unrelated local changes. The activated launch requests focus once, so leave the window visible.

From the benchmark directory, compare the saved captures with matching settings.

```sh
python3 tool/compare_megasprite.py baselines/shader-upload-v2/grid-{control,two,one,fused}.json
python3 tool/compare_megasprite.py baselines/shader-upload-v2/active-{control,fused}.json
python3 tool/compare_megasprite.py baselines/shader-upload-v2/{control,two,two-repeat,one,fused}.json
```
