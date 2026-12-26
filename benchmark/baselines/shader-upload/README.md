# Shader uploads at 100,000 sprites

The reusable batch reached 120.00 fresh draws/s in both 120-frame passes. The unchanged list input reached 117.50 across both passes. It repeated five draws. The [original baseline](../macos-m3-pro.json) measured 34.2 fresh draws/s. A new run with the same source fingerprints measured 33.96.

**Two independent longer runs each measured 119.80 fresh draws/s.** Every one of the 2,400 measured shader draws had a new consecutive ID and full sprite coverage. Both runs missed the strict target. In each run the first pass had one long interval and took 5.01665 s for 600 paints. The second pass took 4.99998 s with no long intervals. Both first passes followed the 100k Atlas trial. The order is worth investigating, but these measurements do not establish a cause.

Neither long shader run had a UI or raster stage over 8.33 ms. Across all four passes the individual UI p95 values ranged from 3.01 to 3.13 ms. Raster p95 ranged from 0.34 to 0.40 ms. Draw age p99 was one tick throughout.

## Workload and results

These are Flutter 3.44.4 macOS profile runs on an Apple M3 Pro with Skia, a 120 Hz display and DPR 2. The scene scrolls 100,000 opaque 1 × 1 sprites on a 512 × 288 logical canvas, with 16-pixel cells. Each tick updates positions, writes inputs and requests a draw. Each accepted shader update bins sprites and encodes a texture. The asynchronous painter reuses a completed generation if the next one is still uploading. Repeated generations do not count toward throughput.

Each row links to its complete capture. Fresh/s is total fresh draws divided by total elapsed seconds. Passes show individual rates. Each pass warms up for 30 paints and uses seed 42. The second pass reverses the renderer order. Atlas uses the original list path throughout. Long gaps exceed 12.5 ms. Over budget counts frames where either Flutter stage exceeded 8.33 ms. The two counters can overlap.

| Shader experiment | Fresh/s | Pass 1 / 2 | Fresh / paints | Repeats | Skips | Long gaps | Over budget | Peak bytes | Atlas fresh/s |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| [Replayed baseline](reference.json) | 33.96 | 34.1 / 33.8 | 120 / 240 | 120 | 120 | 121 | 120 | 2,361,600 | 120.00 |
| [Read original sprites directly](direct.json) | 60.74 | 60.0 / 61.5 | 123 / 240 | 117 | 118 | 3 | 90 | 2,361,600 | 120.00 |
| [Pack during binning](fused.json) | 65.95 | 70.0 / 62.0 | 133 / 240 | 107 | 106 | 2 | 79 | 2,361,600 | 120.00 |
| [One variable-height texture](compact.json) | 56.39 | 53.9 / 59.1 | 125 / 240 | 115 | 115 | 26 | 102 | 1,260,288 | 117.07 |
| [Single-cell fast path](fast.json) | 100.50 | 84.0 / 117.0 | 201 / 240 | 39 | 41 | 0 | 17 | 1,260,288 | 120.00 |
| [First reusable batch](batch.json) | 120.00 | 120.0 / 120.0 | 240 / 240 | 0 | 0 | 0 | 0 | 1,260,288 | 120.00 |
| [Final shader, list](list.json) | 117.50 | 118.0 / 117.0 | 235 / 240 | 5 | 5 | 0 | 3 | 1,260,288 | 120.00 |
| [Final shader, batch](final-batch.json) | 120.00 | 120.0 / 120.0 | 240 / 240 | 0 | 0 | 0 | 0 | 1,260,288 | 120.00 |
| [Final batch, 600 per pass](sustained.json) | 119.80 | 119.6 / 120.0 | 1,200 / 1,200 | 0 | 0 | 1 | 0 | 1,260,288 | 120.00 |
| [Repeat, 600 per pass](repeat.json) | 119.80 | 119.6 / 120.0 | 1,200 / 1,200 | 0 | 0 | 1 | 0 | 1,260,288 | 119.80 |

## What changed

1. The original encoder allocated an extra `SpriteData` per visible submission. Reading the submitted sprite directly removed that copy. A second experiment wrote three 32-bit RGBA words while binning, eliminating the per-cell index traversal.
2. The compact texture has one column per grid cell. Row zero holds retained counts. Every subsequent group of three rows holds one sprite slot. At a peak of 182 references per cell the upload is 576 × 547 × 4 bytes, 46.6% smaller than the previous pair. The first compact run slowed down, including the unchanged Atlas control. The reduction in payload is certain. Its isolated timing effect is inconclusive.
3. Sprites contained within one cell can reserve a slot without clipping or visiting a range of cells. Spanning and clipped sprites still use the full traversal. Both paths count demand beyond the 255-slot limit.
4. The batch experiment replaced 100,000 new destination rectangles and sprite objects per tick with indexed writes into reusable buffers. It updates every slot every tick, using the same atlas sources and position formula. The list remains the default. Batch timings include these writes and measure a different input API.
5. The final shader uses local fragment coordinates, checks bounds before fetching the two atlas metadata texels and reads counts from the same image. The final list and batch reports have matching source fingerprints. Their UI p95 values were 7.28 / 7.12 ms and 2.89 / 2.89 ms respectively. Short runs varied, especially with the list. These are end-to-end measurements. They do not isolate GPU upload duration.

## Checks and limits

Every grid trial had zero dropped or partial sprites and zero wrong pixels in its offscreen control. The headless checkerboard test separately checks every pixel in 100,000 disjoint 2 × 2 tiles. The overflow control intentionally loses 769 shader sprites, or 3,076 pixels, per check. It is excluded from performance claims. Earlier captures check tick zero. The final list, batch and sustained runs also check the last requested tick. Timed draws carry immutable coverage and generation IDs without per-frame pixel readback.

A clean batch draw trails the request by one tick. A clean run means consecutive fresh canvas draws, full coverage, matching controls and no observed stage overruns or long paint intervals. Flutter timings cannot prove physical display presentation. Results are specific to this grid and backend. Larger sprites, transparent stacks, SDF effects and different devices need their own measurements.

## Reproduce the final comparison

From the benchmark app directory run these commands with the same display settings. Review [the runbook](../../README.md) for counter definitions and the strict threshold.

```sh
python3 tool/run_megasprite.py --output build/list.json
python3 tool/run_megasprite.py --shader-batch --require-clean-100k --output build/batch.json
python3 tool/run_megasprite.py --shader-batch --frames 600 --require-clean-100k --output build/sustained.json
```

Intermediate builds were measured in sequence. The reports preserve their source hashes and per-pass results. Only the final list and batch implementations are selectable in the current build.
