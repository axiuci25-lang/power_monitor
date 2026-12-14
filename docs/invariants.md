# 隐式不变量：形式化证明与反例

**验证方式**：`dart run test/properties.dart` — 51 条属性、1940 次随机试验、0 失败、**0 个剩余缺口**、14 个已修复（FIXED）。11 个数据/UI 反例 + 3 个并发交错反例全部收口，其中并发三条已升级为确定性行为级交错测试。
每条不变量都有对应的可执行测试 ID；标注 GAP 的是刻画测试，断言缺口当前确实存在，修好后打印 `FIXED` 提示更新本文。

## 记号

- `S`：一次采样，`S.cpuW/gpuW/diskW/otherW` 为分量功率（W），`S.P` 为进程列表，每个 `p` 带 `cpu%,gpu%,diskBps`。
- `pos(x) = x if finite(x) ∧ x>0 else 0`；`Σ_x` 为对 `P` 求和；`share_x(p) = pos(p.x)/Σ_x`。
- `A(S) = allocate(S)`：按应用名分组的分摊结果，元素带 `watts`。
- `B`：小时桶，`B.hour` 为整点，`B.sum/count/max/min`；`K = Map<hourMs, B>`，`V = Map<hourMs|app, (sum,count)>`.
- `Δ`：采样间隔秒数（当前配置）；`ts(x)`：时间戳毫秒。
- `g`：`SampleScheduler` 代际令牌，每次 `stop()` 自增；`F`：在飞 tick 的 Future；`commit`：同步写入点。

---

## 一、已证明的不变量

### I01 分摊守恒（无条件成立，P0 修复后）
**陈述**：对任意非空 `P`，`Σ_{a∈A(S)} a.watts = S.cpuW + S.gpuW + S.diskW`。

**证明**：记 `G = gpuAvailable ∧ Σ_gpu>0`、`D = diskAvailable ∧ Σ_disk>0`，`pool = cpuW + (¬G)·gpuW + (¬D)·diskW`。
分配式为 `w(p) = pool·share_cpu(p) + G·gpuW·share_gpu(p) + D·diskW·share_disk(p)`，其中
`share_cpu(p) = pos(cpu%)/Σ_cpu`（若 `Σ_cpu>0`）或 `1/|P|`（若 `Σ_cpu=0`，均分兜底）；GPU/磁盘权重同理在对应 `Σ=0` 时不启用。
两种情形下 `Σ_p share_cpu = 1`；`G`/`D` 为真时对应 `Σ share = 1`。故
`Σ_p w(p) = pool + G·gpuW + D·diskW = cpuW + gpuW + diskW`。分组求和是有限可加划分，不改变总和。∎

测试：`INV-01`（300 trials）、`INV-01b`（200 trials，专测权重全零）。**原反例 X01 已修复，见第四节**。

### I02 分摊结果良构
**陈述**：`∀a∈A(S): finite(a.watts) ∧ a.watts≥0`，应用名唯一，结果按 `watts` 降序。
**证明**：`pos` 滤除非有限与负值；`pool` 与分量来自已校验配置（I03 例外见 X02）；`if (w<=0) continue`；`byName` 是 Map 故键唯一；末尾显式 `sort`。∎ 测试 `INV-02`（300 trials）。

### I05 小时桶聚合无偏
**陈述**：对任意序列 `w₁..wₙ`，`B.average = (Σwᵢ)/n`、`max = max wᵢ`、`min = min wᵢ`、`count = n`。
**证明**：对 `n` 归纳。`n=0`：`empty` 给 `(0,0,0,0)`。`add(w)` 保持 `sum' = sum+w`、`count' = count+1`；`min'` 在 `count=0` 时取 `w` 否则 `min(min,w)`，`max'` 取 `max(max,w)` —— 分别为 `min`/`max` 的归纳定义。∎ 测试 `INV-05`（200 trials）。

### I06 聚合键可逆编码（含被否决的反例候选）
**陈述**：`splitAppKey("h|a") = (h, a)` 对任意 `a`（可含 `|`）成立。
**证明**：`indexOf('|')` 取**首个**分隔符，`substring(0,sep)` 恒为纯数字 `h`，`substring(sep+1)` 恒为完整 `a`。∎
**被否决的候选反例**：曾推测 `a` 含 `|` 会被截断；实测 `splitAppKey("1765684800000|a|b.exe")` 返回 `(1765684800000, "a|b.exe")` —— 直觉猜想错误，故升级为无条件成立。测试 `INV-06` / `INV-06b`（300 trials）。

### I07 JSONL 往返无损（正常路径）
**陈述**：`flush()` 成功后，`readRange` 能读回全部 `append` 的样本且数值不变。
**证明**：每条样本编码为一行 `jsonEncode(toJson())`，按 `file.path` 分组追加；`fromJson` 字段一一对应；`readRange` 逐行解码并按时间戳过滤。∎ 测试 `INV-07`（20 trials，真实临时目录）。**写失败路径曾违反"不丢数据"，已修复见第四节**。

### I08 区间查询边界闭合
**陈述**：`∀s ∈ readRange(f,t): f ≤ s.timestamp ≤ t`。
**证明**：逐行判定 `!isBefore(f) ∧ !isAfter(t)`。∎ 测试 `INV-08`（20 trials）。

### I09 区间电量量纲（BUG-07 回归，P1 后强化）
**陈述**：`rangeStats.wattHours = Σᵢ(wᵢ·Δᵢ)/3600`，其中 `Δᵢ` 是**样本落盘时固化的**间隔，不是查询时配置。
**证明**：原始路径累加 `energy = Σ(totalWatts·intervalSeconds)`，除以 3600 完成 W·s → Wh 换算；小时桶兜底路径累加桶内 `wattSeconds = Σ(wᵢ·Δᵢ)`，同样除以 3600。两条路径与 `config` 无关，配置漂移不影响历史能量。∎ 测试 `INV-09`（20 trials）。

### I10 应用电量 = 功率积分
**陈述**：`AppPowerStat.totalWattHours = Σ(该应用桶的 wattSeconds)/3600`。
**证明**：`AppPowerAccumulator.add(w, Δ)` 累加 `wattSeconds += w·Δ`，分组求和后除以 3600；`averageWatts` 仍为 `sumWatts/count`，两者独立。∎ 测试 `INV-10`（20 trials）。**原配置漂移反例 X03 已修复，见第五节**。

### I15 区间聚合不越界（P1 新增，第十轮缩窄适用范围）
**陈述**：`_rangeFromBuckets` 纳入的桶 `B` 必满足 `[B.hour, B.hour+1h] ⊆ [from, to]`。
**证明**：过滤谓词为 `¬(B.hour < from) ∧ ¬(B.hour+1h > to)`，即 `B.hour ≥ from ∧ B.hour+1h ≤ to`，恰为区间包含定义。故不可能把区间外的样本计入。∎ 测试 `GAP-05 → FIXED`（行为级刻画：10:30–10:40 查询不再返回 10:05/10:55 的样本）。

**适用范围变更（第十轮）**：`appAverages` 与 `appTotalAverageWatts` **不再**遵守 I15，改为纳入与区间有重叠的小时桶（`bucketMs + 1h > from ∧ bucketMs < to`，含进行中的当前小时）。原因：只收完整桶会让应用页在口径升级清洗后、或刚启动时最长空一小时，用户看到的是「应用数 0」，形同功能损坏。应用页口径已由卡片 caption 明示「统计含进行中的当前小时」，区间页仍严格按 I15 只收完整桶。`GAP-05` 只刻画 `rangeStats`，故不受影响。

### I11 热力图格子 = 时段样本均值
**陈述**：`cells[d][h] = (Σ_{B: weekday=d ∧ hour=h} B.sum) / (Σ B.count)`。
**证明**：累加器 `sums[d][h]`/`counts[d][h]` 恰好按此定义，最后相除；`count=0` 的格子留 `null`。∎ 测试 `INV-11`（20 trials）。

### I12 热力图形状与色阶上界
`cells` 恒为 7×24，`maxWatts = max(cells)`，所有格值 ≥0。由 `List.generate(7, ... 24)` 与 `if (v>max) max=v` 直接得出。∎ 测试 `INV-12`（30 trials）。

### I13 prune 单调性
`prune(d)` 后 `∀k∈K ∪ keys(V): k 的时间部分 ≥ (now−d)`。由 `removeWhere` 的谓词直接得出（`V` 用 `splitAppKey` 同一定界）。∎ 测试 `INV-13`（40 trials）。

### I14 聚合持久化往返
`save(); load()` 后 `K`/`V` 内容不变（编码均为无损数值/字符串）。∎ 测试 `INV-14`（20 trials）。

### I16 native `cpuPercent ∈ [0,100]`（P2 修复后）
**陈述**：对任意 `cpu_delta ≥ 0`、`dt ≥ 0.001`、`cores ≥ 1`，上报的 `cpuPercent` 有限且落在 `[0,100]`。
**证明**：`dt` 由 `std::max(0.001, ...)` 保证 ≥0.001，`cores = max(1, dwNumberOfProcessors)`，`cpu_delta` 是两次 100ns 计数之差并在倒退时取 0，故 `r = (cpu_delta/1e7)/(dt·cores)·100 ∈ [0, +∞]`（极端溢出时为 `+inf`）。`std::clamp(r, 0.0, 100.0)` 按定义返回 `min(max(r,0),100)`；对 `r=+inf` 得 100，对 `r∈[0,∞)` 得 `[0,100]` 内值。∎ 测试 `GAP-12 → FIXED`（语义级刻画：声明内必须含 `std::clamp` 与双边界）。

### I17 Sparkline 重绘判定 = 序列逐元素相等（P2 修复后）
**陈述**：`shouldRepaint(old) = (old.color ≠ color) ∨ (old.values ≢ values)`，其中 `≢` 为长度不等或存在下标 `i` 使 `old.values[i] != values[i]`。
**证明**：实现先判颜色与长度，任一不等即 true；否则对 `i = 0..n-1` 遍历，遇首个不等即 true，遍历完返回 false。这正是"长度相等且逐元素相等"的否定，故判定与实际绘制所需数据的等价类完全一致，不存在中间值变化被漏绘的情况。时间复杂度 O(n)，`n ≤ maxRecent`（几十点），远小于误绘代价。∎ 测试 `GAP-11 → FIXED`（语义级刻画：`shouldRepaint` 体内不得再出现末值比较，且必须存在完整遍历与逐元素比较）。

### I18 `start` 后必有本代读数（并发修复后）
**陈述**：`await start(I)` 返回前，至少发生一次代际为 `g_now` 的 `commit`，即使调用时存在上一代在飞 tick。
**证明**：`start` 先 `stop()`（使 `g←g+1`、作废在飞 tick、取消旧定时器），再置 `active=true` 并建新定时器。设 `F` 为调用 `stop()` 前捕获的在飞 tick future（其 `gen < g_now`，`_isCurrent` 必为 false，故它不会 commit）；`start` 先 `await F`，由 `_runTick` 的 `finally` 保证 `F` 完成前 `_inFlight` 已被清空。随后 `if (!active) return` 排除期间再次 stop 的情形，再 `await _tick()`：此时 `_inFlight=null`，必启动新的 `_runTick` 且 `gen=g_now`，`collect()` 之后 `_isCurrent(gen)` 为真（无插入的 stop），于是 `commit` 执行。∎ 测试 `GAP-13 → FIXED`（Completer 挂起第一代 collect、期间重启，断言本代 `commits=[2]`）。

### I19 `stop` 后不再写入
**陈述**：`stop()` 返回后不存在任何由在飞 tick 触发的 `commit`。
**证明**：`stop` 使 `g←g+1`、`active=false`、`_timer=null`。任一在飞 `_runTick` 的 `gen` 均小于新 `g`，其 `await collect()` 恢复后 `_isCurrent(gen) = (gen==g ∧ active ∧ timer≠null)` 为 false，在唯一写入点 `commit` 之前返回。`_isCurrent` 与 `commit` 之间无 `await`，Dart 单 isolate 事件循环不会插入 `stop`，故不存在"校验通过但 stop 抢先"的窗口。∎ 测试 `GAP-14 → FIXED`（stop 后放行 Completer，断言 `commits` 为空）。

### I20 并发 tick 合并（最多一个 collect 在飞）
**陈述**：任意时刻 `collect` 的未完成调用数 ≤ 1。
**证明**：`_tick()` 在 `_inFlight != null` 时原样返回该 future，不启动新 `_runTick`；只有 `_runTick` 的 `finally` 把 `_inFlight` 置空，且该赋值发生在 future 完成之前。故两次 `_runTick` 的活跃区间不重叠。定时器回调不 await，只做合并。∎ 测试 `INV-19`（10 trials，1 ms 周期 + 1 ms collect 故意重叠，实测 peak ≤ 1）。

### I21 聚合键与桶时间基准一致
**陈述**：`load()` 后 `∀k∈K: k 为整点 ∧ K[k].hour.millisecondsSinceEpoch == k`，且 `V` 的键均由整点时间戳前缀构成。
**证明**：加载循环对 `hourly` 先检查 `hourOf(DateTime.fromMillisecondsSinceEpoch(k)) == DateTime.fromMillisecondsSinceEpoch(k)`，非整点键丢弃；对整点键若 `bucket.hour ≠ 该整点` 则以键为准重建桶（数值字段逐一复制），否则原样装入。`apps` 键经 `splitAppKey` 解析后同样校验整点前缀。故 `heatmap`（用 `value.hour`）与 `prune`（用键）的时间基准恒等。∎ 测试 `GAP-15 → FIXED` + `INV-18`（20 trials，验证修复保留 `sum/count/wattSeconds` 且拒绝非整点键，排除"全丢弃"式假修复）。

---

## 二、已找到的反例

> 以下均为 `test/properties.dart` 中可执行的 GAP 刻画测试；"实际" 列为实测输出。

**当前已确认反例：0 个**。历史 14 个反例（X01–X14）的修复与 FIXED 证据见第四~七节；其中 X10/X11/X12/X13/X14 已升级为无条件不变量 I16~I21。

**曾以源码级记录、现已升级为行为级刻画并修复的三个并发交错反例**：
- **X12 / GAP-13**：`start()` 先 `stop()` 再 `await _tick()`；若上一次 tick 仍 `_busy=true`，新配置的首次采样被静默丢弃。刻画前实测证据：`start 直接 await _tick()，_busy 时立即返回且无代际令牌/在飞 tick 等待`。
- **X13 / GAP-14**：`stop()` 不取消进行中的 tick，tick 结束仍会 `append` + `flush` + `fold`。刻画前实测证据：`await 采集返回到 samples.append 之间无代际校验，stop() 无法作废在飞 tick`。
- **X14 / GAP-15**：`load()` 不校验 map key 与 `value.hour` 一致。刻画前实测证据：`load 后 key=1797213600000 的桶 hour=2026-12-14 13:00:00.000（相差 3 小时）`。

---

## 三、修复优先级与对应验证

| 优先 | 修复动作 | 状态 / 完成后 |
|---|---|---|
| P0 | X01：`cpuTotal=0` 时把 `cpuPool` 按进程数均分，保证守恒 | ✅ 已修复，`GAP-01 → FIXED` |
| P0 | X09：把自启写入包进独立 try/catch，失败仅记录并继续 `sampling.start` | ✅ 已修复，`GAP-10 → FIXED` |
| P0 | X08：`flush()` 先快照不清空，按日文件写成功后逐个移除对应样本 | ✅ 已修复，`GAP-09 → FIXED`（行为级刻画：注入真实 IOException） |
| P1 | X04：区间统计只纳入完整覆盖的小时桶，边界桶宁缺勿滥；UI 标注"小时级聚合" | ✅ 已修复，`GAP-05 → FIXED` |
| P1 | X03：样本带 `intervalSeconds`、桶带 `wattSeconds`，能量不再用当前 config 重算 | ✅ 已修复，`GAP-04 → FIXED` |
| P1 | X02：`validate()` 补 `diskWattsPerMBps` 范围；C++ `GetDouble` 加 clamp + isfinite 双保险 | ✅ 已修复，`GAP-02 → FIXED` |
| P2 | X05：`source` 由"硬件读数分量是否按自身维度分摊"推导 | ✅ 已修复，`GAP-06 → FIXED` |
| P2 | X06/X07：pid 缓冲区动态扩容、长路径扩容重试 + pid 唯一名回退 | ✅ 已修复，`GAP-07/08 → FIXED` |
| P2 | X10/X11：`shouldRepaint` 逐元素比较完整序列；native 对 `cpu_percent` 做 `std::clamp(r,0,100)` | ✅ 已修复，`GAP-11/12 → FIXED` |
| P0(并发) | X12：代际令牌 + 在飞 tick 排空，`start` 必有本代读数 | ✅ 已修复，`GAP-13 → FIXED` |
| P0(并发) | X13：`stop` 作废在飞 tick，校验与 commit 之间无 await | ✅ 已修复，`GAP-14 → FIXED` |
| P1(并发) | X14：`load()` 校验整点键、以键为准修复 `value.hour` | ✅ 已修复，`GAP-15 → FIXED` |

`test/properties.dart` 的 `knownGap` 机制会在修复后打印 `FIXED` 而不是静默通过，确保本文与实现同步。

---

## 四、已修复的 P0 缺口（FIXED 验证）

`dart run test/properties.dart` 当前实测输出：`属性 51 条 / 随机 trials 1940 次 / 失败 0 / 已知缺口 0 / 已修复 14`。

| 测试 | 修复内容 | 验证方式 |
|---|---|---|
| `FIXED GAP-01` | `power_allocator.dart`：`Σ_cpu=0` 时 `uniformCpuShare = 1/|P|`，CPU 池均分给进程；同名多进程合并后仍等于池总量 | 数值刻画：3 进程全零、分量 40/30/5 W → 现得 75 W；新增 `INV-01b`（200 trials）作回归保护 |
| `FIXED GAP-09` | `sample_repository.dart`：新增 `_DayBatch`，`flush()` 先快照不清空，按日文件写成功后逐个 `_buffer.remove(s)`；失败只保留未写部分，await 期间新 append 的样本留在尾部 | **行为级刻画**：把目标 `.jsonl` 路径占用为目录注入真实 `PathAccessException`，删掉阻塞后重试，读回 10/10 条；结构化日志 `samples.flush_failed` 确认降级路径被触发 |
| `FIXED GAP-10` | `controller.dart`：首启自启写入包进独立 try/catch，失败记 `autostart.init_failed` 日志并继续 `sampling.start(config)` | 源码级刻画：自启写入与 `_bootstrap` 外层 catch 之间存在独立 `on Object catch` |

配套新增 `INV-01b`（权重全零守恒，200 trials），把 P0 反例固化为生成式回归属性，防止再次退化。

---

## 五、已修复的 P1 缺口（FIXED 验证）

| 测试 | 修复内容 | 验证方式 |
|---|---|---|
| `FIXED GAP-05` | `statistics_service.dart`：`_rangeFromBuckets` 只纳入**完整覆盖**的小时桶（`B.hour ≥ from ∧ B.hour+1h ≤ to`），边界桶宁缺勿滥。`RangeStats` 增加 `aggregated` 标记，区间页在电量卡片显示"小时级聚合（仅完整覆盖的小时）"。第十轮起 `appAverages`/`appTotalAverageWatts` 改为纳入重叠桶，不再受 I15 约束（见 I15 适用范围变更） | 行为级刻画：桶内有 10:05/10:55 样本，查询 10:30–10:40，原返回 2 样本 100 W，现返回 0 样本；对应新证不变量 I15 |
| `FIXED GAP-04` | `PowerSample` 增 `intervalSeconds`（`withInterval` 固化采样当时 Δ，JSONL 存 `dt`）；`HourlyBucket`/`AppPowerAccumulator` 增 `wattSeconds`（`ws`），`add(w, Δ)` 直接累加能量；`SamplingService` 把真实 Δ 传入 fold；`StatisticsService` 全部改用 `wattSeconds/3600`，`fromJson` 对旧文件按 1 秒/条回退 | 数值刻画：同一批 10 个历史样本，Δ=1s 与 Δ=10s 配置下电量由 0.0278/0.2778 Wh 变为一致；`INV-09`/`INV-10`/`INV-14` 全部仍 PASS |
| `FIXED GAP-02` | `AppConfig.validate()` 补 `diskWattsPerMBps ∈ [0,10]` 越界回退；C++ `GetDouble` 增 `lo/hi` + `std::isfinite` 过滤 + `std::clamp`，且四个配置参数各自限定范围 | 数值刻画 + 结构化日志 `config.invalid {field: diskWattsPerMBps}` 确认 `-1e9` 被回退为 0.35；native 侧独立兜底，不信任 Dart 边界 |

---

## 六、已修复的 P2 缺口

| 测试 | 修复内容 | 验证方式 |
|---|---|---|
| `FIXED GAP-06` | `power_collector_plugin.cpp`：`source = (gpu_power >= 0 && gpu_available) ? "hybrid" : "estimate"`。source 现在表达"用户看到的分摊结果可信度"：硬件读数只有按自身维度分摊才算 hybrid，降级为 CPU 二次分摊时与估算口径一致标为 estimate；磁盘分量本身是估算，不参与判断 | 语义级刻画：正则提取 source 推导式，要求其引用 `gpu_available`；不再是 `gpu_power >= 0` 单条件 |
| `FIXED GAP-07` | 同上：`std::vector<DWORD> pids(1024)`，循环调 `EnumProcesses` 直到 `bytes_needed < capacity * sizeof(DWORD)`，否则 `pids.resize(size*2)`，最多 10 次（上限 524288 个 PID，实际不可达） | 语义级刻画：不存在 `DWORD pids[4096]`，且同时存在 `pids.resize(` 与 `EnumProcesses(` |
| `FIXED GAP-08` | 同上：路径改 `std::vector<wchar_t>`，`QueryFullProcessImageNameW` 失败且 `path_size > path.size()` 时按所需长度扩容重试；路径仍不可用时用 `"pid:" + std::to_string(pid)` 生成唯一名，杜绝合并到 `unknown` | 语义级刻画：不存在 `wchar_t path[MAX_PATH]`，且存在 `path.resize(` 与 pid 唯一名回退 |
| `FIXED GAP-11` | `ui/widgets/sparkline.dart`：`shouldRepaint` 由"只比 `values.last`"改为先判颜色/长度、再 `for (i=0; i<values.length; i++)` 逐元素比较，任一不等即重绘 | 语义级刻画：`shouldRepaint` 体内不得含 `old.values.last != values.last`，且必须同时含完整遍历与 `old.values[i] != values[i]`；对应新证不变量 I17 |
| `FIXED GAP-12` | `power_collector_plugin.cpp`：`cpu_percent` 计算式外包 `std::clamp(..., 0.0, 100.0)`；`dt ≥ 0.001` 与 `cores ≥ 1` 已由上游保证，故不会除零，溢出为 `+inf` 时钳到 100 | 语义级刻画：截取 `const double cpu_percent =` 到首个 `;` 的声明体，要求含 `std::clamp` 与 `0.0`/`100.0` 双边界；对应新证不变量 I16 |

C++ 与 Dart 均重新编译通过；启动新 exe 冒烟，JSONL 持续写入含 `dt` 的真实采样，聚合文件保留真实应用名，确认 clamp 与进程枚举改造均未破坏采集链路。

---

## 七、已修复的并发交错反例（行为级刻画）

先加刻画测试并实测到 3 个 GAP，再实现修复，最后把 GAP-13/14 从源码级升级为**确定性行为级交错**（`Completer` 挂起 `collect`，精确控制事件顺序，无 sleep 依赖）。

| 测试 | 修复内容 | 验证方式 |
|---|---|---|
| `FIXED GAP-13` | 新增纯 Dart 的 `lib/domain/sample_scheduler.dart`：代际令牌 `g`（`stop()` 自增）、在飞 future `_inFlight`（tick 合并而非丢弃）、`start()` 先 `await stale` 排空上一代再 `await _tick()` 强制本代首次读数；`SamplingService` 下沉为数据搬运层 | 行为级交错：第一代 collect 挂在 `Completer`，期间 `start()` 重启，放行门闩后断言 `commits == [2]`（本代读数存在、上一代被作废）；对应 I18 |
| `FIXED GAP-14` | `_runTick` 在唯一写入点前做 `_isCurrent(gen)` 校验，且校验与同步 `commit` 之间无 `await`；`stop()` 通过 `g++ / active=false / timer=null` 作废所有在飞 tick。`commit` 改为同步函数，落盘由 `_background` fire-and-forget 且异常单独记录 | 行为级交错：`stop()` 后放行在飞 collect，再多跑一轮微任务，断言 `commits` 为空；对应 I19。`INV-19`（10 trials）另证并发 tick 最多一个 collect 在飞 |
| `FIXED GAP-15` | `AggregateRepository.load()`：非整点键丢弃并记 `aggregates.load_key_rejected`；整点键但 `value.hour` 不符时以键为准重建桶（数值字段逐一复制）并记 `aggregates.load_key_repaired`；`apps` 键同样校验整点前缀 | 行为级刻画：写入 `key=10:00 / hour=13:00` 的损坏 `aggregates.json`，`load()` 后断言不存在 key 与 `hour` 不一致的桶；`INV-18`（20 trials）验证修复保留 `sum/count/wattSeconds` 且拒绝非整点键，排除"全丢弃"式假修复；对应 I21 |

实测结构化日志：`aggregates.load_key_rejected {"key":1797213600001}`、`aggregates.load_key_repaired {"key":1797213600000}`，确认修复路径真实执行。

**至此 14 个反例全部 FIXED，属性套件 41 条 / 1520 trials / 0 失败 / 0 已知缺口。** `flutter analyze` No issues found、`flutter build windows` 成功。
