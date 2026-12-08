import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/widgets/pos_responsive.dart';

void main() {
  Future<void> pumpAtWidth(WidgetTester tester, double width) async {
    await tester.binding.setSurfaceSize(Size(width, 900));
    await tester.pumpWidget(const MaterialApp(home: SizedBox.expand()));
  }

  tearDown(() async {
    // Restore the default test viewport for subsequent tests.
    TestWidgetsFlutterBinding.ensureInitialized().window.clearPhysicalSizeTestValue();
    TestWidgetsFlutterBinding.ensureInitialized().window.clearDevicePixelRatioTestValue();
  });

  testWidgets('phone uses a single workspace pane', (tester) async {
    await pumpAtWidth(tester, 390);
    final context = tester.element(find.byType(SizedBox));
    expect(PosResponsive.isPhone(context), isTrue);
    expect(PosResponsive.workspaceColumns(context), 1);
  });

  testWidgets('tablet uses two workspace panes', (tester) async {
    await pumpAtWidth(tester, 1024);
    final context = tester.element(find.byType(SizedBox));
    expect(PosResponsive.isWideTablet(context), isTrue);
    expect(PosResponsive.isDesktop(context), isFalse);
    expect(PosResponsive.workspaceColumns(context), 2);
  });

  testWidgets('desktop uses wide workspace panes and bounded content', (tester) async {
    await pumpAtWidth(tester, 1920);
    final context = tester.element(find.byType(SizedBox));
    expect(PosResponsive.isDesktop(context), isTrue);
    expect(PosResponsive.isWideDesktop(context), isTrue);
    expect(PosResponsive.workspaceColumns(context), 3);
    expect(PosResponsive.contentMaxWidth(context), 1520);
  });
}
