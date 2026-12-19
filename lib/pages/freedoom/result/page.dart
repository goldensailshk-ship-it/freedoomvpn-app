import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/main/url.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/pages/shared/widgets/button_progress.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/test_log.dart';
import 'package:url_launcher/url_launcher.dart';

/// Where to go after the login result.
sealed class ResultNext {
  const ResultNext();
}

class ResultToConnect extends ResultNext {
  const ResultToConnect();
}

class ResultChooseLink extends ResultNext {
  const ResultChooseLink(this.links);

  final List<SubscriptionLink> links;
}

class ResultState {
  const ResultState({this.config, this.busy = false, this.error, this.next});

  final AppRemoteConfig? config;
  final bool busy;
  final Object? error;
  final ResultNext? next;

  ResultState copyWith({
    AppRemoteConfig? config,
    bool? busy,
    Object? error,
    ResultNext? next,
  }) => ResultState(
    config: config ?? this.config,
    busy: busy ?? this.busy,
    error: error,
    next: next,
  );
}

class ResultController extends PageCubit<ResultState> {
  ResultController(
    this.session, {
    this._syncSource = FreedoomSubscriptionSource.sync,
  }) : super(const ResultState()) {
    _loadConfig();
  }

  final FreedoomSessionService session;

  /// Saves the signed configuration as the App's provider profiles.
  final Future<void> Function() _syncSource;

  Future<void> syncSource() => _syncSource();

  Future<void> _loadConfig() async {
    try {
      emit(state.copyWith(config: await session.remoteConfig()));
    } on Exception {
      // Without it the payment hint shows no bot button.
    }
  }

  /// Accounts with several links choose one; otherwise the config is fetched.
  Future<void> proceed() async {
    emit(state.copyWith(busy: true));
    try {
      // The whole step has one deadline: with another VPN app switching
      // tunnels, a request can stall without an error on any one route.
      final next = await _resolve().timeout(stepTimeout);
      emit(state.copyWith(busy: false, next: next));
    } on Object catch (error, stack) {
      // Any failure, not only exceptions, ends the wait: the button comes
      // back with the error under it, so the step can be retried.
      if (freedoomTestBuild) {
        unawaited(
          FreedoomTestLog.instance.add('login_error', {
            'error': '$error',
            'stack': '$stack'.split('\n').take(15).join('\n'),
          }),
        );
      }
      emit(state.copyWith(busy: false, error: error));
    }
  }

  Future<ResultNext> _resolve() async {
    final current = await session.load();
    if (current.scope == TokenScope.account) {
      final info = await session.subscription();
      if (info.links.length > 1) {
        return ResultChooseLink(info.links);
      }
      if (info.links.length == 1) {
        await session.chooseLink(info.links.single.number);
      }
    }
    await syncSource();
    return const ResultToConnect();
  }

  /// The «Продолжить» step never keeps the screen waiting longer than this:
  /// after it the button comes back with an error and can be retried.
  static const stepTimeout = Duration(seconds: 45);
}

/// Bot address from the remote config; `null` when unknown.
Uri? freedoomBotUri(AppRemoteConfig? config, {String? start}) {
  final bot = config?.botUsername;
  if (bot == null) {
    return null;
  }
  return Uri.https('t.me', '/$bot', start == null ? null : {'start': start});
}

/// Login result: the message about the device trial from the API, and the
/// payment hint when the trial is short.
class FreedoomResultPage extends StatelessWidget {
  const FreedoomResultPage({super.key, this.transfer});

  final TrialTransfer? transfer;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => ResultController(FreedoomServices.instance.session),
    child: BlocConsumer<ResultController, ResultState>(
      listenWhen: (previous, next) => next.next != null,
      listener: (context, state) => switch (state.next) {
        ResultToConnect() => context.go(RouterPath.connect),
        ResultChooseLink(:final links) => context.go(
          FreedoomPath.links,
          extra: links,
        ),
        null => null,
      },
      builder: (context, state) => FreedoomResultView(
        state: state,
        transfer: transfer,
        onContinue: context.read<ResultController>().proceed,
        onOpen: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
      ),
    ),
  );
}

class FreedoomResultView extends StatelessWidget {
  const FreedoomResultView({
    super.key,
    required this.state,
    required this.transfer,
    required this.onContinue,
    required this.onOpen,
  });

  final ResultState state;
  final TrialTransfer? transfer;
  final VoidCallback onContinue;
  final ValueChanged<Uri> onOpen;

  bool get _shortTrial =>
      transfer?.result == TrialTransferResult.used ||
      transfer?.result == TrialTransferResult.oneDevice;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final text = transfer?.text ?? '';
    final config = state.config;
    final bot = freedoomBotUri(config);
    final error = state.error;
    return FreedoomScaffold(
      title: l.fvResultTitle,
      children: [
        const SizedBox(height: 24),
        Icon(
          LucideIcons.circleCheck,
          size: 56,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: 24),
        if (text.isNotEmpty)
          Text(
            text,
            key: const ValueKey('freedoom-transfer-text'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge,
          ),
        if (_shortTrial) ...[
          const SizedBox(height: 24),
          if (config?.paymentsEnabled ?? false) ...[
            if (bot != null)
              OutlinedButton(
                key: const ValueKey('freedoom-pay-bot'),
                onPressed: () => onOpen(freedoomBotUri(config, start: 'pay')!),
                child: Text(l.fvPayInBot),
              ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const ValueKey('freedoom-pay-site'),
              onPressed: () => onOpen(
                FreedoomServices.instance.endpoints.endpoints.site.first,
              ),
              child: Text(l.fvPayOnSite),
            ),
          ] else ...[
            Text(
              l.fvPayHint,
              key: const ValueKey('freedoom-pay-hint'),
              textAlign: TextAlign.center,
            ),
            if (bot != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                key: const ValueKey('freedoom-open-bot'),
                onPressed: () => onOpen(bot),
                child: Text(l.fvOpenBot),
              ),
            ],
          ],
        ],
        const SizedBox(height: 32),
        FilledButton(
          key: const ValueKey('freedoom-result-continue'),
          onPressed: state.busy ? null : onContinue,
          child: ButtonProgress(busy: state.busy, child: Text(l.fvContinue)),
        ),
        FreedoomErrorText(error == null ? null : freedoomErrorText(l, error)),
        // FreedoomVPN Test only: the journal, if this step fails.
        if (freedoomTestBuild && error != null)
          TextButton(
            key: const ValueKey('freedoom-test-debug-link'),
            onPressed: () => context.push(FreedoomPath.debug),
            child: const Text('Отладка (тест)'),
          ),
      ],
    );
  }
}
