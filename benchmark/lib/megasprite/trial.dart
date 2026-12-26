import 'dart:async';
import 'dart:ui' as ui;

import 'package:benchmark/megasprite/measurements.dart';
import 'package:benchmark/megasprite/scene.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:megasprite/megasprite.dart';

/// Retains both the replay buffers and one renderer for the entire trial.
class Trial extends CustomPainter {
  Trial({
    required this.scene,
    required this.type,
    required SpriteAtlas atlas,
    required ui.FragmentProgram program,
    required this.refreshHz,
    required this.warmup,
    required this.frames,
    required super.repaint,
    required bool shaderBatch,
  })  : _batch = shaderBatch && type == MegaSpritePainterType.shader
            ? SpriteBatch(scene.workload.count)
            : null,
        measurements = Measurements(scene.workload, type, refreshHz) {
    switch (type) {
      case MegaSpritePainterType.atlas:
        _painter = MegaSpriteAtlasPainter(sprites: scene.sprites, atlas: atlas);
      case MegaSpritePainterType.shader:
        final shader = program.fragmentShader();
        _shader = shader;
        final batch = _batch;
        _painter = batch == null
            ? MegaSpriteShaderPainter(
                sprites: scene.sprites,
                atlas: atlas,
                shader: shader,
                cellSize: scene.workload.cell,
                frameId: () => _tick,
                onFrameDrawn: _recordDraw,
              )
            : MegaSpriteShaderPainter.batch(
                batch: batch,
                atlas: atlas,
                shader: shader,
                cellSize: scene.workload.cell,
                frameId: () => _tick,
                onFrameDrawn: _recordDraw,
              );
    }
  }

  final ReplayScene scene;
  final MegaSpritePainterType type;
  final double refreshHz;
  final int warmup;
  final int frames;
  final Measurements measurements;
  final painted = Completer<void>();
  final timed = Completer<void>();
  final SpriteBatch? _batch;
  late final CustomPainter _painter;
  ui.FragmentShader? _shader;
  int _tick = 0;
  int? _drawn;
  SpriteMetrics? _metrics;

  String get submission => _batch == null ? 'list' : 'batch';

  void _recordDraw(int id, SpriteMetrics metrics) {
    _drawn = id;
    _metrics = metrics;
  }

  // Read back both ends of the replay, outside the timed loop. Settle any
  // last upload before issuing a request for the exact final tick.
  Future<int> verify({int tick = 0}) async {
    _tick = tick;
    // Build the independent list oracle even when painting from a batch.
    scene.seek(tick);
    if (_batch != null) scene.seek(tick, batch: _batch);
    final painter = _painter;
    if (painter is MegaSpriteShaderPainter) {
      await painter.pendingUpload;
      final init = ui.PictureRecorder();
      painter.paint(Canvas(init), viewport);
      init.endRecording().dispose();
      await painter.pendingUpload;
    }
    final recorder = ui.PictureRecorder();
    _drawn = null;
    painter.paint(Canvas(recorder), viewport);
    final picture = recorder.endRecording();
    try {
      if (painter is MegaSpriteShaderPainter && _drawn != tick) {
        throw StateError('Expected shader draw $tick, got $_drawn');
      }
      final image = await picture.toImage(
        viewport.width.toInt(),
        viewport.height.toInt(),
      );
      try {
        return scene.mismatchedPixels((await image.toByteData())!);
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  void receive(List<ui.FrameTiming> batch) {
    measurements.receive(batch);
    if (painted.isCompleted &&
        measurements.timingsComplete &&
        !timed.isCompleted) {
      timed.complete();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (painted.isCompleted) return;
    try {
      if (size != viewport) {
        throw StateError('Need at least 512 × 288 logical pixels');
      }
      final binding = SchedulerBinding.instance;
      final number = binding.platformDispatcher.frameData.frameNumber;
      _tick++;
      scene.seek(_tick, batch: _batch);
      _drawn = type == MegaSpritePainterType.atlas ? _tick : null;
      _metrics = null;
      _painter.paint(canvas, size);
      measurements.observe(
        frameNumber: number,
        timestampUs: binding.currentSystemFrameTimeStamp.inMicroseconds,
        tick: _tick,
        drawn: _drawn,
        metrics: _metrics,
        warmup: _tick <= warmup,
      );
      if (measurements.length == frames) painted.complete();
    } on Object catch (e, stack) {
      painted.completeError(e, stack);
    }
  }

  void dispose() {
    final painter = _painter;
    if (painter is MegaSpriteAtlasPainter) painter.dispose();
    if (painter is MegaSpriteShaderPainter) painter.dispose();
    _shader?.dispose();
  }

  @override
  bool shouldRepaint(Trial oldDelegate) => oldDelegate != this;
}
