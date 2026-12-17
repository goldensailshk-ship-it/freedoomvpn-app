import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/settings/controller.dart';
import 'package:onexray/pages/settings/widgets.dart';
import 'package:onexray/pages/shared/widgets/page_app_bar.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/pages/shared/widgets/settings_page.dart';
import 'package:onexray/pages/theme/layout.dart';
import 'package:onexray/pages/freedoom/update/dialog.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/update_service.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// FreedoomVPN "About": versions, help, and the open-source notices that
/// OneXray's LICENSE-EXCEPTION and GPL-3.0 require ("Based on OneXray" with
/// its link, the App's source code, licenses).
class AboutOneXrayPage extends StatefulWidget {
  const AboutOneXrayPage({super.key, this.open});

  /// Opens a link; tests replace it.
  final Future<void> Function(Uri uri)? open;

  @override
  State<AboutOneXrayPage> createState() => _AboutOneXrayPageState();
}

class _AboutOneXrayPageState extends State<AboutOneXrayPage> {
  String? _bot;

  @override
  void initState() {
    super.initState();
    _loadBot();
  }

  Future<void> _loadBot() async {
    try {
      final config = await FreedoomServices.instance.session.remoteConfig();
      if (mounted) setState(() => _bot = config.botUsername);
    } on Object {
      // Offline: the support row stays hidden.
    }
  }

  Future<void> _checkUpdate() async {
    final l = AppLocalizations.of(context)!;
    FreedoomUpdate? update;
    try {
      update = await FreedoomUpdateService.instance.check(manual: true);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(l.fvUpdateFailed)));
      }
      return;
    }
    if (!mounted) return;
    if (update == null) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(l.fvUpdateLatest)));
      return;
    }
    await showFreedoomUpdate(context, update);
  }

  Future<void> _open(Uri uri) =>
      (widget.open ??
      (uri) => launchUrl(uri, mode: LaunchMode.externalApplication))(uri);

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => SettingsController(),
    child: BlocBuilder<SettingsController, SettingsPageState>(
      builder: (context, state) => FreedoomAboutView(
        appVersion: state.appVersion,
        xrayVersion: state.xrayVersion,
        site: _site(),
        bot: _bot,
        onOpen: _open,
        onCheckUpdate: FreedoomUpdateService.supported ? _checkUpdate : null,
      ),
    ),
  );

  static Uri? _site() {
    try {
      final sites = FreedoomServices.instance.endpoints.endpoints.site;
      return sites.isEmpty ? null : sites.first;
    } on Object {
      return null;
    }
  }
}

class FreedoomAboutView extends StatelessWidget {
  const FreedoomAboutView({
    super.key,
    required this.appVersion,
    required this.xrayVersion,
    required this.site,
    required this.bot,
    required this.onOpen,
    this.onCheckUpdate,
  });

  /// "Check for updates" (Android).
  final VoidCallback? onCheckUpdate;

  final String appVersion;
  final String xrayVersion;
  final Uri? site;
  final String? bot;
  final ValueChanged<Uri> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final site = this.site;
    final bot = this.bot;
    Widget link(String key, String title, IconData icon, Uri uri) => SettingRow(
      key: ValueKey(key),
      title: title,
      leading: Icon(icon),
      showChevron: true,
      onTap: () => onOpen(uri),
    );
    return Scaffold(
      appBar: PageAppBar(title: Text(l10n.prototypeAboutOneXray)),
      body: SafeArea(
        child: SettingsPageScroll(
          desktopMaxWidth: AppLayout.routingMaxWidth,
          padding: EdgeInsets.zero,
          child: Padding(
            padding: settingsContentPadding(context),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingSection(
                  title: FreedoomConstants.appName,
                  padding: EdgeInsets.zero,
                  dividerIndent: 0,
                  children: [
                    SettingsVersionRow(
                      label: l10n.prototypeAppVersion,
                      value: appVersion,
                      compact: true,
                    ),
                    SettingsVersionRow(
                      label: 'Xray-core',
                      value: xrayVersion,
                      compact: true,
                    ),
                    if (onCheckUpdate != null)
                      SettingRow(
                        key: const ValueKey('freedoom-about-update'),
                        title: l10n.fvUpdateCheck,
                        leading: const Icon(LucideIcons.download),
                        showChevron: true,
                        onTap: onCheckUpdate,
                      ),
                  ],
                ),
                if (site != null || bot != null) ...[
                  const SizedBox(height: 20),
                  SettingSection(
                    title: l10n.fvAboutHelp,
                    headerInset: 0,
                    padding: EdgeInsets.zero,
                    dividerIndent: 0,
                    children: [
                      if (site != null)
                        link(
                          'freedoom-about-site',
                          l10n.fvAboutSite,
                          LucideIcons.globe,
                          site,
                        ),
                      if (bot != null)
                        link(
                          'freedoom-about-support',
                          l10n.fvAboutSupport,
                          LucideIcons.messagesSquare,
                          Uri.https('t.me', '/$bot'),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                SettingSection(
                  title: l10n.fvAboutOpenSource,
                  headerInset: 0,
                  padding: EdgeInsets.zero,
                  dividerIndent: 0,
                  children: [
                    link(
                      'freedoom-about-onexray',
                      l10n.fvAboutBasedOn,
                      LucideIcons.gitFork,
                      Uri.parse(FreedoomConstants.oneXrayUrl),
                    ),
                    link(
                      'freedoom-about-source',
                      l10n.fvAboutSource,
                      LucideIcons.code,
                      Uri.parse(FreedoomConstants.sourceUrl),
                    ),
                    SettingRow(
                      key: const ValueKey('freedoom-about-licenses'),
                      title: l10n.fvAboutLicenses,
                      leading: const Icon(LucideIcons.scale),
                      showChevron: true,
                      onTap: () => showLicensePage(
                        context: context,
                        applicationName: FreedoomConstants.appName,
                        applicationVersion: appVersion,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.fvAboutLicenseNote,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
