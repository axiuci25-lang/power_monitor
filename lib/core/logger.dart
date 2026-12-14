import 'dart:convert';
import 'dart:io';

// 结构化日志：不记录隐私数据，便于排查采集与写入失败。
void logEvent(String event, [Map<String, Object?> fields = const {}]) {
  final payload = <String, Object?>{
    'ts': DateTime.now().toIso8601String(),
    'event': event,
    ...fields,
  };
  stderr.writeln('[power_monitor] ${jsonEncode(payload)}');
}

void logFailure(String event, Object error) {
  logEvent(event, {'level': 'error', 'error': error.toString()});
}
