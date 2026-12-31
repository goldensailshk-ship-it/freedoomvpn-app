import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/main/url.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/pages/theme/color.dart';
import 'package:onexray/pages/shared/widgets/button_progress.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/shared/share/service.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';

class WelcomeState {
  const WelcomeState({
    this.trialDays,
    this.trialBusy = false,
    this.trialEnded = false,
    this.error,
  });

  /// Device trial length from `GET /app/config`; `null` until known.
  final int? trialDays;
  final bool trialBusy;

  /// The backend said this device already used its trial.
  final bool trialEnded;
  final Object? error;

  WelcomeState copyWith({
    int? trialDays,
    bool? trialBusy,
    bool? trialEnded,
    Object? error,
    bool clearError = false,
  }) => WelcomeState(
    trialDays: trialDays ?? this.trialDays,
    trialBusy: trialBusy ?? this.trialBusy,
    trialEnded: trialEnded ?? this.trialEnded,
    error: clearError ? null : error ?? this.error,
  );
}

class WelcomeController extends PageCubit<WelcomeState> {
  WelcomeController(
    this.session, {
    this._syncSource = FreedoomSubscriptionSource.sync,
  }) : super(const WelcomeState()) {
    _loadConfig();
  }

  final FreedoomSessionService session;

  /// Saves the signed configuration as the App's provider profiles.
  final Future<void> Function() _syncSource;

  Future<void> syncSource() => _syncSource();

  Future<void> _loadConfig() async {
    try {
      final config = await session.remoteConfig();
      emit(state.copyWith(trialDays: config.trialDays));
    } on Exception {
      // The button then shows the text without a number.
    }
  }

  /// Starts the device trial; returns whether the App may go on.
  Future<bool> startTrial() async {
    emit(state.copyWith(trialBusy: true, clearError: true));
    try {
      // Without a session the source download starts the device trial.
      await syncSource();
      emit(state.copyWith(trialBusy: false));
      return true;
    } on FreedoomApiException catch (error) {
      final ended = error.code == 'trial_device_used';
      emit(
        state.copyWith(
          trialBusy: false,
          trialEnded: ended,
          error: ended ? null : error,
        ),
      );
    } on Exception catch (error) {
      emit(state.copyWith(trialBusy: false, error: error));
    }
    return false;
  }
}

/// First launch: device trial without registration or a login.
class FreedoomWelcomePage extends StatelessWidget {
  const FreedoomWelcomePage({super.key});

  @override
  Widget build(BuildContext context) => FreedoomAppLinkGate(
    child: BlocProvider(
      create: (_) => WelcomeController(FreedoomServices.instance.session),
      child: BlocBuilder<WelcomeController, WelcomeState>(
        builder: (context, state) => FreedoomWelcomeView(
          state: state,
          onTrial: () async {
            final controller = context.read<WelcomeController>();
            if (await controller.startTrial() && context.mounted) {
              context.go(RouterPath.connect);
            }
          },
          onTelegram: () => context.push(FreedoomPath.telegram),
          onCode: () => context.push(FreedoomPath.code),
          onEmail: () => context.push(FreedoomPath.email),
        ),
      ),
    ),
  );
}

/// Opens a link that started the App (family link, `freedoomvpn://`) on the
/// code screen before a session exists; the main shell handles them later.
class FreedoomAppLinkGate extends StatefulWidget {
  const FreedoomAppLinkGate({super.key, required this.child, this.share});

  final Widget child;
  final ShareService? share;

  @override
  State<FreedoomAppLinkGate> createState() => _FreedoomAppLinkGateState();
}

class _FreedoomAppLinkGateState extends State<FreedoomAppLinkGate> {
  late final _share = widget.share ?? ShareService();
  StreamSubscription<void>? _changes;
  IncomingAppLink? _active;

  @override
  void initState() {
    super.initState();
    _changes = _share.pendingAppLinksChanged.listen((_) => _drain());
    WidgetsBinding.instance.addPostFrameCallback((_) => _drain());
  }

  Future<void> _drain() async {
    if (!mounted || _active != null) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    final event = _share.claimNextAppLink();
    if (event == null) return;
    _active = event;
    try {
      await context.push(FreedoomPath.code, extra: event.uri.toString());
    } finally {
      _share.finishAppLink(event);
      _active = null;
      if (mounted) unawaited(_drain());
    }
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class FreedoomWelcomeView extends StatelessWidget {
  const FreedoomWelcomeView({
    super.key,
    required this.state,
    required this.onTrial,
    required this.onTelegram,
    required this.onCode,
    required this.onEmail,
    this.testBuild = freedoomTestBuild,
  });

  /// FreedoomVPN Test: only the panel subscription link (no backend).
  final bool testBuild;

  final WelcomeState state;
  final VoidCallback onTrial;
  final VoidCallback onTelegram;
  final VoidCallback onCode;
  final VoidCallback onEmail;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final days = state.trialDays;
    final error = state.error;
    return FreedoomScaffold(
      title: FreedoomConstants.appName,
      children: [
        const SizedBox(height: 24),
        Icon(LucideIcons.shieldCheck, size: 72, color: FreedoomColors.sun),
        const SizedBox(height: 16),
        Text(
          FreedoomConstants.appName,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineMedium,
        ),
        const SizedBox(height: 8),
        Text(
          l.fvWelcomeSubtitle,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge,
        ),
        const SizedBox(height: 40),
        if (testBuild) ...[
          // FreedoomVPN Test only (test run without the backend).
          const Text(
            'Тестовая сборка для пробного пуска: без входа, пробного '
            'периода и оплаты. Вставьте ссылку подписки из панели '
            '(https://panel.freedoomnetwork.org/api/sub/…).',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('freedoom-test-link'),
            onPressed: onCode,
            child: const Text('Вставить ссылку подписки'),
          ),
        ] else ...[
          if (state.trialEnded)
            Text(
              l.fvTrialEnded,
              key: const ValueKey('freedoom-trial-ended'),
              textAlign: TextAlign.center,
            )
          else
            FilledButton(
              key: const ValueKey('freedoom-trial'),
              onPressed: state.trialBusy ? null : onTrial,
              child: ButtonProgress(
                busy: state.trialBusy,
                child: Text(days == null ? l.fvTryFree : l.fvTryFreeDays(days)),
              ),
            ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('freedoom-telegram'),
            onPressed: onTelegram,
            icon: const Icon(LucideIcons.send),
            label: Text(l.fvLoginTelegram),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const ValueKey('freedoom-code'),
            onPressed: onCode,
            child: Text(l.fvHaveCodeOrLink),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const ValueKey('freedoom-email'),
            onPressed: onEmail,
            child: Text(l.fvNoTelegramEmail, textAlign: TextAlign.center),
          ),
        ],
        FreedoomErrorText(error == null ? null : freedoomErrorText(l, error)),
      ],
    );
  }
}
