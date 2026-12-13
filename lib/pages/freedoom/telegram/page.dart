import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:url_launcher/url_launcher.dart';

enum TelegramPhase { starting, waiting, denied, expired, failed, confirmed }

class TelegramState {
  const TelegramState({
    this.phase = TelegramPhase.starting,
    this.deepLink,
    this.transfer,
    this.error,
  });

  final TelegramPhase phase;
  final Uri? deepLink;
  final TrialTransfer? transfer;
  final Object? error;
}

/// Telegram login: opens the bot by deep link and polls the status every
/// [interval] while the screen is open, and at once when the App returns.
class TelegramController extends PageCubit<TelegramState>
    with WidgetsBindingObserver {
  TelegramController(
    this.session, {
    this.openLink = _openExternal,
    this.interval = const Duration(seconds: 2),
    bool autoStart = true,
  }) : super(const TelegramState()) {
    WidgetsBinding.instance.addObserver(this);
    if (autoStart) {
      start();
    }
  }

  final FreedoomSessionService session;
  final Future<bool> Function(Uri) openLink;
  final Duration interval;

  Timer? _timer;
  String? _loginId;
  DateTime? _deadline;
  bool _polling = false;

  static Future<bool> _openExternal(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  Future<void> start() async {
    _timer?.cancel();
    emit(const TelegramState());
    try {
      final started = await session.startTelegramLogin();
      _loginId = started.loginId;
      _deadline = DateTime.now().add(started.expiresIn);
      emit(
        TelegramState(phase: TelegramPhase.waiting, deepLink: started.deepLink),
      );
      await openLink(started.deepLink);
      _timer = Timer.periodic(interval, (_) => poll());
    } on Exception catch (error) {
      emit(TelegramState(phase: TelegramPhase.failed, error: error));
    }
  }

  Future<void> reopen() async {
    final link = state.deepLink;
    if (link != null) {
      await openLink(link);
    }
  }

  Future<void> poll() async {
    final id = _loginId;
    if (id == null || _polling || state.phase != TelegramPhase.waiting) {
      return;
    }
    final deadline = _deadline;
    if (deadline != null && DateTime.now().isAfter(deadline)) {
      _finish(TelegramPhase.expired);
      return;
    }
    _polling = true;
    try {
      final result = await session.pollTelegramLogin(id);
      switch (result.status) {
        case TelegramLoginStatus.pending:
          break;
        case TelegramLoginStatus.confirmed:
          _finish(TelegramPhase.confirmed, transfer: result.transfer);
        case TelegramLoginStatus.denied:
          _finish(TelegramPhase.denied);
        case TelegramLoginStatus.expired:
          _finish(TelegramPhase.expired);
      }
    } on Exception {
      // A missed poll is retried on the next tick.
    } finally {
      _polling = false;
    }
  }

  void _finish(TelegramPhase phase, {TrialTransfer? transfer}) {
    _timer?.cancel();
    emit(
      TelegramState(phase: phase, deepLink: state.deepLink, transfer: transfer),
    );
  }

  @override
  // ignore: avoid_renaming_method_parameters, `state` is the Cubit state here.
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (lifecycle == AppLifecycleState.resumed) {
      poll();
    }
  }

  @override
  Future<void> disposePageResources() async {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }
}

class FreedoomTelegramPage extends StatelessWidget {
  const FreedoomTelegramPage({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => TelegramController(FreedoomServices.instance.session),
    child: BlocConsumer<TelegramController, TelegramState>(
      listenWhen: (previous, next) => next.phase == TelegramPhase.confirmed,
      listener: (context, state) =>
          context.go(FreedoomPath.result, extra: state.transfer),
      builder: (context, state) {
        final controller = context.read<TelegramController>();
        return FreedoomTelegramView(
          state: state,
          onReopen: controller.reopen,
          onRetry: controller.start,
          onCancel: () => context.pop(),
        );
      },
    ),
  );
}

class FreedoomTelegramView extends StatelessWidget {
  const FreedoomTelegramView({
    super.key,
    required this.state,
    required this.onReopen,
    required this.onRetry,
    required this.onCancel,
  });

  final TelegramState state;
  final VoidCallback onReopen;
  final VoidCallback onRetry;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final waiting =
        state.phase == TelegramPhase.waiting ||
        state.phase == TelegramPhase.starting;
    final problem = switch (state.phase) {
      TelegramPhase.denied => l.fvTelegramDenied,
      TelegramPhase.expired => l.fvTelegramExpired,
      TelegramPhase.failed => freedoomErrorText(l, state.error ?? ''),
      _ => null,
    };
    return FreedoomScaffold(
      title: l.fvTelegramWaitTitle,
      children: [
        const SizedBox(height: 24),
        Icon(LucideIcons.send, size: 56, color: theme.colorScheme.primary),
        const SizedBox(height: 24),
        Text(
          l.fvTelegramWaitText,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge,
        ),
        const SizedBox(height: 32),
        if (waiting) ...[
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 32),
          OutlinedButton(
            key: const ValueKey('freedoom-telegram-reopen'),
            onPressed: state.deepLink == null ? null : onReopen,
            child: Text(l.fvTelegramOpenAgain),
          ),
        ] else
          FilledButton(
            key: const ValueKey('freedoom-telegram-retry'),
            onPressed: onRetry,
            child: Text(l.fvTryAgain),
          ),
        const SizedBox(height: 12),
        TextButton(onPressed: onCancel, child: Text(l.fvCancel)),
        FreedoomErrorText(problem),
      ],
    );
  }
}
