import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Crashlytics (iOS 1.1.21) — "Bad state: No element", arin_shell.dart:611.
/// Widget'a dokununca iOS `arin://widget/prayer` bağlantısını açıyor, Flutter
/// bunu router'a iletiyordu. Router tanımadığı bağlantıda hata sayfasına
/// geçerken rota listesi boş kalıyor, ana kabuk o anda canPop() çağırıyordu.
///
/// Buradaki kurulum app_router.dart + arin_shell.dart yapısının küçük kopyasıdır.
class _Shell extends StatelessWidget {
  const _Shell({required this.guarded, required this.child});

  final bool guarded;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    GoRouterState.of(context); // ArinShell gibi rota değişimini dinler.
    final router = GoRouter.of(context);
    final canPop =
        (!guarded || router.routerDelegate.currentConfiguration.isNotEmpty) &&
        router.canPop();
    return Column(
      children: [
        Text('canPop=$canPop'),
        Expanded(child: child),
      ],
    );
  }
}

class _ErrorHome extends StatefulWidget {
  const _ErrorHome();

  @override
  State<_ErrorHome> createState() => _ErrorHomeState();
}

class _ErrorHomeState extends State<_ErrorHome> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.go('/home');
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}

Future<Object?> _firstErrorAfterWidgetLink(
  WidgetTester t, {
  required bool guarded,
}) async {
  final router = GoRouter(
    navigatorKey: GlobalKey<NavigatorState>(),
    initialLocation: '/home',
    routes: [
      ShellRoute(
        navigatorKey: GlobalKey<NavigatorState>(),
        builder: (_, _, child) => _Shell(guarded: guarded, child: child),
        routes: [
          GoRoute(
            path: '/home',
            pageBuilder: (_, state) =>
                CupertinoPage(key: state.pageKey, child: const Text('home')),
          ),
        ],
      ),
    ],
    errorBuilder: (_, _) => const _ErrorHome(),
  );
  addTearDown(router.dispose);
  await t.pumpWidget(MaterialApp.router(routerConfig: router));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);

  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/navigation',
    const JSONMethodCodec().encodeMethodCall(
      const MethodCall('pushRouteInformation', {
        'location': 'arin://widget/prayer?homeWidget=true',
        'state': null,
      }),
    ),
    (_) {},
  );
  await t.pump();
  return t.takeException();
}

void main() {
  testWidgets('korumasız kabuk widget bağlantısında çöker', (t) async {
    final error = await _firstErrorAfterWidgetLink(t, guarded: false);
    expect(
      error,
      isA<StateError>().having((e) => e.message, 'message', 'No element'),
    );
  });

  testWidgets('korumalı kabuk widget bağlantısında çökmez', (t) async {
    expect(await _firstErrorAfterWidgetLink(t, guarded: true), isNull);
  });

  test('iOS bağlantıları Flutter router\'ına iletilmez', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(
      plist,
      matches(RegExp(r'<key>FlutterDeepLinkingEnabled</key>\s*<false/>')),
    );
  });
}
