// This probe deliberately times the local renderer's private upload stages.
// ignore_for_file: implementation_imports
import 'dart:convert';
import 'dart:io';

import 'package:benchmark/megasprite/measurements.dart';
import 'package:benchmark/megasprite/scene.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:megasprite/megasprite.dart';
import 'package:megasprite/src/cell_binner.dart';
import 'package:megasprite/src/texture_buffer.dart';
import 'package:megasprite/src/texture_encoder.dart';

const _warmup = 32;
const _ticks = 600;
const _seed = 42;

void main() {
  runApp(const SizedBox());
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    try {
      if (!kProfileMode) throw StateError('Build this probe in profile mode');
      final results = [await _measure(), await _measure()];
      final report = {
        'workload': Workload.grid100k.name,
        'seed': _seed,
        'warmup': _warmup,
        'measuredTicks': _ticks,
        'runs': results,
      };
      stdout.writeln(jsonEncode(report));
      await stdout.flush();
      exit(0);
    } on Object catch (error, stack) {
      stderr.writeln('$error\n$stack');
      exit(1);
    }
  });
}

Future<Map<String, Object>> _measure() async {
  const workload = Workload.grid100k;
  final scene = ReplayScene(workload, _seed);
  final batch = SpriteBatch(workload.count);
  final grid = SpriteCellBinner(
    canvasWidth: viewport.width,
    canvasHeight: viewport.height,
    cellSize: workload.cell,
    spriteCount: workload.count,
    trackCoverage: true,
  );
  final encoder = SpriteTextureEncoder(binner: grid);
  final encode = <int>[];
  final imageReady = <int>[];
  final total = <int>[];
  final timer = Stopwatch();
  var peakBytes = 0;
  for (var tick = 0; tick < _warmup + _ticks; tick++) {
    scene.seek(tick, batch: batch);
    timer
      ..reset()
      ..start();
    final bytes = encoder.encodeBatch(batch);
    final encoded = timer.elapsedMicroseconds;
    final image = await uploadTexture(bytes, grid.totalCells, encoder.height);
    final ready = timer.elapsedMicroseconds;
    timer.stop();
    image.dispose();
    final coverage = grid.coverage!;
    if (coverage.completeSprites != batch.length ||
        coverage.hasDrops ||
        coverage.retainedReferences != batch.length) {
      throw StateError('Incomplete grid coverage at tick $tick');
    }
    if (tick < _warmup) continue;
    if (bytes.length > peakBytes) peakBytes = bytes.length;
    encode.add(encoded);
    imageReady.add(ready - encoded);
    total.add(ready);
  }
  return {
    'uploadBytes': peakBytes,
    'encodeUs': distribution(encode),
    'imageReadyUs': distribution(imageReady),
    'totalUs': distribution(total),
  };
}
