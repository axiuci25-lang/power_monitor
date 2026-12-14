// 数值格式统一：全应用功率固定 1 位小数、电量固定 2 位、百分比取整。
// 各页面不得再自行调用 toStringAsFixed，避免同一含义的数值在不同页面位数不一。
abstract final class Fmt {
  static String watts(double v) => v.toStringAsFixed(1);

  static String wattHours(double v) => v.toStringAsFixed(2);

  static String percent(double ratio) =>
      '${(ratio * 100).toStringAsFixed(0)}%';

  static String clock(DateTime t) =>
      '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

  static String dayClock(DateTime t) =>
      '${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}';

  // 趋势轴与悬停读数的时间格式：跨度超过一天时带日期，否则只给时分秒。
  static String stamp(DateTime t, {required bool spanDays}) =>
      spanDays ? dayClock(t) : clock(t);

  static String _two(int v) => v.toString().padLeft(2, '0');
}
