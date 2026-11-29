import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/main.dart';

void main() {
  testWidgets('renders the KUSHIGRAND POS foundation', (tester) async {
    await tester.pumpWidget(const KushiGrandPosApp());

    expect(find.text('KUSHIGRAND POS'), findsOneWidget);
    expect(find.text('Restaurant overview'), findsOneWidget);
    expect(find.text('Project foundation created'), findsOneWidget);
    expect(find.text('Today’s sales'), findsOneWidget);
  });
}
