import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/ui/widgets.dart';

void main() {
  test('isSecondaryPluginId classifies modules and Stremio addons', () {
    expect(isSecondaryPluginId('foo'), isFalse);
    expect(isSecondaryPluginId('foo@bar'), isTrue);
    expect(isSecondaryPluginId('@stremio/x', stremioRole: 'secondaryHome'), isTrue);
    expect(isSecondaryPluginId('@stremio/x', stremioRole: 'primaryHome'), isFalse);
  });

  testWidgets('PluginSourceSwitch shows Primary and Secondary', (tester) async {
    var secondary = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PluginSourceSwitch(
          showSecondary: secondary,
          onChanged: (v) => secondary = v,
        ),
      ),
    ));
    expect(find.text('Primary'), findsOneWidget);
    expect(find.text('Secondary'), findsOneWidget);
  });

  testWidgets('PluginSourceSwitch taps move selection', (tester) async {
    var secondary = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => PluginSourceSwitch(
            showSecondary: secondary,
            onChanged: (v) => setState(() => secondary = v),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Secondary'));
    await tester.pump();
    expect(secondary, isTrue);
    await tester.tap(find.text('Primary'));
    await tester.pump();
    expect(secondary, isFalse);
  });
}
