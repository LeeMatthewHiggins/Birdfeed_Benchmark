import 'dart:ui';

import 'package:benchmark/megasprite/scene.dart';
import 'package:megasprite/megasprite.dart';

/// Nearest-rank percentiles, in microseconds.
Map<String, int> distribution(Iterable<int> values) {
  final sorted = values.toList()..sort();
  if (sorted.isEmpty) return {};
  return {
    for (final p in [50, 95, 99])
      'p$p': sorted[(sorted.length * p / 100).ceil() - 1],
  };
}

/// Matches asynchronous engine timings to the exact measured paint calls.
/// One sample per engine frame. The preceding warm-up establishes the interval.
class Measurements {
  Measurements(this.workload, this.type, this.refreshHz);

  final Workload workload;
  final MegaSpritePainterType type;
  final double refreshHz;
  final _samples = <int, FrameTiming?>{};
  final _intervals = <int>[];
  final _ages = <int>[];
  // Reuse three marks. Timings can arrive in a later batch, out of order.
  final _previous = _FrameMark();
  final _beforeGap = _FrameMark();
  final _afterGap = _FrameMark();
  int _maxIntervalUs = 0;
  int? _warmupFrame;
  FrameTiming? _warmupTiming;
  int? _lastTime;
  int? _lastDraw;
  int _fresh = 0;
  int _blank = 0;
  int _repeats = 0;
  int _skipped = 0;
  int _badCoverage = 0;
  int _drawsWithDrops = 0;
  int _maxPartial = 0;
  int _maxDropped = 0;
  int _maxPeak = 0;
  SpriteCoverage? _worst;
  int? _textureBytes;

  int get length => _samples.length;
  bool get timingsComplete =>
      _samples.isNotEmpty && !_samples.containsValue(null);

  void observe({
    required int frameNumber,
    required int timestampUs,
    required int tick,
    required int? drawn,
    required SpriteMetrics? metrics,
    required bool warmup,
  }) {
    final previous = _lastDraw;
    final start = _lastTime;
    _lastTime = timestampUs;
    if (drawn != null) _lastDraw = drawn;
    if (warmup) {
      _previous.record(frameNumber, tick, drawn);
      _warmupFrame = frameNumber;
      _warmupTiming = null;
      return;
    }
    if (start == null ||
        timestampUs <= start ||
        _samples.containsKey(frameNumber)) {
      throw StateError('Invalid frame boundary. Check platform frame timings.');
    }
    _samples[frameNumber] = null;
    final interval = timestampUs - start;
    _intervals.add(interval);
    // Keep the earliest maximum. Include blanks and repeats as observed,
    // even though the freshness logic retains the last nonblank draw.
    if (interval > _maxIntervalUs) {
      _maxIntervalUs = interval;
      _beforeGap.record(_previous.frameNumber, _previous.tick, _previous.drawn);
      _afterGap.record(frameNumber, tick, drawn);
    }
    _previous.record(frameNumber, tick, drawn);
    if (drawn == null) {
      _blank++;
      return;
    }
    if (drawn > tick || (previous != null && drawn < previous)) {
      throw StateError('Renderer drew out-of-order frame $drawn at tick $tick');
    }
    _ages.add(tick - drawn);
    if (drawn == previous) {
      _repeats++;
      return;
    }
    _fresh++;
    if (previous != null) _skipped += drawn - previous - 1;
    if (type != MegaSpritePainterType.shader) return;
    final coverage = metrics?.coverage;
    if (coverage == null) throw StateError('Missing shader coverage');
    final bytes = metrics!.uploadBytes;
    if (bytes > (_textureBytes ?? 0)) _textureBytes = bytes;
    if (coverage.hasDrops) _drawsWithDrops++;
    if (coverage.partialSprites > _maxPartial) {
      _maxPartial = coverage.partialSprites;
    }
    if (coverage.droppedSprites > _maxDropped) {
      _maxDropped = coverage.droppedSprites;
    }
    if (coverage.peakRequestedPerCell > _maxPeak) {
      _maxPeak = coverage.peakRequestedPerCell;
    }
    if (_worst == null || coverage.affectedSprites > _worst!.affectedSprites) {
      _worst = coverage;
    }
    if (coverage.visibleSprites != workload.count ||
        coverage.submittedSprites != workload.count ||
        coverage.droppedSprites != workload.expectedDrops(type) ||
        coverage.partialSprites != 0) {
      _badCoverage++;
    }
  }

  void receive(List<FrameTiming> batch) {
    for (final timing in batch) {
      if (_samples.containsKey(timing.frameNumber)) {
        _samples[timing.frameNumber] = timing;
      } else if (timing.frameNumber == _warmupFrame) {
        // Context for the first interval only. Exclude from measured samples.
        _warmupTiming = timing;
      }
    }
  }

  Map<String, Object?> result({
    required int repeat,
    required int mismatches,
    required int finalMismatches,
  }) {
    final matched = _samples.values.whereType<FrameTiming>().toList();
    final duration = _intervals.fold(0, (sum, v) => sum + v);
    final budget = 1000000 / refreshHz;
    final expected = workload.expectedDrops(type);
    final expectedPixels = expected * workload.side * workload.side;
    final passed = timingsComplete &&
        _blank == 0 &&
        _fresh > 0 &&
        _badCoverage == 0 &&
        expectedPixels == mismatches &&
        expectedPixels == finalMismatches;
    final eligible = passed &&
        workload != Workload.overflow &&
        _repeats == 0 &&
        _skipped == 0;
    final overBudget = matched
        .where(
          (t) =>
              t.buildDuration.inMicroseconds > budget ||
              t.rasterDuration.inMicroseconds > budget,
        )
        .length;
    // Estimate missed refresh opportunities from the paint intervals. These
    // are independent of repeated draw IDs and actual display presentation.
    int missedSlots(int interval) =>
        interval > 1.5 * budget ? (interval / budget).round() - 1 : 0;
    var longIntervals = 0;
    var estimatedMissedSlots = 0;
    for (final interval in _intervals) {
      final missed = missedSlots(interval);
      if (missed == 0) continue;
      longIntervals++;
      estimatedMissedSlots += missed;
    }
    return {
      'scene': workload.name,
      'repeat': repeat,
      'renderer': type.name,
      'sprites': workload.count,
      'side': workload.side,
      'cell': type == MegaSpritePainterType.shader ? workload.cell : null,
      'frames': length,
      'timedFrames': matched.length,
      'elapsedUs': duration,
      'paintHz': length * 1e6 / duration,
      'freshDrawHz': _fresh * 1e6 / duration,
      'freshDraws': _fresh,
      'blank': _blank,
      'repeated': _repeats,
      'skippedBetweenDraws': _skipped,
      'ageTicks': distribution(_ages),
      'intervalUs': distribution(_intervals),
      'uiUs': distribution(matched.map((t) => t.buildDuration.inMicroseconds)),
      'rasterUs':
          distribution(matched.map((t) => t.rasterDuration.inMicroseconds)),
      'overBudgetFrames': overBudget,
      'longIntervals': longIntervals,
      'maxIntervalUs': _maxIntervalUs,
      'estimatedMissedSlots': estimatedMissedSlots,
      'worstGap': _intervals.isEmpty
          ? null
          : {
              'intervalUs': _maxIntervalUs,
              'estimatedMissedSlots': missedSlots(_maxIntervalUs),
              'before': _beforeGap.describe(
                _beforeGap.frameNumber == _warmupFrame
                    ? _warmupTiming
                    : _samples[_beforeGap.frameNumber],
              ),
              'after': _afterGap.describe(_samples[_afterGap.frameNumber]),
            },
      'uploadBytes': _textureBytes,
      'maxRequestedPerCell': _maxPeak,
      'maxPartialSprites': _maxPartial,
      'maxDroppedSprites': _maxDropped,
      'freshDrawsWithDrops': _drawsWithDrops,
      'unexpectedCoverage': _badCoverage,
      'worstCoverage': _worst?.toJson(),
      'expectedDrops': expected,
      'mismatchedPixels': mismatches,
      'finalMismatchedPixels': finalMismatches,
      'passed': passed,
      'eligible': eligible,
      'cleanCadence': eligible && longIntervals == 0 && overBudget == 0,
    };
  }
}

class _FrameMark {
  late int frameNumber;
  late int tick;
  int? drawn;

  void record(int number, int requested, int? actual) {
    frameNumber = number;
    tick = requested;
    drawn = actual;
  }

  Map<String, int?> describe(FrameTiming? timing) => {
        'frameNumber': frameNumber,
        'tick': tick,
        'drawn': drawn,
        'uiUs': timing?.buildDuration.inMicroseconds,
        'rasterUs': timing?.rasterDuration.inMicroseconds,
        'vsyncOverheadUs': timing?.vsyncOverhead.inMicroseconds,
      };
}
