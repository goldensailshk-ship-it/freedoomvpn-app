import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/freedoom/welcome/page.dart';
import 'package:onexray/service/shared/share/service.dart';

void main() {
  testWidgets('a link before login opens the code screen once', (tester) async {
    final links = StreamController<Uri>();
    final share = ShareService.forTesting(
      appLinks: links.stream,
      receiveWidgetUri: (_) => false,
    );
    share.startAppLinks();
    addTearDown(() async {
      share.dispose();
      await links.close();
    });
    final opened = <String>[];
    final router = GoRouter(
      initialLocation: FreedoomPath.welcome,
      routes: [
        GoRoute(
          path: FreedoomPath.welcome,
          builder: (_, _) =>
              FreedoomAppLinkGate(share: share, child: const Text('welcome')),
        ),
        GoRoute(
          path: FreedoomPath.code,
          builder: (_, state) {
            opened.add(state.extra! as String);
            return Text('code ${state.extra}');
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    final link = Uri.parse('freedoomvpn://link/abc');
    links.add(link);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    expect(find.text('code $link'), findsOneWidget);

    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('welcome'), findsOneWidget);
    expect(opened.toSet(), {link.toString()});
  });
}
