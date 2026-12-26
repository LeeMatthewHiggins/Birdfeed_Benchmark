import 'dart:ui';

import 'package:flutter/rendering.dart' show CustomPainter;
import 'package:flutter_test/flutter_test.dart';
import 'package:megasprite/megasprite.dart';

const _red = Rect.fromLTWH(0, 0, 8, 8);
const _blue = Rect.fromLTWH(8, 0, 8, 8);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final scene in [
    (columns: 400, rows: 250, cell: 16, drops: 0),
    (columns: 32, rows: 32, cell: 64, drops: 769),
  ]) {
    final count = scene.columns * scene.rows;
    for (final useBatch in [false, true]) {
      final input = useBatch ? 'batch' : 'list';
      test(
          '$count checkerboard sprites ($input), ${scene.drops} expected shader drops',
          () async {
        final size = Size(scene.columns * 2.0, scene.rows * 2.0);
        final sprites = List.generate(count, (id) {
          final x = id % scene.columns;
          final y = id ~/ scene.columns;
          return Sprite(
            rect: Rect.fromLTWH(x * 2.0, y * 2.0, 2, 2),
            sourceRect: (x + y).isEven ? _red : _blue,
          );
        });

        final recorder = PictureRecorder();
        Canvas(recorder)
          ..drawRect(_red, Paint()..color = const Color(0xffff0000))
          ..drawRect(_blue, Paint()..color = const Color(0xff0000ff));
        final picture = recorder.endRecording();
        addTearDown(picture.dispose);
        final atlas = SpriteAtlas(image: await picture.toImage(16, 8));
        addTearDown(atlas.dispose);

        if (!useBatch) {
          final batch = MegaSpriteAtlasPainter(sprites: sprites, atlas: atlas);
          addTearDown(batch.dispose);
          expect(await _missingIds(batch, size), isEmpty);
        }

        final program = await FragmentProgram.fromAsset(
          'packages/megasprite/shaders/sprite_shader.frag',
        );
        final shader = program.fragmentShader();
        addTearDown(shader.dispose);
        final draws = <int>[];
        late SpriteMetrics metrics;
        void record(int id, SpriteMetrics snapshot) {
          draws.add(id);
          metrics = snapshot;
        }

        final MegaSpriteShaderPainter tiled;
        if (useBatch) {
          final batch = SpriteBatch(count);
          for (var i = 0; i < count; i++) {
            final sprite = sprites[i];
            batch.setSprite(
              i,
              x: sprite.rect.left,
              y: sprite.rect.top,
              width: 2,
              height: 2,
              sourceRect: sprite.sourceRect,
            );
          }
          tiled = MegaSpriteShaderPainter.batch(
            batch: batch,
            atlas: atlas,
            shader: shader,
            cellSize: scene.cell,
            frameId: () => 42,
            onFrameDrawn: record,
          );
        } else {
          tiled = MegaSpriteShaderPainter(
            sprites: sprites,
            atlas: atlas,
            shader: shader,
            cellSize: scene.cell,
            frameId: () => 42,
            onFrameDrawn: record,
          );
        }
        addTearDown(tiled.dispose);

        // Wait for this generation without counting its upload as a draw.
        final warmup = PictureRecorder();
        tiled.paint(Canvas(warmup), size);
        warmup.endRecording().dispose();
        await tiled.pendingUpload;
        expect(draws, isEmpty);
        final missing = await _missingIds(tiled, size);
        expect(draws, [42]);

        // The negative control puts 1,024 disjoint tiles into a single cell.
        // Only the first 255 survive. No occlusion can hide a missing tile.
        expect(missing, [for (var i = count - scene.drops; i < count; i++) i]);
        final coverage = metrics.coverage!;
        expect(coverage.submittedSprites, count);
        expect(coverage.completeSprites, count - missing.length);
        expect(coverage.droppedSprites, missing.length);
        expect(coverage.partialSprites, 0);
        expect(coverage.requestedReferences, count);
        expect(coverage.droppedReferences, missing.length);
        expect(coverage.overflowedCells, scene.drops == 0 ? 0 : 1);
        expect(coverage.hasDrops, missing.isNotEmpty);
      });
    }
  }
}

// Check every pixel against the analytic pattern, independently of the bins.
Future<List<int>> _missingIds(CustomPainter painter, Size size) async {
  final width = size.width.toInt();
  final height = size.height.toInt();
  final recorder = PictureRecorder();
  painter.paint(Canvas(recorder), size);
  final picture = recorder.endRecording();
  addTearDown(picture.dispose);
  final image = await picture.toImage(width, height);
  addTearDown(image.dispose);
  final rgba = (await image.toByteData())!;
  final missing = <int>[];
  for (var y = 0; y < height; y += 2) {
    for (var x = 0; x < width; x += 2) {
      final id = (y ~/ 2) * (width ~/ 2) + x ~/ 2;
      final color = (x ~/ 2 + y ~/ 2).isEven ? 0xff0000ff : 0x0000ffff;
      var clear = 0;
      for (var dy = 0; dy < 2; dy++) {
        for (var dx = 0; dx < 2; dx++) {
          final pixel = rgba.getUint32(((y + dy) * width + x + dx) * 4);
          if (pixel == 0) {
            clear++;
          } else if (pixel != color) {
            fail('Wrong RGBA at (${x + dx}, ${y + dy}) in sprite $id');
          }
        }
      }
      if (clear == 4) {
        missing.add(id);
      } else if (clear != 0) {
        fail('Sprite $id is missing $clear of its 4 pixels');
      }
    }
  }
  return missing;
}
