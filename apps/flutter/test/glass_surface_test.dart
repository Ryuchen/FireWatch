import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firewatch/design/glass_surface.dart';

void main() {
  testWidgets('chrome keeps its bounds and disables blur for high contrast',
      (tester) async {
    for (final contrast in [false, true]) {
      await tester.pumpWidget(MediaQuery(
          data: MediaQueryData(highContrast: contrast),
          child: const Center(
              child: GlassSurface(
                  width: 240,
                  height: 48,
                  base: Color(0xff183344),
                  accent: Color(0xff55bbff),
                  child: SizedBox()))));
      expect(tester.getSize(find.byType(GlassSurface)), const Size(240, 48));
      expect(find.byType(BackdropFilter),
          contrast ? findsNothing : findsOneWidget);
    }
  });
}
