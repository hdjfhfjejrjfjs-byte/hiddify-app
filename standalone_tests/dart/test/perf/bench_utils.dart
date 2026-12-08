import 'dart:math' as math;

/// Summary statistics for a single repeatable micro-benchmark.
class BenchResult {
  const BenchResult({
    required this.name,
    required this.iterations,
    required this.p50Ms,
    required this.p95Ms,
    required this.meanMs,
    required this.maxMs,
    required this.minMs,
  });

  final String name;
  final int iterations;
  final double p50Ms;
  final double p95Ms;
  final double meanMs;
  final double maxMs;
  final double minMs;

  double get pctOf60Fps => (p95Ms / 16.6667) * 100.0;
  double get pctOf120Fps => (p95Ms / 8.3333) * 100.0;

  String formatLine() {
    final flag = p95Ms >= 16.67
        ? 'CRITICAL (>60fps)'
        : p95Ms >= 8.33
            ? 'HIGH (>120fps)'
            : p95Ms >= 2.0
                ? 'WATCH'
                : 'OK';
    return '[BENCH] ${name.padRight(52)} | '
        'p50=${p50Ms.toStringAsFixed(3).padLeft(7)}ms | '
        'p95=${p95Ms.toStringAsFixed(3).padLeft(7)}ms | '
        'max=${maxMs.toStringAsFixed(3).padLeft(7)}ms | '
        '60fps=${pctOf60Fps.toStringAsFixed(1).padLeft(6)}% | '
        '$flag';
  }
}

double _percentile(List<double> sorted, double q) {
  if (sorted.isEmpty) return 0;
  final idx = ((sorted.length - 1) * q).clamp(0, sorted.length - 1);
  final lo = idx.floor();
  final hi = math.min(sorted.length - 1, lo + 1);
  final frac = idx - lo;
  return sorted[lo] * (1.0 - frac) + sorted[hi] * frac;
}

/// Runs [warmup] untimed iterations followed by [iterations] timed calls to [body].
BenchResult measureSync(
  String name,
  void Function(int iter) body, {
  int warmup = 5,
  int iterations = 30,
}) {
  for (var i = 0; i < warmup; i++) {
    body(i);
  }

  final samplesMs = List<double>.filled(iterations, 0);
  final sw = Stopwatch();
  for (var i = 0; i < iterations; i++) {
    sw
      ..reset()
      ..start();
    body(i);
    sw.stop();
    samplesMs[i] = sw.elapsedMicroseconds / 1000.0;
  }

  final sorted = [...samplesMs]..sort();
  final mean = samplesMs.reduce((a, b) => a + b) / samplesMs.length;
  return BenchResult(
    name: name,
    iterations: iterations,
    p50Ms: _percentile(sorted, 0.50),
    p95Ms: _percentile(sorted, 0.95),
    meanMs: mean,
    maxMs: sorted.last,
    minMs: sorted.first,
  );
}

/// Async variant for widget frame pumps or async pipelines.
Future<BenchResult> measureAsync(
  String name,
  Future<void> Function(int iter) body, {
  int warmup = 3,
  int iterations = 20,
}) async {
  for (var i = 0; i < warmup; i++) {
    await body(i);
  }

  final samplesMs = List<double>.filled(iterations, 0);
  final sw = Stopwatch();
  for (var i = 0; i < iterations; i++) {
    sw
      ..reset()
      ..start();
    await body(i);
    sw.stop();
    samplesMs[i] = sw.elapsedMicroseconds / 1000.0;
  }

  final sorted = [...samplesMs]..sort();
  final mean = samplesMs.reduce((a, b) => a + b) / samplesMs.length;
  return BenchResult(
    name: name,
    iterations: iterations,
    p50Ms: _percentile(sorted, 0.50),
    p95Ms: _percentile(sorted, 0.95),
    meanMs: mean,
    maxMs: sorted.last,
    minMs: sorted.first,
  );
}

void printBenchHeader(String section) {
  // ignore: avoid_print
  print('\n==================== $section ====================');
}

void printBenchResult(BenchResult result) {
  // ignore: avoid_print
  print(result.formatLine());
}
