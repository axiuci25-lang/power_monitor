import 'package:material_ui/material_ui.dart';

import '../../app/scope.dart';
import '../../app/theme.dart';
import '../../core/paths.dart';
import '../format.dart';

// 设置：开机自启开关（默认开启、按钮可关闭）+ 采集参数。
final class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _interval = TextEditingController();
  final _cpuTdp = TextEditingController();
  final _gpuTdp = TextEditingController();
  final _base = TextEditingController();
  final _retention = TextEditingController();
  bool _busy = false;
  String? _message;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncFields();
  }

  void _syncFields() {
    final c = AppScope.of(context).config;
    _interval.text = c.sampleIntervalSeconds.toString();
    _cpuTdp.text = c.cpuTdpWatts.toStringAsFixed(0);
    _gpuTdp.text = c.gpuTdpWatts.toStringAsFixed(0);
    _base.text = c.baseWatts.toStringAsFixed(0);
    _retention.text = c.rawRetentionDays.toString();
  }

  @override
  void dispose() {
    _interval.dispose();
    _cpuTdp.dispose();
    _gpuTdp.dispose();
    _base.dispose();
    _retention.dispose();
    super.dispose();
  }

  Future<void> _toggleAutostart(bool value) async {
    final c = AppScope.of(context);
    setState(() => _busy = true);
    final err = await c.setAutostart(value);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = err ?? (value ? '已开启开机自启' : '已关闭开机自启');
    });
  }

  Future<void> _save() async {
    final c = AppScope.of(context);
    final next = c.config.copyWith(
      sampleIntervalSeconds: int.tryParse(_interval.text),
      cpuTdpWatts: double.tryParse(_cpuTdp.text),
      gpuTdpWatts: double.tryParse(_gpuTdp.text),
      baseWatts: double.tryParse(_base.text),
      rawRetentionDays: int.tryParse(_retention.text),
    );
    await c.setConfig(next);
    if (!mounted) return;
    setState(() {
      _syncFields();
      _message = '配置已保存，采样已按新间隔重启';
    });
  }

  // 用电池侧整机放电功率反推固定基线：
  //   电池放电功率 = 整机全部功耗 = 硬件实测（封装 + 内存）+ 磁盘 + 固定基线。
  // 取最近样本的中位数以抵抗单次采样抖动。
  Future<void> _calibrateBase() async {
    final c = AppScope.of(context);
    final usable =
        c.sampling.recent.where((s) => s.batteryWatts >= 0).toList();
    if (usable.length < 10) {
      setState(() => _message =
          '校准失败：电池侧读数仅在拔电放电时可用，请拔掉电源适配器运行约 20 秒后重试');
      return;
    }
    final ests = [
      for (final s in usable)
        s.batteryWatts - s.measuredWatts - s.diskWatts,
    ]..sort();
    final median = ests[ests.length ~/ 2].clamp(0.0, 500.0);
    final next = c.config.copyWith(baseWatts: median);
    await c.setConfig(next);
    if (!mounted) return;
    setState(() {
      _syncFields();
      _message = '已按 ${usable.length} 个放电样本校准：基础功耗 ${Fmt.watts(median)} W';
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final theme = Theme.of(context);
    final typo = AppTypography.of(context);
    final caps = controller.sampling.capabilities;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('开机自启动', style: typo.cardTitle),
                  const SizedBox(height: 8),
                  Text(
                    '默认随当前用户登录启动；首次运行写入注册表 HKCU\\Run，之后完全由此开关控制。',
                    style: typo.caption,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        controller.autostartEnabled
                            ? Icons.check_circle
                            : Icons.cancel_outlined,
                        color: controller.autostartEnabled
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outline,
                      ),
                      const SizedBox(width: 8),
                      Text(controller.autostartEnabled ? '已开启' : '已关闭',
                          style: typo.body),
                      const Spacer(),
                      FilledButton.tonalIcon(
                        onPressed: _busy
                            ? null
                            : () => _toggleAutostart(!controller.autostartEnabled),
                        icon: Icon(controller.autostartEnabled
                            ? Icons.power_off
                            : Icons.power),
                        label: Text(
                            controller.autostartEnabled ? '关闭开机自启' : '开启开机自启'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('采集参数', style: typo.cardTitle),
                  const SizedBox(height: 4),
                  Text(
                    'TDP 与基础功耗用于估算整机功率；无硬件读数时结果标注为估算值。',
                    style: typo.caption,
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 16,
                    runSpacing: 12,
                    children: [
                      _field(_interval, '采样间隔 (秒)', Icons.timer),
                      _field(_cpuTdp, 'CPU TDP (W)', Icons.memory),
                      _field(_gpuTdp, 'GPU TDP (W)', Icons.videogame_asset),
                      _field(_base, '基础功耗 (W)', Icons.power),
                      _field(_retention, '原始数据保留 (天)', Icons.delete_sweep),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _calibrateBase,
                        icon: const Icon(Icons.tune),
                        label: const Text('用电池读数校准基线'),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.save),
                        label: const Text('保存并重启采样'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('采集能力与数据', style: typo.cardTitle),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _cap('Windows EMI 硬件计量', caps?.emi ?? false),
                      _cap('IGCL（Intel GPU 计数器）', caps?.igcl ?? false),
                      _cap('NVML（NVIDIA GPU 实测）', caps?.nvml ?? false),
                      _cap('ADL（AMD GPU 实测）', caps?.adl ?? false),
                      _cap('进程 GPU 占用（PDH 三家通用）',
                          caps?.processGpuPdh ?? false),
                      _cap('进程 CPU 占用', caps?.processCpu ?? false),
                      _cap('进程磁盘 I/O', caps?.processDisk ?? false),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text('数据目录：${AppPaths.root.path}', style: typo.caption),
                  if ((caps?.gpuPowerMethods ?? '').isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text('GPU 计数器：${caps!.gpuPowerMethods}', style: typo.caption),
                  ],
                  if ((caps?.emiChannels ?? '').isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text('EMI 通道（${caps!.emiModel}）：${caps.emiChannels}',
                        style: typo.caption),
                  ],
                  if ((caps?.note ?? '').isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(caps!.note, style: typo.caption),
                  ],
                ],
              ),
            ),
          ),
          if (_message != null) ...[
            const SizedBox(height: 12),
            Text(_message!, style: typo.body),
          ],
        ],
      ),
    );
  }

  Widget _field(TextEditingController c, String label, IconData icon) => SizedBox(
        width: 200,
        child: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: Icon(icon),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
      );

  Widget _cap(String label, bool ok) {
    final theme = Theme.of(context);
    return Chip(
      avatar: Icon(ok ? Icons.check : Icons.close,
          size: 16,
          color: ok ? theme.colorScheme.primary : theme.colorScheme.outline),
      label: Text(label),
      visualDensity: VisualDensity.compact,
    );
  }
}
