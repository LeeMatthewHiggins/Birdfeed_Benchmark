import 'dart:collection';

class FpsTracker {
  FpsTracker({this.maxSamples = 120, this.smoothingSamples = 10});

  final int maxSamples;
  final int smoothingSamples;
  final Queue<double> _frameTimes = Queue<double>();
  final Queue<double> _smoothingSamples = Queue<double>();

  double get currentFps => _rate(_smoothingSamples);
  double get minFps {
    if (_frameTimes.isEmpty) return 0;
    return 1 / _frameTimes.reduce((a, b) => a > b ? a : b);
  }

  double get maxFps {
    if (_frameTimes.isEmpty) return 0;
    return 1 / _frameTimes.reduce((a, b) => a < b ? a : b);
  }

  double get averageFps => _rate(_frameTimes);

  // The elapsed time of slow frames must count in full.
  double _rate(Queue<double> times) {
    if (times.isEmpty) return 0;
    return times.length / times.reduce((a, b) => a + b);
  }

  List<double> get fpsHistory => _frameTimes.map((s) => 1 / s).toList();

  void recordFrame(double deltaSeconds) {
    if (!deltaSeconds.isFinite || deltaSeconds <= 0) return;

    _frameTimes.add(deltaSeconds);
    if (_frameTimes.length > maxSamples) {
      _frameTimes.removeFirst();
    }

    _smoothingSamples.add(deltaSeconds);
    if (_smoothingSamples.length > smoothingSamples) {
      _smoothingSamples.removeFirst();
    }
  }

  void reset() {
    _frameTimes.clear();
    _smoothingSamples.clear();
  }

  void dispose() => reset();
}
