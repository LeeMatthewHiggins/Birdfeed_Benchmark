import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:megasprite/megasprite.dart';

/// Fixed logical viewport, independent of the window's size.
const viewport = Size(512, 288);
const _red = Rect.fromLTWH(0, 0, 8, 8);
const _blue = Rect.fromLTWH(8, 0, 8, 8);

Future<SpriteAtlas> createTestAtlas() async {
  final recorder = PictureRecorder();
  Canvas(recorder)
    ..drawRect(_red, Paint()..color = const Color(0xffff0000))
    ..drawRect(_blue, Paint()..color = const Color(0xff0000ff));
  final picture = recorder.endRecording();
  try {
    return SpriteAtlas(image: await picture.toImage(16, 8));
  } finally {
    picture.dispose();
  }
}

enum Workload {
  scatter2k(2000, 8, 32),
  scatter10k(10000, 8, 32),
  grid100k(100000, 1, 16),
  overflow(1024, 2, 64);

  const Workload(this.count, this.side, this.cell);
  final int count;
  final int side;
  final int cell;

  // Intentional negative control. All sprites fit in one cell, without overlap.
  int expectedDrops(MegaSpritePainterType type) =>
      this == overflow && type == MegaSpritePainterType.shader ? 769 : 0;
}

/// A frame depends only on the workload, seed and tick, never the wall clock.
/// By default both painters pay the same cost of creating immutable sprites.
class ReplayScene {
  ReplayScene(this.workload, int seed)
      : _positions = Int32List(workload.count * 4),
        sprites = List.filled(
          workload.count,
          const Sprite(rect: _red, sourceRect: _red),
        ) {
    final random = Random(seed);
    for (var i = 0; i < _positions.length; i += 4) {
      _positions[i] = random.nextInt(viewport.width.toInt());
      _positions[i + 1] = random.nextInt(viewport.height.toInt());
      _positions[i + 2] = random.nextBool() ? 1 : -1;
      _positions[i + 3] = random.nextBool() ? 1 : -1;
    }
  }

  final Workload workload;
  final Int32List _positions;
  final List<Sprite> sprites;

  /// Write the same replay into either [sprites] or an existing fixed-size batch.
  void seek(int tick, {SpriteBatch? batch}) {
    final side = workload.side.toDouble();
    final width = viewport.width.toInt();
    final height = viewport.height.toInt();
    for (var i = 0; i < sprites.length; i++) {
      int x;
      int y;
      var source = _red;
      switch (workload) {
        case Workload.scatter2k:
        case Workload.scatter10k:
          final offset = 4 * i;
          x = (_positions[offset] + tick * _positions[offset + 2]) %
              (width - workload.side + 1);
          y = (_positions[offset + 1] + tick * _positions[offset + 3]) %
              (height - workload.side + 1);
        case Workload.grid100k:
          // Spread a 400 x 250 lattice across the canvas, then scroll it.
          x = ((i % 400) * width ~/ 400 + tick) % width;
          y = (i ~/ 400) * height ~/ 250;
          if (((i % 400) + i ~/ 400).isOdd) source = _blue;
        case Workload.overflow:
          x = ((i + tick) % 32) * 2;
          y = (i ~/ 32) * 2;
          if (i.isOdd) source = _blue;
      }
      if (batch == null) {
        sprites[i] = Sprite(
          sourceRect: source,
          rect: Rect.fromLTWH(x.toDouble(), y.toDouble(), side, side),
        );
      } else {
        batch.setSprite(
          i,
          x: x.toDouble(),
          y: y.toDouble(),
          width: side,
          height: side,
          sourceRect: source,
        );
      }
    }
  }

  /// Independent opaque reference, evaluated outside the timed interval.
  /// Scatter uses one color so overlap cannot change the expected result.
  int mismatchedPixels(ByteData rgba) {
    final width = viewport.width.toInt();
    final expected = Uint32List(width * viewport.height.toInt());
    for (final sprite in sprites) {
      final rect = sprite.rect;
      final color = sprite.sourceRect == _red ? 0xff0000ff : 0x0000ffff;
      for (var y = rect.top.toInt(); y < rect.bottom; y++) {
        expected.fillRange(
          y * width + rect.left.toInt(),
          y * width + rect.right.toInt(),
          color,
        );
      }
    }
    var mismatch = 0;
    for (var i = 0; i < expected.length; i++) {
      if (rgba.getUint32(i * 4) != expected[i]) mismatch++;
    }
    return mismatch;
  }
}
