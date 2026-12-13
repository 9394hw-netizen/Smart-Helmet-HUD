import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// 判斷目前是否為 macOS 原生桌面環境
bool get isMacOSPlatform =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// 桌面寬視窗置中內容容器：在寬螢幕上收斂閱讀寬度、留出舒適水平邊距；窄螢幕／手機維持 100% 滿版。
class DesktopPageContainer extends StatelessWidget {
  const DesktopPageContainer({
    super.key,
    required this.child,
    this.maxWidth = 960,
    this.wideHorizontalPadding = 24,
  });

  final Widget child;
  final double maxWidth;
  final double wideHorizontalPadding;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 740) return child;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: wideHorizontalPadding),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// 桌面雙欄自適應排版：寬度達標時左右並排，窄視窗自動折回單欄。
class DesktopTwoColumn extends StatelessWidget {
  const DesktopTwoColumn({
    super.key,
    required this.left,
    required this.right,
    this.breakpoint = 840,
    this.leftFlex = 1,
    this.rightFlex = 1,
    this.gap = 16,
  });

  final Widget left;
  final Widget right;
  final double breakpoint;
  final int leftFlex;
  final int rightFlex;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < breakpoint) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              left,
              SizedBox(height: gap),
              right,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: leftFlex, child: left),
            SizedBox(width: gap),
            Expanded(flex: rightFlex, child: right),
          ],
        );
      },
    );
  }
}
