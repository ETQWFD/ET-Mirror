import 'package:flutter/material.dart';

/// ETOS 深色配色：主色 #1F6FEB，圆角 12px，不使用阴影堆砌。
class EtColors {
  static const Color bg = Color(0xFF0D1117);
  static const Color surface = Color(0xFF161B22);
  static const Color card = Color(0xFF1C2128);
  static const Color border = Color(0xFF30363D);
  static const Color borderStrong = Color(0xFF484F58);
  static const Color primary = Color(0xFF1F6FEB);
  static const Color primarySoft = Color(0x261F6FEB);
  static const Color text = Color(0xFFE6EDF3);
  static const Color muted = Color(0xFF8B949E);
  static const Color success = Color(0xFF3FB950);
  static const Color danger = Color(0xFFF85149);
  static const Color warn = Color(0xFFD29922);
}

class EtDims {
  static const double radius = 12;
  static const double gap = 16;
}

ThemeData buildEtTheme() {
  final scheme = const ColorScheme.dark(
    primary: EtColors.primary,
    onPrimary: Colors.white,
    secondary: EtColors.primary,
    onSecondary: Colors.white,
    surface: EtColors.surface,
    onSurface: EtColors.text,
    error: EtColors.danger,
    onError: Colors.white,
    outline: EtColors.border,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: EtColors.bg,
    splashFactory: NoSplash.splashFactory,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: EtColors.text,
      displayColor: EtColors.text,
    ),
    cardTheme: const CardThemeData(
      color: EtColors.card,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(EtDims.radius)),
        side: BorderSide(color: EtColors.border),
      ),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: EtColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(EtDims.radius)),
        side: BorderSide(color: EtColors.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: EtColors.bg,
      hintStyle: const TextStyle(color: EtColors.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(EtDims.radius),
        borderSide: const BorderSide(color: EtColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(EtDims.radius),
        borderSide: const BorderSide(color: EtColors.primary, width: 2),
      ),
    ),
    dividerTheme: const DividerThemeData(color: EtColors.border, thickness: 1),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: EtColors.card,
      contentTextStyle: TextStyle(color: EtColors.text),
      behavior: SnackBarBehavior.floating,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(EtColors.borderStrong),
    ),
  );
}

/// 通用卡片容器。
class EtCard extends StatelessWidget {
  const EtCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? EtColors.card,
        borderRadius: BorderRadius.circular(EtDims.radius),
        border: Border.all(color: EtColors.border),
      ),
      child: child,
    );
  }
}

/// 固定在界面左上角的 `ETOS` 品牌标签。
class ByEtBadge extends StatelessWidget {
  const ByEtBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: EtColors.primarySoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: EtColors.primary.withValues(alpha: 0.45)),
      ),
      child: const Text(
        'ETOS',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: EtColors.text,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

/// 主按钮。
class EtPrimaryButton extends StatelessWidget {
  const EtPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final child = busy
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20),
                const SizedBox(width: 8),
              ],
              Text(label),
            ],
          );
    return FilledButton(
      onPressed: busy ? null : onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: EtColors.primary,
        foregroundColor: Colors.white,
        disabledBackgroundColor: EtColors.primary.withValues(alpha: 0.4),
        minimumSize: const Size(96, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(EtDims.radius),
        ),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      child: child,
    );
  }
}

/// 次按钮（描边）。
class EtOutlinedButton extends StatelessWidget {
  const EtOutlinedButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.foreground,
    this.borderColor,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Color? foreground;
  final Color? borderColor;

  /// 手机窄屏顶部工具栏使用紧凑尺寸，保证多个按钮能排在同一行而不被裁切。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final fg = foreground ?? EtColors.text;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: fg,
        side: BorderSide(color: borderColor ?? EtColors.border),
        minimumSize: compact ? const Size(0, 38) : const Size(96, 44),
        padding: compact
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 7)
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        visualDensity: compact ? VisualDensity.compact : null,
        tapTargetSize: compact ? MaterialTapTargetSize.shrinkWrap : null,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(EtDims.radius),
        ),
        textStyle: TextStyle(
          fontSize: compact ? 14 : 15,
          fontWeight: FontWeight.w600,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 18 : 20),
            SizedBox(width: compact ? 6 : 8),
          ],
          Text(label),
        ],
      ),
    );
  }
}

/// 危险操作按钮（停止共享、断开等）。
class EtDangerButton extends StatelessWidget {
  const EtDangerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: EtColors.danger,
        foregroundColor: Colors.white,
        minimumSize: compact ? const Size(0, 38) : const Size(96, 44),
        padding: compact
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 7)
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        visualDensity: compact ? VisualDensity.compact : null,
        tapTargetSize: compact ? MaterialTapTargetSize.shrinkWrap : null,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(EtDims.radius),
        ),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 18 : 20),
            SizedBox(width: compact ? 6 : 8),
          ],
          Text(label),
        ],
      ),
    );
  }
}

/// 状态圆点 + 文案。
class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, color: EtColors.text),
          ),
        ),
      ],
    );
  }
}
