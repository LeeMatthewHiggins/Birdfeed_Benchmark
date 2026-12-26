import 'dart:ui';

import 'package:benchmark/megasprite/measurements.dart';
import 'package:benchmark/megasprite/scene.dart';
import 'package:benchmark/services/fps_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:megasprite/megasprite.dart';

FrameTiming timing(int number, {int buildStart = 0, int rasterFinish = 3500}) =>
    FrameTiming(
      frameNumber: number,
      vsyncStart: 0,
      buildStart: buildStart,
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
    expect(result(12500, 3500)['cleanCadence'], isTrue);
    expect(result(12500, 3500)['estimatedMissedSlots'], 0);
    expect(result(12501, 3500)['estimatedMissedSlots'], 1);
    expect(result(16667, 3500)['eligible'], isTrue);
    expect(result(16667, 3500)['cleanCadence'], isFalse);
    expect(result(8333, 11000)['cleanCadence'], isFalse);
  });

  group('Worst paint interval', () {
    late Measurements m;

    setUp(() {
      m = Measurements(Workload.grid100k, MegaSpritePainterType.atlas, 100);
    });

    void paint(
      int frame,
      int time,
      int tick,
      int? drawn, {
      bool warmup = false,
    }) {
      m.observe(
        frameNumber: frame,
        timestampUs: time,
        tick: tick,
        drawn: drawn,
        metrics: null,
        warmup: warmup,
      );
    }

    Map<String, Object?> report() =>
        m.result(repeat: 1, mismatches: 0, finalMismatches: 0);

    test('keeps the first maximum and joins timings by frame number', () {
      paint(90, 0, 7, 6, warmup: true);
      paint(101, 10000, 8, 7);
      paint(114, 40000, 9, 8);
      paint(118, 77000, 10, 8);
      paint(137, 114000, 11, 10);
      m
        ..receive([timing(118, buildStart: 250), timing(115), timing(137)])
        ..receive([
          timing(101),
          timing(114, buildStart: 100, rasterFinish: 8000),
        ]);

      final result = report();
      expect(result['longIntervals'], 3);
      expect(result['estimatedMissedSlots'], 8);
      expect(result['maxIntervalUs'], 37000);
      expect(result['worstGap'], {
        'intervalUs': 37000,
        'estimatedMissedSlots': 3,
        'before': {
          'frameNumber': 114,
          'tick': 9,
          'drawn': 8,
          'uiUs': 900,
          'rasterUs': 6500,
          'vsyncOverheadUs': 100,
        },
        'after': {
          'frameNumber': 118,
          'tick': 10,
          'drawn': 8,
          'uiUs': 750,
          'rasterUs': 2000,
          'vsyncOverheadUs': 250,
        },
      });
      expect(result['eligible'], isFalse);
    });

    test('uses warm-up timing as context without scoring it', () {
      paint(7, 0, 1, 1, warmup: true);
      m.receive([timing(7, rasterFinish: 81500)]);
      paint(9, 40000, 2, 2);
      m.receive([timing(9)]);
      expect(m.timingsComplete, isTrue);
      final result = report();
      final gap = result['worstGap']! as Map<String, Object?>;
      final before = gap['before']! as Map<String, int?>;
      expect(before['frameNumber'], 7);
      expect(before['rasterUs'], 80000);
      expect(result['timedFrames'], 1);
      expect(result['overBudgetFrames'], 0);
      expect(result['eligible'], isTrue);
      expect(result['cleanCadence'], isFalse);
    });

    test('blank draw IDs and missing timings stay null', () {
      paint(7, 0, 1, 1, warmup: true);
      paint(9, 10000, 2, null);
      paint(12, 40000, 3, 3);
      m.receive([timing(7), timing(12)]);
      final result = report();
      final gap = result['worstGap']! as Map<String, Object?>;
      final before = gap['before']! as Map<String, int?>;
      expect(before['frameNumber'], 9);
      expect(before['drawn'], isNull);
      expect(before['uiUs'], isNull);
      expect(before['rasterUs'], isNull);
      expect(before['vsyncOverheadUs'], isNull);
      expect(result['passed'], isFalse);
    });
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
