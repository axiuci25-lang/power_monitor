// 计量口径版本：与原生侧 `kMeteringVersion` 保持一致。
// 任何会改变功率语义的口径调整都必须同步递增两处；历史数据据此隔离，
// 不让不同口径的读数混进同一个均值。
//
//   0  历史数据（无该字段）
//   1  纯 TDP 估算，无硬件计量
//   2  EMI 实测封装 + 厂商 GPU 计数器（核显在 PP1 上严重低估）
//   3  EMI 实测封装 + 核显按利用率估算 + 磁盘静态功耗
abstract final class Metering {
  static const int version = 3;
}
