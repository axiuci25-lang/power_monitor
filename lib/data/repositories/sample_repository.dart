import 'dart:convert';
import 'dart:io';

import '../../core/errors.dart';
import '../../core/logger.dart';
import '../../core/paths.dart';
import '../models/power_sample.dart';

// 单日待写批次：文本与样本引用一一对应，便于按文件粒度确认写入成功。
final class _DayBatch {
  final StringBuffer text = StringBuffer();
  final List<PowerSample> samples = [];
}

// 原始采样仓储：按天追加 JSONL，批量落盘，避免 1 秒级单条写入抖动。
final class SampleRepository {
  SampleRepository({required this.batchSize}) : assert(batchSize > 0);

  final int batchSize;
  final List<PowerSample> _buffer = [];

  void append(PowerSample sample) => _buffer.add(sample);

  bool get needsFlush => _buffer.length >= batchSize;

  Future<void> flush() async {
    if (_buffer.isEmpty) return;
    // 先快照不清空：写失败时缓冲原样保留，下次可重试。
    final batch = List<PowerSample>.from(_buffer);
    try {
      await AppPaths.ensure();
      final byDay = <String, _DayBatch>{};
      for (final s in batch) {
        final file = AppPaths.sampleFile(s.timestamp);
        final g = byDay.putIfAbsent(file.path, _DayBatch.new);
        g.text.writeln(jsonEncode(s.toJson()));
        g.samples.add(s);
      }
      for (final entry in byDay.entries) {
        await File(entry.key)
            .writeAsString(entry.value.text.toString(), mode: FileMode.append);
        // 仅该日文件写成功后移除对应样本：失败时未写部分留在缓冲，
        // 已写部分不重复；await 期间新 append 的样本保留在尾部。
        for (final s in entry.value.samples) {
          _buffer.remove(s);
        }
      }
    } on IOException catch (e) {
      logFailure('samples.flush_failed', e);
      throw const StorageError('采样数据写入失败');
    }
  }

  Future<List<PowerSample>> readRange(DateTime from, DateTime to) async {
    final out = <PowerSample>[];
    try {
      for (final file in AppPaths.sampleFiles()) {
        final name = file.uri.pathSegments.last;
        if (!name.endsWith('.jsonl')) continue;
        final day = DateTime.tryParse(name.substring(0, 10));
        if (day == null) continue;
        if (day.isBefore(DateTime(from.year, from.month, from.day)) ||
            day.isAfter(DateTime(to.year, to.month, to.day))) {
          continue;
        }
        final lines = await file.readAsLines();
        for (final line in lines) {
          if (line.trim().isEmpty) continue;
          try {
            final decoded = jsonDecode(line);
            if (decoded is! Map<String, dynamic>) continue;
            final s = PowerSample.fromJson(decoded);
            if (!s.timestamp.isBefore(from) && !s.timestamp.isAfter(to)) {
              out.add(s);
            }
          } on FormatException {
            // 单行损坏不影响整体读取。
            continue;
          }
        }
      }
    } on IOException catch (e) {
      logFailure('samples.read_failed', e);
      throw const StorageError('采样数据读取失败');
    }
    out.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return out;
  }

  Future<int> prune(int retentionDays) async {
    final cutoff = DateTime.now().subtract(Duration(days: retentionDays));
    var removed = 0;
    try {
      for (final file in AppPaths.sampleFiles()) {
        final name = file.uri.pathSegments.last;
        final day = DateTime.tryParse(name.substring(0, 10));
        if (day == null || day.isAfter(cutoff)) continue;
        await file.delete();
        removed++;
      }
    } on IOException catch (e) {
      logFailure('samples.prune_failed', e);
    }
    if (removed > 0) logEvent('samples.pruned', {'files': removed});
    return removed;
  }
}
