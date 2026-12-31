import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/stage_build.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/shared/widgets/page_app_bar.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/session_service.dart';

/// Routes of the FreedoomVPN login screens.
abstract final class FreedoomPath {
  static const welcome = '/freedoom';
  static const telegram = '/freedoom/telegram';
  static const code = '/freedoom/code';
  static const email = '/freedoom/email';
  static const result = '/freedoom/result';
  static const links = '/freedoom/links';
  static const servers = '/freedoom/servers';

  /// FreedoomVPN Test only: the debug screen.
  static const debug = '/freedoom/debug';
}

/// Text for an error of the FreedoomVPN API or session.
String freedoomErrorText(AppLocalizations l, Object error) => switch (error) {
  FreedoomApiException(:final message) when message.isNotEmpty => message,
  FreedoomUnreachableException() => l.fvErrorUnreachable,
  ForeignLinkException() => l.fvForeignLink,
  // FreedoomVPN Test and Stage: the exact reason for the test run report.
  ConfigRejectedException(:final reason)
      when freedoomTestBuild || freedoomStageBuild =>
    '${l.fvErrorConfig}\n$reason',
  ConfigRejectedException() => l.fvErrorConfig,
  SessionExpiredException() => l.fvSessionExpired,
  // FreedoomVPN Test and Stage: the technical reason too, for reports.
  _ when freedoomTestBuild || freedoomStageBuild =>
    '${l.fvErrorGeneric}\n$error',
  _ => l.fvErrorGeneric,
};

/// Page frame of the FreedoomVPN screens: app bar, centred scrolling column.
class FreedoomScaffold extends StatelessWidget {
  const FreedoomScaffold({
    super.key,
    required this.title,
    required this.children,
    this.leading,
    this.actions,
  });

  final String title;
  final List<Widget> children;
  final Widget? leading;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: PageAppBar(title: Text(title), leading: leading, actions: actions),
    body: SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: children,
          ),
        ),
      ),
    ),
  );
}

/// Error line under a form; nothing when [text] is null.
class FreedoomErrorText extends StatelessWidget {
  const FreedoomErrorText(this.text, {super.key});

  final String? text;

  @override
  Widget build(BuildContext context) {
    final value = text;
    if (value == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Text(
        value,
        key: const ValueKey('freedoom-error'),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}
