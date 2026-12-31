import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/result/page.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/pages/theme/color.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:url_launcher/url_launcher.dart';

/// What the main screen and the settings show about the account (owner,
/// 31.12.2026): a device trial can log in at any time — for example after
/// paying in the bot — without waiting for the trial to end.
@immutable
class FreedoomAccountView {
  const FreedoomAccountView({
    required this.deviceTrial,
    required this.loggedIn,
    this.trialEnds,
  });

  /// Device trial without a login (tokens of scope `device`).
  final bool deviceTrial;

  /// Telegram or email account, or a family link.
  final bool loggedIn;

  /// End of the device trial, when known.
  final DateTime? trialEnds;

  bool trialOver(DateTime now) =>
      deviceTrial && trialEnds != null && !now.isBefore(trialEnds!);

  static FreedoomAccountView of(FreedoomSession session) {
    final config = session.config;
    final device =
        session.scope == TokenScope.device ||
        (session.tokens == null &&
            (session.trialExpiresAt != null ||
                config?.scope == ConfigScope.device));
    return FreedoomAccountView(
      deviceTrial: device && !session.isLoggedIn,
      loggedIn: session.isLoggedIn,
      trialEnds: session.trialExpiresAt ?? config?.expiresAt,
    );
  }
}

/// «1 д 5 ч», «5 ч», «12 мин» until [end].
String freedoomTimeLeft(AppLocalizations l, DateTime end, DateTime now) {
  final left = end.difference(now);
  if (left.inHours >= 24) {
    return l.fvTimeDaysHours(left.inDays, left.inHours % 24);
  }
  if (left.inHours >= 1) {
    return l.fvTimeHours(left.inHours);
  }
  return l.fvTimeMinutes(left.inMinutes < 1 ? 1 : left.inMinutes);
}

/// Reloads [FreedoomAccountView] when the session changes and once a
/// minute (the trial time left).
class FreedoomAccountBuilder extends StatefulWidget {
  const FreedoomAccountBuilder({
    super.key,
    required this.builder,
    this.session,
    this.now,
  });

  final Widget Function(
    BuildContext context,
    FreedoomAccountView? view,
    DateTime now,
  )
  builder;

  /// Tests inject the session and the clock.
  final FreedoomSessionService? session;
  final DateTime Function()? now;

  @override
  State<FreedoomAccountBuilder> createState() => _FreedoomAccountBuilderState();
}

class _FreedoomAccountBuilderState extends State<FreedoomAccountBuilder> {
  late final FreedoomSessionService _session =
      widget.session ?? FreedoomServices.instance.session;
  FreedoomAccountView? _view;
  Timer? _timer;

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _session.changes.addListener(_load);
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final session = await _session.load();
      if (mounted) setState(() => _view = FreedoomAccountView.of(session));
    } on Exception {
      // Nothing to show: the main screen works as before.
    }
  }

  @override
  void dispose() {
    _session.changes.removeListener(_load);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _view, _now());
}

/// «Вход в аккаунт»: the three logins of the welcome screen.
Future<void> showFreedoomLoginSheet(BuildContext context) {
  final l = AppLocalizations.of(context)!;
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          key: const ValueKey('freedoom-login-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.fvLoginTitle, style: Theme.of(sheet).textTheme.titleLarge),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('freedoom-sheet-telegram'),
              onPressed: () {
                Navigator.of(sheet).pop();
                unawaited(context.push(FreedoomPath.telegram));
              },
              icon: const Icon(LucideIcons.send),
              label: Text(l.fvLoginTelegram),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const ValueKey('freedoom-sheet-code'),
              onPressed: () {
                Navigator.of(sheet).pop();
                unawaited(context.push(FreedoomPath.code));
              },
              child: Text(l.fvHaveCodeOrLink),
            ),
            const SizedBox(height: 8),
            TextButton(
              key: const ValueKey('freedoom-sheet-email'),
              onPressed: () {
                Navigator.of(sheet).pop();
                unawaited(context.push(FreedoomPath.email));
              },
              child: Text(l.fvNoTelegramEmail, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Main screen, device trial: time left and the login (screen 2 of the
/// owner's mock-ups, 31.12.2026). Nothing for accounts and family links.
class FreedoomTrialBanner extends StatelessWidget {
  const FreedoomTrialBanner({
    super.key,
    required this.view,
    required this.now,
    this.onTelegram,
    this.onOther,
  });

  final FreedoomAccountView? view;
  final DateTime now;
  final VoidCallback? onTelegram;
  final VoidCallback? onOther;

  @override
  Widget build(BuildContext context) {
    final view = this.view;
    if (freedoomTestBuild ||
        view == null ||
        !view.deviceTrial ||
        view.trialOver(now)) {
      return const SizedBox.shrink();
    }
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final palette = ColorManager.palette(context);
    final ends = view.trialEnds;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: DecoratedBox(
        key: const ValueKey('freedoom-trial-banner'),
        decoration: BoxDecoration(
          color: palette.card,
          border: Border.all(color: FreedoomColors.outline),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (ends != null)
                Text.rich(
                  TextSpan(
                    text: l.fvTrialLeftLabel,
                    children: [
                      TextSpan(
                        text: freedoomTimeLeft(l, ends, now),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  style: theme.textTheme.bodyLarge,
                ),
              const SizedBox(height: 10),
              FilledButton.icon(
                key: const ValueKey('freedoom-banner-telegram'),
                onPressed:
                    onTelegram ?? () => context.push(FreedoomPath.telegram),
                icon: const Icon(LucideIcons.send),
                label: Text(l.fvLoginTelegram),
              ),
              const SizedBox(height: 8),
              Text(
                l.fvTrialPaidHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: palette.mutedForeground,
                ),
              ),
              TextButton(
                key: const ValueKey('freedoom-banner-other'),
                onPressed: onOther ?? () => showFreedoomLoginSheet(context),
                child: Text(l.fvLoginOther),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Main screen, the device trial is over and nobody logged in: the login
/// and the bot instead of the connect card (screen 5 of the mock-ups).
class FreedoomTrialOverCard extends StatefulWidget {
  const FreedoomTrialOverCard({super.key, this.onTelegram, this.onOther});

  final VoidCallback? onTelegram;
  final VoidCallback? onOther;

  @override
  State<FreedoomTrialOverCard> createState() => _FreedoomTrialOverCardState();
}

class _FreedoomTrialOverCardState extends State<FreedoomTrialOverCard> {
  Uri? _bot;

  @override
  void initState() {
    super.initState();
    unawaited(_loadBot());
  }

  Future<void> _loadBot() async {
    try {
      final config = await FreedoomServices.instance.session.remoteConfig();
      if (mounted) setState(() => _bot = freedoomBotUri(config));
    } on Exception {
      // Without it the card shows no bot button.
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final palette = ColorManager.palette(context);
    final bot = _bot;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Card(
        key: const ValueKey('freedoom-trial-over'),
        margin: EdgeInsets.zero,
        color: palette.card,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.fvTrialOverTitle, style: theme.textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(
                l.fvTrialOverText,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: palette.mutedForeground,
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                key: const ValueKey('freedoom-over-telegram'),
                onPressed:
                    widget.onTelegram ??
                    () => context.push(FreedoomPath.telegram),
                icon: const Icon(LucideIcons.send),
                label: Text(l.fvLoginTelegram),
              ),
              if (bot != null) ...[
                const SizedBox(height: 10),
                OutlinedButton(
                  key: const ValueKey('freedoom-over-bot'),
                  onPressed: () =>
                      launchUrl(bot, mode: LaunchMode.externalApplication),
                  child: Text(l.fvOpenBot),
                ),
              ],
              TextButton(
                key: const ValueKey('freedoom-over-other'),
                onPressed:
                    widget.onOther ?? () => showFreedoomLoginSheet(context),
                child: Text(l.fvLoginOther),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Settings, first row: «Аккаунт» — log in on a device trial, log out
/// after a login (screen 4 of the mock-ups).
class FreedoomAccountRow extends StatelessWidget {
  const FreedoomAccountRow({super.key});

  @override
  Widget build(BuildContext context) {
    if (freedoomTestBuild) return const SizedBox.shrink();
    final l = AppLocalizations.of(context)!;
    return FreedoomAccountBuilder(
      builder: (context, view, now) {
        if (view == null) return const SizedBox.shrink();
        Widget section(Widget row) => Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: SettingSection(
            title: l.fvAccount,
            icon: LucideIcons.userRound,
            padding: EdgeInsets.zero,
            dividerIndent: 0,
            children: [row],
          ),
        );
        if (view.loggedIn) {
          return section(
            SettingRow(
              key: const ValueKey('freedoom-account-row'),
              title: l.fvAccountLoggedIn,
              leading: const Icon(LucideIcons.userRound),
              trailing: TextButton(
                key: const ValueKey('freedoom-logout'),
                onPressed: () => _logout(context),
                child: Text(l.fvLogout),
              ),
            ),
          );
        }
        final ends = view.trialEnds;
        final left = view.deviceTrial && ends != null && !view.trialOver(now)
            ? freedoomTimeLeft(l, ends, now)
            : null;
        return section(
          SettingRow(
            key: const ValueKey('freedoom-account-row'),
            title: l.fvAccountNone,
            leading: const Icon(LucideIcons.userRound),
            subtitle: left == null ? null : l.fvTrialLeftLabel + left,
            trailing: TextButton(
              key: const ValueKey('freedoom-account-login'),
              onPressed: () => showFreedoomLoginSheet(context),
              child: Text(l.fvAccountLogin),
            ),
            onTap: () => showFreedoomLoginSheet(context),
          ),
        );
      },
    );
  }

  Future<void> _logout(BuildContext context) async {
    final l = AppLocalizations.of(context)!;
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        content: Text(l.fvLogoutQuestion),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l.fvCancel),
          ),
          FilledButton(
            key: const ValueKey('freedoom-logout-yes'),
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l.fvLogout),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await FreedoomServices.instance.session.logout();
    if (context.mounted) context.go(FreedoomPath.welcome);
  }
}
