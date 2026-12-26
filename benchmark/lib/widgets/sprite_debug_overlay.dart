import 'package:flutter/material.dart';
import 'package:megasprite/megasprite.dart';

class SpriteDebugOverlay extends StatelessWidget {
  const SpriteDebugOverlay({
    required this.metrics,
    required this.cellSize,
    this.showGrid = true,
    super.key,
  });

  final SpriteMetrics metrics;
  final int cellSize;
  final bool showGrid;

  @override
  Widget build(BuildContext context) {
    final coverage = metrics.coverage;
    final hasDrops = coverage?.hasDrops ?? false;
    final lines = [
      if (coverage != null) ...[
        'Dropped ${coverage.droppedSprites}  ·  Partial ${coverage.partialSprites}',
        'Peak per cell ${coverage.peakRequestedPerCell}  ·  Overflowed cells ${coverage.overflowedCells}',
      ],
      if (showGrid) ...[
        'Grid ${metrics.gridColumns} × ${metrics.gridRows}  ·  Texture ${metrics.positionTextureWidth} × ${metrics.positionTextureHeight}',
        'Retained per cell  ·  Avg ${metrics.avgSpritesPerCell.toStringAsFixed(1)}  ·  Max ${metrics.maxSpritesPerCell}',
      ],
    ];
    return Stack(
      children: [
        if (showGrid)
          CustomPaint(
            painter: _CellGridPainter(
              metrics: metrics,
              cellSize: cellSize,
            ),
            size: Size.infinite,
          ),
        Align(
          alignment: Alignment.bottomLeft,
          child: Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
            decoration: BoxDecoration(
              color:
                  hasDrops ? const Color(0xE680260F) : const Color(0xCC000000),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              lines.join('\n'),
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
        ),
      ],
    );
  }
}

class _CellGridPainter extends CustomPainter {
  _CellGridPainter({
    required this.metrics,
    required this.cellSize,
  });

  final SpriteMetrics metrics;
  final int cellSize;

  static const Color _kGridColor = Color(0x40FFFFFF);
  static const int _kMaxSpritesPerCell = 255;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = _kGridColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    for (var y = 0; y < metrics.gridRows; y++) {
      for (var x = 0; x < metrics.gridColumns; x++) {
        final cellIndex = y * metrics.gridColumns + x;
        final count = metrics.cellCounts[cellIndex];

        final left = x * cellSize.toDouble();
        final top = y * cellSize.toDouble();
        final right = (left + cellSize).clamp(0.0, size.width);
        final bottom = (top + cellSize).clamp(0.0, size.height);

        // Calculate color gradient from green (empty) to red (full)
        if (count > 0) {
          final ratio = (count / _kMaxSpritesPerCell).clamp(0.0, 1.0);
          final fillPaint = Paint()
            ..color = Color.lerp(
              const Color(0x8000FF00), // Green with alpha
              const Color(0x80FF0000), // Red with alpha
              ratio,
            )!
            ..style = PaintingStyle.fill;

          canvas.drawRect(
            Rect.fromLTRB(left, top, right, bottom),
            fillPaint,
          );
        }

        canvas.drawRect(
          Rect.fromLTRB(left, top, right, bottom),
          gridPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CellGridPainter oldDelegate) =>
      oldDelegate.metrics != metrics || oldDelegate.cellSize != cellSize;
}
