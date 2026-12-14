// 应用级类型化错误：UI 只展示 message，不暴露底层堆栈与内部细节。
sealed class AppError implements Exception {
  const AppError(this.message);

  final String message;

  @override
  String toString() => message;
}

class CollectorError extends AppError {
  const CollectorError(super.message);
}

class StorageError extends AppError {
  const StorageError(super.message);
}

class ConfigError extends AppError {
  const ConfigError(super.message);
}
