import 'dart:math';
import 'dart:ui' as ui;

import 'package:benchmark/ecs/benchmark_world.dart';
import 'package:benchmark/ecs/components/sprite_rect_component.dart';
import 'package:benchmark/ecs/components/sprite_shader_content_component.dart';
import 'package:benchmark/services/fps_tracker.dart';
import 'package:benchmark/widgets/checkerboard_background.dart';
import 'package:benchmark/widgets/sprite_debug_overlay.dart';
import 'package:dentity/dentity.dart';
import 'package:flutter/material.dart';
import 'package:megasprite/megasprite.dart';

class MegaSpriteRenderer extends StatefulWidget {
  const MegaSpriteRenderer({
    required this.instanceCount,
    required this.world,
    required this.atlas,
    required this.fpsTracker,
    required this.spriteSize,
    this.shader,
    this.cellSize = 32,
    this.showDebugOverlay = false,
    this.painterType = MegaSpritePainterType.shader,
    this.spriteLocations,
    super.key,
  });

  final int instanceCount;
  final BenchmarkWorld world;
  final SpriteAtlas? atlas;
  final ui.FragmentShader? shader;
  final FpsTracker fpsTracker;
  final int cellSize;
  final bool showDebugOverlay;
  final int spriteSize;
  final MegaSpritePainterType painterType;
  final List<SpriteLocation>? spriteLocations;

  @override
  State<MegaSpriteRenderer> createState() => _MegaSpriteRendererState();
}

class _MegaSpriteRendererState extends State<MegaSpriteRenderer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animationController;
  final List<Entity> _entities = [];
  Size _lastSize = Size.zero;
  final _stopwatch = Stopwatch()..start();
  int _frameId = 0;
  int? _lastDrawId;
  int? _lastDrawMicros;
  int _nextOverlayMicros = 0;
  SpriteMetrics? _worstFrame;
  SpriteMetrics? _debugMetrics;
  final List<Sprite> _sprites = [];
  CustomPainter? _painter;

  static const _step = Duration(microseconds: 16667);
  static const _overlayInterval = Duration(milliseconds: 250);

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: _step,
    )..repeat();
  }

  // Only a fresh draw produces a sample. Include the full time spent waiting
  // for uploads, and leave preparation of the first frame out of the history.
  void _recordDraw(int id, [SpriteMetrics? metrics]) {
    if (id == _lastDrawId) return;
    _lastDrawId = id;
    final now = _stopwatch.elapsedMicroseconds;
    final previous = _lastDrawMicros;
    _lastDrawMicros = now;
    if (previous != null) {
      widget.fpsTracker
          .recordFrame((now - previous) / Duration.microsecondsPerSecond);
    }
    if (metrics == null) return;

    // Keep short overflow spikes visible between overlay refreshes.
    if ((metrics.coverage?.affectedSprites ?? 0) >=
        (_worstFrame?.coverage?.affectedSprites ?? 0)) {
      _worstFrame = metrics;
    }
    if (now < _nextOverlayMicros) return;
    _nextOverlayMicros = now + _overlayInterval.inMicroseconds;
    final sample = _worstFrame;
    _worstFrame = null;
    final visible =
        widget.showDebugOverlay || (sample?.coverage?.hasDrops ?? false);
    if (!visible && _debugMetrics == null) return;
    final painter = _painter;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || painter != _painter) return;
      setState(() => _debugMetrics = visible ? sample : null);
    });
  }

  @override
  void didUpdateWidget(MegaSpriteRenderer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.instanceCount != widget.instanceCount ||
        oldWidget.cellSize != widget.cellSize ||
        oldWidget.spriteSize != widget.spriteSize ||
        oldWidget.atlas != widget.atlas ||
        oldWidget.shader != widget.shader ||
        oldWidget.painterType != widget.painterType ||
        oldWidget.world != widget.world ||
        oldWidget.spriteLocations != widget.spriteLocations) {
      _clearScene(oldWidget.world);
    }
  }

  void _clearScene(BenchmarkWorld world) {
    final painter = _painter;
    if (painter is MegaSpriteAtlasPainter) {
      painter.dispose();
    } else if (painter is MegaSpriteShaderPainter) {
      painter.dispose();
    }
    _painter = null;
    for (final entity in _entities) {
      world.destroyEntity(entity);
    }
    _entities.clear();
    _sprites.clear();
    _lastSize = Size.zero;
    _frameId = 0;
    _lastDrawId = null;
    _lastDrawMicros = null;
    _debugMetrics = null;
    _worstFrame = null;
    _nextOverlayMicros = 0;
  }

  void _updateSprites() {
    if (_entities.isEmpty) return;

    _frameId++;
    widget.world.update(delta: _step);

    _sprites.clear();
    for (final entity in _entities) {
      final position = widget.world.getPosition(entity);
      final spriteRect = widget.world.getSpriteRect(entity);

      if (position == null || spriteRect == null) continue;

      // drawRawAtlas uses uniform scale. Pass the same logical aspect ratio
      // to the shader even for non-square and rotated source rectangles.
      final source = spriteRect.sourceRect;
      if (source.isEmpty) continue;
      final scale = widget.spriteSize / source.longestSide;
      final width = (spriteRect.rotated ? source.height : source.width) * scale;
      final height =
          (spriteRect.rotated ? source.width : source.height) * scale;

      final sprite = Sprite(
        rect: Rect.fromLTWH(
          position.x - width / 2,
          position.y - height / 2,
          width,
          height,
        ),
        sourceRect: spriteRect.sourceRect,
        rotated: spriteRect.rotated,
      );
      _sprites.add(sprite);
    }
  }

  CustomPainter? _getPainter() {
    if (widget.atlas == null || _entities.isEmpty) return null;

    if (widget.painterType == MegaSpritePainterType.shader) {
      final shader = widget.shader;
      if (shader == null) return null;

      return _painter ??= MegaSpriteShaderPainter(
        sprites: _sprites,
        atlas: widget.atlas!,
        shader: shader,
        cellSize: widget.cellSize,
        onBeforePaint: _updateSprites,
        frameId: () => _frameId,
        onFrameDrawn: _recordDraw,
        repaint: _animationController,
      );
    } else {
      return _painter ??= MegaSpriteAtlasPainter(
        sprites: _sprites,
        atlas: widget.atlas!,
        onBeforePaint: () {
          _updateSprites();
          if (_sprites.isNotEmpty) _recordDraw(_frameId);
        },
        repaint: _animationController,
      );
    }
  }

  @override
  void dispose() {
    _animationController.dispose();
    _clearScene(widget.world);
    super.dispose();
  }

  void _generateParticles() {
    final atlas = widget.atlas;
    if (atlas == null) return;

    final spriteLocations = widget.spriteLocations;
    final random = Random(42);
    final motion = Random(42);

    final shader = widget.shader;
    if (shader == null) return;

    final content = SpriteShaderContentComponent(
      image: atlas.image,
      shader: shader,
    );

    for (var i = 0; i < widget.instanceCount; i++) {
      final SpriteLocation? location;
      if (spriteLocations != null && spriteLocations.isNotEmpty) {
        location = spriteLocations[random.nextInt(spriteLocations.length)];
      } else {
        location = null;
      }

      final Rect sourceRect;
      final bool rotated;
      if (location != null) {
        sourceRect = location.sprite.sourceRect;
        rotated = location.rotated;
      } else {
        final imageWidth = atlas.image.width.toDouble();
        final imageHeight = atlas.image.height.toDouble();
        sourceRect = Rect.fromLTWH(0, 0, imageWidth, imageHeight);
        rotated = false;
      }

      final entity = widget.world.createSpriteShaderEntity(
        random: motion,
        content: content,
        spriteRect:
            SpriteRectComponent(sourceRect: sourceRect, rotated: rotated),
        boundsWidth: _lastSize.width,
        boundsHeight: _lastSize.height,
        spriteSize: widget.spriteSize.toDouble(),
      );
      _entities.add(entity);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final newSize = Size(constraints.maxWidth, constraints.maxHeight);
        final unsupported =
            widget.painterType == MegaSpritePainterType.shader &&
                !MegaSpriteShaderPainter.supportsGrid(newSize, widget.cellSize);

        if (_lastSize != newSize) {
          _clearScene(widget.world);
          _lastSize = newSize;
          widget.fpsTracker.reset();
          if (!unsupported && !newSize.isEmpty && newSize.isFinite) {
            _generateParticles();
          }
        }

        if (unsupported) {
          return const Center(
            child: Text(
              'This shader grid exceeds the texture limit. Increase the cell size or switch to Atlas.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white),
            ),
          );
        }

        if (_entities.isEmpty || widget.atlas == null) {
          return const Center(
            child: Text(
              'No image file loaded',
              style: TextStyle(color: Colors.white54, fontSize: 18),
            ),
          );
        }

        return Stack(
          children: [
            const CheckerboardBackground(),
            RepaintBoundary(
              child: CustomPaint(
                painter: _getPainter(),
                child: Container(),
              ),
            ),
            if (_debugMetrics != null &&
                (widget.showDebugOverlay ||
                    (_debugMetrics!.coverage?.hasDrops ?? false)))
              SpriteDebugOverlay(
                metrics: _debugMetrics!,
                cellSize: widget.cellSize,
                showGrid: widget.showDebugOverlay,
              ),
          ],
        );
      },
    );
  }
}
