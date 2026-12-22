// 在两个版本运行同一个脚本：dart tool/reader_bench.dart
import '../lib/tts/chapter_plan.dart';
import '../lib/ui/listen_detach.dart';

void main() {
  for (final n in [100, 1000, 3000]) {
    final lines = List.generate(n, (i) => '他说，第$i句。');
    final starts = List.generate(n, (i) => i * 12);
    measure('lookup/$n', () {
      var sum = 0;
      for (var i = 0; i < n; i++) {
        sum += firstLineAtOffset(starts, i * 12 + 5);
      }
      return sum;
    });
    measure('timeline/$n', () {
      final plan = SpeechPlan(lines);
      var sum = 0;
      for (var i = 0; i < n; i++) {
        plan.applyReal(i, 1301 + i % 100);
        sum += plan.startOf(i) + plan.totalMs;
      }
      return sum;
    });
  }
}

void measure(String label, int Function() run) {
  final expected = run();
  int batch(int repeats) {
    final watch = Stopwatch()..start();
    for (var i = 0; i < repeats; i++) {
      if (run() != expected) throw StateError(label);
    }
    return watch.elapsedMicroseconds;
  }

  var repeats = 1;
  while (batch(repeats) < 25000) {
    repeats *= 2;
  }
  final us = List.generate(7, (_) => batch(repeats) / repeats)..sort();
  print('$label  ${us[3].toStringAsFixed(2)} us  checksum=$expected');
}
