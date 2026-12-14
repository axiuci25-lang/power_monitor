import 'dart:async';

// 采样并发状态机（纯 Dart，不依赖 Flutter 引擎，可做确定性交错测试）。
//
// 三条保证：
//  S1 `start()` 返回前必有一次本代 commit，即使上一代 tick 仍在飞；
//  S2 `stop()` 之后不会再有任何 commit；
//  S3 同一时刻最多一个 collect 在飞（定时器 tick 合并，不静默丢弃）。
typedef SampleCollect<T> = Future<T> Function();
typedef SampleCommit<T> = void Function(T value);

final class SampleScheduler<T> {
  SampleScheduler({
    required this.collect,
    required this.commit,
    required this.onError,
    required this.onChanged,
  });

  final SampleCollect<T> collect;
  final SampleCommit<T> commit;
  final void Function(Object error) onError;
  final void Function() onChanged;

  Timer? _timer;
  Future<void>? _inFlight;
  int _generation = 0;
  bool _active = false;

  bool get running => _timer != null;
  int get generation => _generation;

  Future<void> start(Duration interval) async {
    stop(); // 作废上一代，取消旧定时器。
    _active = true;
    _timer = Timer.periodic(interval, (_) {
      // 定时器触发的 tick 合并到在飞 future；其错误由 _runTick 统一处理。
      _tick();
    });
    // 上一代 tick 已被 stop() 作废；等它退出后再强制产生本代首次读数，
    // 避免 `_busy` 期间直接 await 一个立即返回的空 tick。
    final stale = _inFlight;
    if (stale != null) await stale;
    if (!_active) return;
    await _tick();
    onChanged();
  }

  void stop() {
    _generation++;
    _active = false;
    _timer?.cancel();
    _timer = null;
    onChanged();
  }

  /// 等待在飞 tick 退出，供 flushAll 在写盘前调用。
  Future<void> flushInFlight() async {
    final inFlight = _inFlight;
    if (inFlight != null) await inFlight;
  }

  Future<void> _tick() {
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = _runTick();
    _inFlight = future;
    return future;
  }

  Future<void> _runTick() async {
    final gen = _generation;
    try {
      final value = await collect();
      // 唯一写入点：代际校验与 commit 之间没有 await，
      // 因此 stop() 不可能插入其间，commit 是同步且原子的。
      if (!_isCurrent(gen)) return;
      commit(value);
    } on Object catch (e) {
      if (_isCurrent(gen)) onError(e);
    } finally {
      _inFlight = null;
      onChanged();
    }
  }

  bool _isCurrent(int gen) => gen == _generation && _active && _timer != null;
}
