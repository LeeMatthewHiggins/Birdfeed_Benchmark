import 'dart:ui';

import 'package:benchmark/megasprite/measurements.dart';
import 'package:benchmark/megasprite/scene.dart';
import 'package:benchmark/services/fps_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:megasprite/megasprite.dart';

FrameTiming timing(int number, {int rasterFinish = 3500}) => FrameTiming(
      frameNumber: number,
      vsyncStart: 0,
      buildStart: 0,
      buildFinish: 1000,
      rasterStart: 1500,
      rasterFinish: rasterFinish,
      rasterFinishWallTime: rasterFinish,
    );

void main() {
  test('Scene replay does not depend on previous frames or timing', () {
    final a = ReplayScene(Workload.scatter2k, 42)
      ..seek(300)
      ..seek(5);
    final b = ReplayScene(Workload.scatter2k, 42)..seek(5);
    expect(a.sprites.map((s) => s.rect), b.sprites.map((s) => s.rect));
    b.seek(6);
    expect(a.sprites.first.rect, isNot(b.sprites.first.rect));
    for (final s in a.sprites) {
      expect(s.rect.intersect(Offset.zero & viewport), s.rect);
    }
  });

  test('Mean FPS uses elapsed time and includes long stalls', () {
    final tracker = FpsTracker()
      ..recordFrame(0.01)
      ..recordFrame(0.03);
    expect(tracker.averageFps, 50);
    expect(tracker.currentFps, 50);
    tracker.recordFrame(0.26);
    expect(tracker.averageFps, closeTo(10, 0.001));
    tracker.reset();
    expect(tracker.averageFps, 0);
  });

  test('Only measured frame IDs contribute, stale draws cannot qualify', () {
    final m = Measurements(Workload.scatter2k, MegaSpritePainterType.atlas, 60);
    void draw(int id, int micros, int? drawn) => m.observe(
          frameNumber: id,
          timestampUs: micros,
          tick: id,
          drawn: drawn,
          metrics: null,
          warmup: id == 5,
        );
    draw(5, 0, 4);
    draw(6, 10000, 5);
    draw(7, 40000, 5);
    draw(8, 60000, 7);
    m.receive([timing(5), timing(8), timing(7), timing(99)]);
    expect(m.timingsComplete, isFalse);
    expect(
      m.result(repeat: 1, mismatches: 0, finalMismatches: 0)['passed'],
      isFalse,
    );
    m.receive([timing(6)]);
    final report = m.result(repeat: 1, mismatches: 0, finalMismatches: 0);
    expect(report['timedFrames'], 3);
    expect(report['paintHz'], 50);
    expect(report['freshDrawHz'], closeTo(33.33, 0.01));
    expect(report['repeated'], 1);
    expect(report['skippedBetweenDraws'], 1);
    expect(report['intervalUs'], {'p50': 20000, 'p95': 30000, 'p99': 30000});
    expect(report['longIntervals'], 1);
    expect(report['eligible'], isFalse);
    expect(
      m.result(repeat: 1, mismatches: 0, finalMismatches: 1)['passed'],
      isFalse,
    );
    expect(
      m.result(repeat: 1, mismatches: 1, finalMismatches: 0)['passed'],
      isFalse,
    );
  });

  test('A fresh draw can miss the display deadline', () {
    Map<String, Object?> result(int interval, int finish) {
      final m =
          Measurements(Workload.grid100k, MegaSpritePainterType.atlas, 120);
      for (var id = 1; id <= 2; id++) {
        m.observe(
          frameNumber: id,
          timestampUs: id * interval,
          tick: id,
          drawn: id,
          metrics: null,
          warmup: id == 1,
        );
      }
      m.receive([timing(2, rasterFinish: finish)]);
      return m.result(repeat: 1, mismatches: 0, finalMismatches: 0);
    }

    expect(result(8333, 3500)['cleanCadence'], isTrue);
    expect(result(16667, 3500)['eligible'], isTrue);
    expect(result(16667, 3500)['cleanCadence'], isFalse);
    expect(result(8333, 11000)['cleanCadence'], isFalse);
  });

  test('Even a single partial sprite fails a normal run', () {
    final m =
        Measurements(Workload.scatter2k, MegaSpritePainterType.shader, 60);
    const coverage = SpriteCoverage(
      invalidSprites: 0,
      offscreenSprites: 0,
      completeSprites: 1999,
      partialSprites: 1,
      droppedSprites: 0,
      requestedReferences: 2001,
      retainedReferences: 2000,
      overflowedCells: 1,
      peakRequestedPerCell: 256,
    );
    const metrics = SpriteMetrics(
      avgSpritesPerCell: 100,
      maxSpritesPerCell: 255,
      positionTextureWidth: 1024,
      positionTextureHeight: 20,
      gridColumns: 5,
      gridRows: 4,
      cellCounts: [],
      coverage: coverage,
    );
    for (var id = 1; id <= 2; id++) {
      m.observe(
        frameNumber: id,
        timestampUs: id * 16667,
        tick: id,
        drawn: id - 1,
        metrics: metrics,
        warmup: id == 1,
      );
    }
    m.receive([timing(2)]);
    final result = m.result(repeat: 1, mismatches: 0, finalMismatches: 0);
    expect(result['maxPartialSprites'], 1);
    expect(result['passed'], isFalse);
    expect(result['eligible'], isFalse);
  });
}
