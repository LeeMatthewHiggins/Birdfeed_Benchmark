# MegaSprite baselines

The benchmark app depends on the sibling checkout at `../../megasprite`. Keep both repositories side by side. This suite needs the local SpriteBatch API and the matching bundled shader.

```text
birdfeed/
  birdfeed_benchmark/benchmark/
  megasprite/
```

## Repeat a profile run on macOS

From this directory, run the following command with Python 3, Flutter and the macOS Flutter toolchain installed.

```sh
python3 tool/run_megasprite.py
```

The launcher verifies the resolved package path, runs the pixel controls, prepares the existing Rive dependency, builds the profile app, opens a benchmark window and saves `build/megasprite-baseline.json`. The window closes automatically. Keep the window visible, on the same display, and leave the machine idle. The initial [M3 Pro baseline](baselines/macos-m3-pro.json) includes the toolchain, hardware, content fingerprints and git revisions. Use a new output path when comparing changes.

```sh
python3 tool/run_megasprite.py --output build/list.json
python3 tool/run_megasprite.py --shader-batch --output build/batch.json
python3 tool/run_megasprite.py --shader-batch --frames 600 --require-clean-100k --output build/sustained.json
python3 tool/compare_megasprite.py baselines/shader-upload/reference.json build/list.json build/batch.json build/sustained.json
python3 tool/run_megasprite.py --shader-batch --grid-only --frames 600 --require-clean-100k --output build/grid.json
python3 tool/run_megasprite.py --shader-batch --activate --frames 600 --require-clean-100k --output build/foreground.json
python3 tool/run_megasprite.py --frames 12 --warmup 5 --repeats 1 --output build/smoke.json
flutter test
```

The comparison command prints a Markdown table of 100k shader rates, relative speed, frame losses and peak upload size. It checks hardware, Flutter, display, replay settings and controls before comparing each candidate. Different frame and repeat counts are allowed for longer checks. Compare counts in proportion to the number of measured paints.

Use `--grid-only` to time just the 100k scene with both renderers. Headless checks still cover overflow. Use `--activate` to ask macOS to bring the benchmark window to the front once at startup. It does not enforce focus. The comparison tool requires matching scene selection and activation settings.

Use short runs to check the setup. Use the default 30 warm-up frames, 120 measured frames, two repeats and seed 42 for comparisons. The second repeat switches which renderer runs first. Compare results only when the workload, viewport, display scale and rate, Flutter backend, build mode and hardware agree. Run several times when differences are small.

## Shader upload experiments

See the [compact batch experiments](baselines/shader-upload-v2/README.md) and [initial batch comparison](baselines/shader-upload/README.md). The default still constructs immutable sprites for both painters. With `--shader-batch`, shader trials update a fixed-size `SpriteBatch` at every tick. Atlas always takes the list path. The position formula, tick sequence, colors, sprite count and cell sizes stay the same. The report identifies each row with `submission` and records the top-level `shaderBatch` setting.

Use `--require-clean-100k` for a performance regression check on a 120 Hz display. In addition to passing all suite controls, every 100k shader repeat must have `cleanCadence` and reach 119.5 fresh draws/s or higher. The display must also report at least 119.5 Hz. The half-Hz tolerance allows for timestamp rounding and fractional refresh rates. A single repeated or skipped ID, long interval or stage overrun still fails the check. The launcher saves a valid report before returning a nonzero result on a performance miss.

### Measure upload cost without vsync

Run the launcher once to set up dependencies and check pixels. Then, from this directory, build and run the probe against the same local package.

```sh
flutter build macos --profile --no-pub -t tool/measure_upload.dart
build/macos/Build/Products/Profile/benchmark.app/Contents/MacOS/benchmark
```

The probe prints JSON for two passes of 32 warm-up ticks and 600 measured ticks each. It verifies coverage on each tick. `encodeUs` covers binning and packing. `imageReadyUs` runs from the end of encoding until Flutter returns the decoded image. `totalUs` times both together. Each field reports p50, p95 and p99. The probe excludes scene updates and canvas drawing, so use the frame suite to test cadence and rendering. Run it on each checkout using the same machine and SDK.

## Initial macOS results

These are fresh canvas draws per second, pooled by elapsed time over both passes on an Apple M3 Pro with a 120 Hz display, DPR 2 and Flutter 3.44.4 in profile mode. The 100k shader result includes time spent waiting for uploads. The 8 × 8 scatter runs are close to the display limit, where small timing differences carry little information.

| Scene | Atlas | Shader | Repeated shader paints |
|---|---:|---:|---:|
| 2k scatter | 117.1 | 120.0 | 0 / 240 |
| 10k scatter | 120.0 | 120.3 | 0 / 240 |
| 100k grid | 120.0 | 34.2 | 119 / 240 |

No normal scene lost a sprite to cell capacity. The 100k shader issued 67.8 paints per second, including repeats. Its fresh result fails the eligibility check. Atlas exceeded the 8.33 ms stage budget on 59 of 240 grid frames. A fresh draw rate near the display frequency does not establish smooth presentation. Each overflow trial detected precisely 769 missing shader sprites and zero missing Atlas pixels.

## Interactive use

Run `flutter run --profile -d macos`, open **MegaSprite** and choose **Run baselines**. The suite creates its own atlas. **Copy JSON** copies the app measurements. The command line adds local path verification, independent tests and source metadata.

The live tab still accepts an image or atlas ZIP. Its motion and sprite selection reset deterministically. **Grid** adds occupancy details. An overflow warning appears even with the grid off. It shows the worst affected fresh draw in each 250 ms interval. The live FPS counter includes time waiting for the shader to publish a new generation. Use the fixed suite for comparisons because the live view also updates ECS entities and draws overlays.

## Scenes

Each timed paint advances one replay tick in a fixed 512 × 288 logical viewport. Both paths include the full scene update and input writes. There is no art download, file picker, simulation clock, debug grid or FPS graph in the timed loop.

| Scene | Input | Shader cell | Expected result |
|---|---|---:|---|
| scatter2k | 2,000 moving 8 × 8 sprites | 32 | Full coverage |
| scatter10k | 10,000 moving 8 × 8 sprites | 32 | Full coverage |
| grid100k | 100,000 scrolling 1 × 1 sprites | 16 | Full coverage |
| overflow | 1,024 disjoint 2 × 2 sprites in one cell | 64 | Atlas keeps all. Shader loses 769 sprites, or 3,076 pixels, with the current cap. |

The overflow scene deliberately exceeds 255 entries. It must reproduce the expected loss to pass its control and is always excluded from speed comparisons. When the capacity policy changes, update this expectation and the regression test together.

## How to read the JSON

- **Correctness** — Every trial renders tick zero and the final requested tick offscreen at logical resolution. The latter waits for the outstanding upload and requests the exact tick again if needed. These checks report `mismatchedPixels` and `finalMismatchedPixels` respectively. An independent opaque reference counts pixel mismatches. The separate headless tests verify every pixel for 100,000 tiles with Atlas and both shader inputs and identify the exact missing IDs in the overflow control. No readback occurs in the timed loop. Scatter sprites share a color, so overlap can hide missing pixels. Per-draw bin counters complement the pixel check.
- **Coverage** — Shader counts track every on-screen submission, including earlier occupants of full cells. A partial sprite survived in some required cells. A dropped sprite survived in none. One sprite may require several cell references. The two maxima are independent. `worstCoverage` is the single fresh draw with the greatest affected count. Atlas has no spatial grid, so it has no per-cell coverage snapshot. The pixel controls apply to both paths.
- **Freshness** — `paintHz` counts measured paint calls per elapsed second. `freshDrawHz` counts changes in the frame ID actually bound for drawing. Repeated textures, skips between observed IDs, blank frames and draw age in ticks are separate. An asynchronous shader draw normally trails its request by a tick. These measurements describe canvas submissions. They cannot establish physical display presentation.
- **Timing** — Flutter frame numbers join the measured paints to batched UI and raster timings. Values ending in `Us` use microseconds and nearest-rank percentiles. `overBudgetFrames` counts frames where either stage exceeds one display period. `longIntervals` counts gaps above 1.5 periods. For each long gap, `estimatedMissedSlots` adds the nearest number of refresh periods minus one. `maxIntervalUs` and `worstGap` describe the longest interval and both neighboring frames, including the requested and drawn IDs, UI, raster and vsync overhead. The final warm-up frame can supply context without being scored. These estimates can overlap with repeats and overruns. Raster duration can exclude GPU work. `uploadBytes` is the largest RGBA data texture payload in bytes among fresh draws. The static atlas is excluded. Actual hardware traffic may differ.
- **Checks** — Missing timings, blank draws, no fresh draws, unexpected sprite loss or a mismatched control fail the run. The launcher returns nonzero on failure. `eligible` also excludes repeated or skipped generations and the overflow control. `cleanCadence` further requires zero stage overruns and zero long intervals. Use `freshDrawHz` and the age and timing distributions to diagnose those cases. A run can meet the pixel checks and still skip updates.

These opaque, integer-aligned controls do not cover transparency, general layer ordering, arbitrary transforms, trim or SDF effects. The current shader embeds counts in row zero of the same texture as the sprite data. Historical reports before the batch experiment use list input. Before the final list and batch profiles, the suite checked tick zero only.
