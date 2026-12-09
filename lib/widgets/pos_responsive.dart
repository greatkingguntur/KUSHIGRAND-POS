import 'package:flutter/widgets.dart';

/// Shared responsive rules for phones and tablets.
abstract final class PosResponsive {
  static double width(BuildContext context) => MediaQuery.sizeOf(context).width;
  static bool isPhone(BuildContext context) => width(context) < 600;
  static bool isNarrowPhone(BuildContext context) => width(context) < 360;
  static bool isTablet(BuildContext context) => width(context) >= 600;
  static bool isWideTablet(BuildContext context) => width(context) >= 900;
  static bool isDesktop(BuildContext context) => width(context) >= 1200;
  static bool isWideDesktop(BuildContext context) => width(context) >= 1600;

  /// Shared maximum content width keeps wide browser layouts readable while
  /// allowing the same pages to fill phone/tablet screens naturally.
  static double contentMaxWidth(BuildContext context) {
    final available = width(context);
    if (available >= 1600) return 1520;
    if (available >= 1200) return 1320;
    return available;
  }

  /// Number of side-by-side workspace panes at common viewport widths.
  /// Pages may use this for layout only; it must not alter POS behavior.
  static int workspaceColumns(BuildContext context) {
    final available = width(context);
    if (available >= 1440) return 3;
    if (available >= 900) return 2;
    return 1;
  }

  static double pagePadding(BuildContext context) {
    final available = width(context);
    if (available < 360) return 10;
    if (available < 600) return 12;
    if (available < 900) return 18;
    return 24;
  }

  static double dialogWidth(BuildContext context, {double maxWidth = 560}) =>
      (width(context) - 32).clamp(0.0, maxWidth).toDouble();

  static EdgeInsets dialogInset(BuildContext context) => EdgeInsets.symmetric(
    horizontal: width(context) < 360 ? 8 : 16, vertical: 16);

  static int gridColumns(BoxConstraints constraints, {
    int phone = 2, int tablet = 3, int wide = 4,
  }) {
    if (constraints.maxWidth >= 1100) return wide;
    if (constraints.maxWidth >= 650) return tablet;
    return phone;
  }
}
