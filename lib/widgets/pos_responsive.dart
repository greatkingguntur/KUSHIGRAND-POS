import 'package:flutter/material.dart';

/// Shared responsive rules for phones and tablets.
abstract final class PosResponsive {
  static double width(BuildContext context) => MediaQuery.sizeOf(context).width;
  static bool isPhone(BuildContext context) => width(context) < 600;
  static bool isNarrowPhone(BuildContext context) => width(context) < 360;
  static bool isTablet(BuildContext context) => width(context) >= 600;
  static bool isWideTablet(BuildContext context) => width(context) >= 900;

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
