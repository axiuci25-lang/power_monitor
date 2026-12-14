import 'dart:io';

import '../core/errors.dart';
import '../core/logger.dart';

// 开机自启：注册表 HKCU\Run，唯一事实来源是真实注册表值，不信任本地缓存。
final class AutostartService {
  const AutostartService();

  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const _valueName = 'PowerMonitor';

  Future<bool> isEnabled() async {
    if (!Platform.isWindows) return false;
    try {
      final r = await Process.run('reg', ['query', _key, '/v', _valueName]);
      return r.exitCode == 0;
    } on ProcessException catch (e) {
      logFailure('autostart.query_failed', e);
      return false;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (!Platform.isWindows) return;
    try {
      final r = enabled
          ? await Process.run('reg', [
              'add',
              _key,
              '/v',
              _valueName,
              '/t',
              'REG_SZ',
              '/d',
              '"${Platform.resolvedExecutable}"',
              '/f',
            ])
          : await Process.run(
              'reg', ['delete', _key, '/v', _valueName, '/f']);
      if (r.exitCode != 0) {
        throw const ConfigError('注册表操作失败，请检查权限');
      }
      logEvent('autostart.changed', {'enabled': enabled});
    } on ProcessException catch (e) {
      logFailure('autostart.set_failed', e);
      throw const ConfigError('注册表操作失败，请检查权限');
    }
  }
}
