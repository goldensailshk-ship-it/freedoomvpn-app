import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/pages/freedoom/result/page.dart';
import 'package:onexray/service/freedoom/session_service.dart';

class _Session extends Fake implements FreedoomSessionService {
  @override
  Future<FreedoomSession> load() async => const FreedoomSession();

  @override
  Future<AppRemoteConfig> remoteConfig() async => throw Exception('offline');
}

class _HangingSession extends _Session {
  @override
  Future<FreedoomSession> load() => Completer<FreedoomSession>().future;
}

void main() {
  test('a failed sync ends the wait and shows the error', () async {
    final controller = ResultController(
      _Session(),
      syncSource: () async => throw StateError('broken profile'),
    );
    addTearDown(controller.close);
    await controller.proceed();
    expect(controller.state.busy, isFalse);
    expect(controller.state.error, isA<StateError>());
    expect(controller.state.next, isNull);
  });

  test('a sync that never ends times out', () {
    fakeAsync((async) {
      final controller = ResultController(
        _Session(),
        syncSource: () => Completer<void>().future,
      );
      unawaited(controller.proceed());
      async.elapse(ResultController.stepTimeout + const Duration(seconds: 1));
      expect(controller.state.busy, isFalse);
      expect(controller.state.error, isA<TimeoutException>());
      unawaited(controller.close());
    });
  });

  test('a session read that never ends times out too', () {
    fakeAsync((async) {
      final controller = ResultController(
        _HangingSession(),
        syncSource: () async {},
      );
      unawaited(controller.proceed());
      async.elapse(ResultController.stepTimeout + const Duration(seconds: 1));
      expect(controller.state.busy, isFalse);
      expect(controller.state.error, isA<TimeoutException>());
      unawaited(controller.close());
    });
  });

  test('a successful sync goes on to the main screen', () async {
    final controller = ResultController(_Session(), syncSource: () async {});
    addTearDown(controller.close);
    await controller.proceed();
    expect(controller.state.busy, isFalse);
    expect(controller.state.next, isA<ResultToConnect>());
  });
}
