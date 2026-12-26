import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:benchmark/megasprite/scene.dart';
import 'package:benchmark/megasprite/trial.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:megasprite/megasprite.dart';

const _warmup = int.fromEnvironment('BENCH_WARMUP', defaultValue: 30);
const _frames = int.fromEnvironment('BENCH_FRAMES', defaultValue: 120);
const _repeats = int.fromEnvironment('BENCH_REPEATS', defaultValue: 2);
const _seed = int.fromEnvironment('BENCH_SEED', defaultValue: 42);
const _gridOnly = bool.fromEnvironment('BENCH_GRID_ONLY');
const _shaderBatch = bool.fromEnvironment('BENCH_SHADER_BATCH');

class BaselinePage extends StatefulWidget {
  const BaselinePage({
    this.onComplete,
    this.onProgress,
    this.onError,
    super.key,
  });

  final void Function(Map<String, Object?> report)? onComplete;
  final ValueChanged<String>? onProgress;
  final ValueChanged<Object>? onError;

  @override
  State<BaselinePage> createState() => _BaselinePageState();
}

class _BaselinePageState extends State<BaselinePage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;
  final _results = <Map<String, Object?>>[];
  final _cancel = Completer<void>();
  Trial? _trial;
  Map<String, Object?>? _report;
  String _status = 'Preparing the sprite atlas';

  @override
  void initState() {
    super.initState();
    _clock =
        AnimationController(vsync: this, duration: const Duration(seconds: 1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_run());
    });
  }

  @override
  void dispose() {
    _cancel.complete();
    _clock.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    SpriteAtlas? atlas;
    try {
      if (_frames < 1 || _warmup < 1 || _repeats < 1) {
        throw ArgumentError('Benchmark counts must be positive');
      }
      final view = View.of(context);
      final hz = view.display.refreshRate;
      final dpr = view.devicePixelRatio;
      final program = await ui.FragmentProgram.fromAsset(
        'packages/megasprite/shaders/sprite_shader.frag',
      );
      atlas = await createTestAtlas();
      for (var repeat = 1; repeat <= _repeats; repeat++) {
        const order = [
          MegaSpritePainterType.atlas,
          MegaSpritePainterType.shader,
        ];
        for (final scene in Workload.values) {
          if (_gridOnly && scene != Workload.grid100k) continue;
          for (final type in repeat.isOdd ? order : order.reversed) {
            if (!mounted) return;
            if (view.devicePixelRatio != dpr ||
                view.display.refreshRate != hz) {
              throw StateError('Display changed during the benchmark');
            }
            final trial = Trial(
              scene: ReplayScene(scene, _seed),
              type: type,
              atlas: atlas,
              program: program,
              refreshHz: hz,
              warmup: _warmup,
              frames: _frames,
              repaint: _clock,
              shaderBatch: _shaderBatch,
            );
            try {
              await _measure(trial, repeat);
            } finally {
              trial.dispose();
            }
          }
        }
      }
      if (!mounted) return;
      final report = <String, Object?>{
        'schema': 1,
        'seed': _seed,
        'shaderBatch': _shaderBatch,
        'gridOnly': _gridOnly,
        'warmup': _warmup,
        'frames': _frames,
        'repeats': _repeats,
        'width': viewport.width.toInt(),
        'height': viewport.height.toInt(),
        'dpr': dpr,
        'refreshHz': hz,
        'impeller': ui.ImageFilter.isShaderFilterSupported,
        'mode': kProfileMode ? 'profile' : (kDebugMode ? 'debug' : 'release'),
        'platform': defaultTargetPlatform.name,
        'runs': _results,
        'passed': _results.every((r) => r['passed'] == true),
      };
      setState(() => _report = report);
      widget.onComplete?.call(report);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _status = 'Benchmark stopped. $error';
        _trial = null;
      });
      widget.onError?.call(error);
    } finally {
      atlas?.dispose();
    }
  }

  Future<void> _measure(Trial trial, int repeat) async {
    final label =
        'Run $repeat/$_repeats · ${trial.scene.workload.name} · ${trial.type.name} · ${trial.submission}';
    widget.onProgress?.call(label);
    final mismatch = await trial.verify();
    if (!mounted) return;
    final binding = WidgetsBinding.instance..addTimingsCallback(trial.receive);
    try {
      setState(() {
        _status = label;
        _trial = trial;
      });
      unawaited(_clock.repeat());
      await Future.any([trial.painted.future, _cancel.future]);
      if (!mounted) return;
      _clock.stop();
      // Profile callbacks arrive in batches, including earlier unrelated frames.
      await Future.any([trial.timed.future, _cancel.future])
          .timeout(const Duration(seconds: 3), onTimeout: () {});
      if (!mounted) return;
      final finalMismatch = await trial.verify(tick: _warmup + _frames);
      if (!mounted) return;
      final result = trial.measurements.result(
        repeat: repeat,
        mismatches: mismatch,
        finalMismatches: finalMismatch,
      );
      result['submission'] = trial.submission;
      _results.add(result);
      setState(() => _trial = null);
      await binding.endOfFrame;
    } finally {
      binding.removeTimingsCallback(trial.receive);
      if (mounted) _clock.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    return Scaffold(
      appBar: AppBar(
        title: const Text('MegaSprite baselines'),
        actions: [
          if (report != null)
            TextButton.icon(
              icon: const Icon(Icons.copy),
              label: const Text('Copy JSON'),
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(
                    text: const JsonEncoder.withIndent('  ').convert(report),
                  ),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Results copied')),
                  );
                }
              },
            ),
        ],
      ),
      body: report == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_status),
                  const SizedBox(height: 12),
                  if (_trial != null)
                    RepaintBoundary(
                      child: ColoredBox(
                        color: Colors.black,
                        child: CustomPaint(
                          size: viewport,
                          painter: _trial,
                          willChange: true,
                        ),
                      ),
                    ),
                ],
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  report['passed'] == true
                      ? 'Controls passed'
                      : 'Control failure · check JSON',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  '${report['mode']} · $_frames frames per run · ${report['refreshHz']} Hz display',
                ),
                const Text(
                  'Overflow deliberately loses 769 shader sprites. Only complete, fresh runs qualify.',
                ),
                for (final row in _results)
                  ListTile(
                    leading: Icon(
                      row['eligible'] == true
                          ? Icons.check_circle_outline
                          : Icons.info_outline,
                    ),
                    title: Text(
                      "${row['repeat']} · ${row['scene']} · ${row['renderer']} · ${row['submission']}",
                    ),
                    subtitle: Text(
                      "${row['maxDroppedSprites']} dropped · ${row['maxPartialSprites']} partial · ${row['repeated']} repeats · ${row['mismatchedPixels']} wrong pixels",
                    ),
                    trailing: Text(
                      "${(row['freshDrawHz']! as double).toStringAsFixed(1)} fresh/s",
                    ),
                  ),
              ],
            ),
    );
  }
}
