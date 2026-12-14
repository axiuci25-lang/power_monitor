import 'package:material_ui/material_ui.dart';

// 字阶 token：所有页面只允许通过语义角色取样式，禁止裸 TextStyle / 裸 Text。
// 同一角色全应用只有一种样式，避免标题、数值、说明各页各写一套。
@immutable
final class AppTypography extends ThemeExtension<AppTypography> {
  const AppTypography({
    required this.pageTitle,
    required this.cardTitle,
    required this.metricLabel,
    required this.metricValue,
    required this.metricUnit,
    required this.rowLabel,
    required this.rowValue,
    required this.caption,
    required this.body,
  });

  /// 页面主标题。
  final TextStyle pageTitle;

  /// 卡片标题。
  final TextStyle cardTitle;

  /// 指标卡片的标签。
  final TextStyle metricLabel;

  /// 指标卡片的主数值。
  final TextStyle metricValue;

  /// 指标卡片的单位。
  final TextStyle metricUnit;

  /// 列表行的名称。
  final TextStyle rowLabel;

  /// 列表行的数值。
  final TextStyle rowValue;

  /// 卡片下方的补充说明。
  final TextStyle caption;

  /// 正文。
  final TextStyle body;

  static AppTypography of(BuildContext context) =>
      Theme.of(context).extension<AppTypography>()!;

  @override
  AppTypography copyWith({
    TextStyle? pageTitle,
    TextStyle? cardTitle,
    TextStyle? metricLabel,
    TextStyle? metricValue,
    TextStyle? metricUnit,
    TextStyle? rowLabel,
    TextStyle? rowValue,
    TextStyle? caption,
    TextStyle? body,
  }) =>
      AppTypography(
        pageTitle: pageTitle ?? this.pageTitle,
        cardTitle: cardTitle ?? this.cardTitle,
        metricLabel: metricLabel ?? this.metricLabel,
        metricValue: metricValue ?? this.metricValue,
        metricUnit: metricUnit ?? this.metricUnit,
        rowLabel: rowLabel ?? this.rowLabel,
        rowValue: rowValue ?? this.rowValue,
        caption: caption ?? this.caption,
        body: body ?? this.body,
      );

  @override
  AppTypography lerp(ThemeExtension<AppTypography>? other, double t) {
    if (other is! AppTypography) return this;
    return AppTypography(
      pageTitle: TextStyle.lerp(pageTitle, other.pageTitle, t)!,
      cardTitle: TextStyle.lerp(cardTitle, other.cardTitle, t)!,
      metricLabel: TextStyle.lerp(metricLabel, other.metricLabel, t)!,
      metricValue: TextStyle.lerp(metricValue, other.metricValue, t)!,
      metricUnit: TextStyle.lerp(metricUnit, other.metricUnit, t)!,
      rowLabel: TextStyle.lerp(rowLabel, other.rowLabel, t)!,
      rowValue: TextStyle.lerp(rowValue, other.rowValue, t)!,
      caption: TextStyle.lerp(caption, other.caption, t)!,
      body: TextStyle.lerp(body, other.body, t)!,
    );
  }
}

// Material 3 主题（seed 色 0xFF6750A4），跟随系统深浅色。
abstract final class AppThemes {
  static const _seed = Color(0xFF6750A4);

  static ThemeData get light => _build(Brightness.light);
  static ThemeData get dark => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: _seed,
        brightness: brightness,
      ),
    );
    final t = base.textTheme;
    // 数值统一等宽数字：实时刷新时数字宽度不变，读数不再左右抖动。
    const tabular = [FontFeature.tabularFigures()];
    return base.copyWith(
      extensions: [
        AppTypography(
          pageTitle: t.headlineSmall!,
          cardTitle: t.titleMedium!,
          metricLabel: t.labelLarge!,
          metricValue: t.headlineMedium!.copyWith(fontFeatures: tabular),
          metricUnit: t.labelMedium!,
          rowLabel: t.bodyMedium!,
          rowValue: t.labelMedium!.copyWith(fontFeatures: tabular),
          caption: t.bodySmall!,
          body: t.bodyMedium!,
        ),
      ],
    );
  }
}
