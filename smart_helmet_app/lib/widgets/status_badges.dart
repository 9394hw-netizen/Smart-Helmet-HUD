import 'package:material_ui/material_ui.dart';

import '../core/theme/app_theme.dart';

/// 模擬模式顯眼提示橫幅（嚴格區分模擬資料與實體安全帽感測資料）
class DemoModeBanner extends StatelessWidget {
  final VoidCallback onSwitchToLive;

  const DemoModeBanner({super.key, required this.onSwitchToLive});

  @override
  Widget build(BuildContext context) {
    final warning = context.hudColors.warning;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: warning.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(AppRadii.control),
        border: Border.all(color: warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: warning.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(Icons.science_outlined, color: warning, size: 16),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Demo 模擬',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: warning,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: onSwitchToLive,
            style: TextButton.styleFrom(
              foregroundColor: warning,
              backgroundColor: warning.withValues(alpha: 0.10),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.pill),
              ),
            ),
            child: const Text(
              '切換實體',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}

/// 單一狀態標籤膠囊（支援大字體不溢位與實心／柔和雙樣式）
class StatusPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool filled;

  const StatusPill({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    final fg = filled ? Colors.white : color;
    final bg = filled ? color : color.withValues(alpha: 0.12);
    final border = filled ? color : color.withValues(alpha: 0.34);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.pill),
        border: Border.all(color: border, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 統一風格精品儀表卡片容器（淺色柔和微陰影 + 細邊框；深色高對比邊框）
class HudCard extends StatelessWidget {
  final String? title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? backgroundColor;
  final Gradient? gradient;

  const HudCard({
    super.key,
    this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.trailing,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.cardPadding),
    this.borderColor,
    this.backgroundColor,
    this.gradient,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface =
        backgroundColor ??
        (isDark ? AppColors.darkSurface : AppColors.lightSurface);
    final border =
        borderColor ?? (isDark ? AppColors.darkBorder : AppColors.lightBorder);
    final accent = iconColor ?? context.hudColors.info;

    return Container(
      decoration: BoxDecoration(
        color: surface,
        gradient: gradient,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(
          color: border,
          width: borderColor != null ? 1.5 : 1.0,
        ),
        boxShadow: isDark || gradient == null
            ? null
            : const [
                BoxShadow(
                  color: Color(0x101E3A8A),
                  blurRadius: 22,
                  offset: Offset(0, 6),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: Padding(
          padding: padding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title != null) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (icon != null) ...[
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.11),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(icon, size: 17, color: accent),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title!,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty)
                            Text(
                              subtitle!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                    if (trailing != null) ...[
                      const SizedBox(width: 8),
                      trailing!,
                    ],
                  ],
                ),
                const SizedBox(height: 12),
              ],
              child,
            ],
          ),
        ),
      ),
    );
  }
}

/// 展開式次要區塊（移除預設分隔黑線，搭配圓底圖示與精簡摘要）
/// 內層以獨立 PageStorageBucket 隔離，避免祖先 ExpansionTile 的 bool 展開狀態
/// 與子樹中的 TextField / Scrollable 捲動位移快取衝突。
class HudDisclosure extends StatefulWidget {
  const HudDisclosure({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.summary,
    this.initiallyExpanded = false,
    this.onExpansionChanged,
    this.iconColor,
  });

  final String title;
  final String? summary;
  final IconData icon;
  final Color? iconColor;
  final Widget child;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;

  @override
  State<HudDisclosure> createState() => _HudDisclosureState();
}

class _HudDisclosureState extends State<HudDisclosure> {
  final PageStorageBucket _childBucket = PageStorageBucket();

  @override
  Widget build(BuildContext context) {
    final accent = widget.iconColor ?? context.hudColors.info;
    return HudCard(
      padding: EdgeInsets.zero,
      child: ExpansionTile(
        initiallyExpanded: widget.initiallyExpanded,
        onExpansionChanged: widget.onExpansionChanged,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        leading: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.11),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(widget.icon, size: 18, color: accent),
        ),
        title: Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
        subtitle: widget.summary == null || widget.summary!.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  widget.summary!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
        children: [PageStorage(bucket: _childBucket, child: widget.child)],
      ),
    );
  }
}

/// 統一風格空狀態／未連線提示卡
class HudEmptyState extends StatelessWidget {
  const HudEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.detail,
    this.action,
    this.iconColor,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final Widget? action;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final accent = iconColor ?? context.hudColors.info;
    return HudCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.10),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 24, color: accent),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (detail != null && detail!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                detail!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 12),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 統一風格等寬數據方格（耐受大字體與窄螢幕）
class HudMetricTile extends StatelessWidget {
  const HudMetricTile({
    super.key,
    required this.label,
    required this.value,
    this.accent,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? accent;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final tint = accent ?? context.hudColors.info;
    final fg = valueColor ?? Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.inner),
        border: Border.all(color: tint.withValues(alpha: 0.14)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
                color: fg,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 統一自適應鍵值明細列（大字體下絕不擠壓折行）
class HudKvRow extends StatelessWidget {
  const HudKvRow({
    super.key,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 12.5,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 6,
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: valueColor ?? Theme.of(context).colorScheme.onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
