import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:onexray/core/freedoom/features.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/advanced/tunnel/controller.dart';
import 'package:onexray/pages/advanced/tunnel/widgets.dart';
import 'package:onexray/pages/advanced/xray/lan_proxy/controller.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/pages/theme/color.dart';
import 'package:onexray/pages/theme/font.dart';
import 'package:onexray/pages/theme/layout.dart';
import 'package:onexray/service/freedoom/share_addresses.dart';
import 'package:onexray/service/shared/xray/lan_proxy_auth.dart';

class LanProxyPage extends StatelessWidget {
  const LanProxyPage({super.key, this.createController});

  final LanProxyController Function()? createController;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) {
      final controller = createController?.call() ?? LanProxyController();
      if (controller.draft == null) controller.load(context);
      return controller;
    },
    child: BlocBuilder<LanProxyController, PolicyEditorPageState>(
      builder: (context, state) {
        final controller = context.read<LanProxyController>();
        final l = AppLocalizations.of(context)!;
        final palette = ColorManager.palette(context);
        final width = MediaQuery.sizeOf(context).width;
        final mobile = width <= AppLayout.mobileBreakpoint;
        final gutter = mobile
            ? AppSpacing.mobilePage
            : AppSpacing.advancedDesktopGutter(width);
        // FreedoomVPN: «Раздать VPN» (notes п. 34) — on/off, the address
        // for the other device and how to set it up.
        const share = !freedoomOneXrayExtras;
        return PolicyDetailScaffold(
          title: share ? l.fvShareTitle : l.lanProxyTitle,
          help: share
              ? [l.fvShareHow, l.fvShareLimits, l.lanProxyProtocolHint]
              : [
                  l.lanProxyProtocolHint,
                  l.lanProxyRawJsonNotice,
                  l.lanProxyClientHint,
                ],
          controller: controller,
          canSave: state.draft != null,
          contentPadding: EdgeInsets.zero,
          body: state.draft == null
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: state.busy
                      ? const Center(child: CircularProgressIndicator())
                      : Center(
                          child: TextButton(
                            onPressed: () => controller.load(context),
                            child: Text(l.prototypeRetry),
                          ),
                        ),
                )
              : Padding(
                  padding: EdgeInsets.fromLTRB(gutter, 20, gutter, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 20,
                    children: [
                      if (share) ...[
                        Text(l.fvShareHow, style: AppTypography.rowValue),
                        SettingSection(
                          title: l.fvShareTitle,
                          icon: LucideIcons.share2,
                          padding: EdgeInsets.zero,
                          dividerIndent: 0,
                          children: [
                            PolicyToggle(
                              key: const ValueKey('fv-share-enabled'),
                              controller: controller,
                              field: 'enabled',
                              section: 'lanProxy',
                              title: l.fvShareEnable,
                            ),
                            _ShareAddresses(
                              port: controller.portController.text,
                            ),
                          ],
                        ),
                        Text(
                          l.fvShareLimits,
                          style: AppTypography.supporting.copyWith(
                            color: palette.mutedForeground,
                          ),
                        ),
                      ],
                      Text(
                        l.lanProxyNextStartNotice,
                        style: AppTypography.rowValue.copyWith(
                          color: palette.mutedForeground,
                        ),
                      ),
                      SettingSection(
                        title: l.lanProxyTitle,
                        icon: LucideIcons.network,
                        padding: EdgeInsets.zero,
                        dividerIndent: 0,
                        children: [
                          if (!share)
                            SettingRow(
                              title: l.lanProxyListenAddress,
                              value: '0.0.0.0',
                              valueTextDirection: TextDirection.ltr,
                            ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 8,
                              children: [
                                Text(
                                  l.lanProxyPort,
                                  style: AppTypography.fieldLabel.copyWith(
                                    color: palette.foreground,
                                  ),
                                ),
                                TextField(
                                  key: const ValueKey('lan-proxy-port'),
                                  controller: controller.portController,
                                  focusNode: controller.portFocusNode,
                                  enabled: !controller.blocked,
                                  textDirection: TextDirection.ltr,
                                  textAlign: TextAlign.left,
                                  keyboardType: TextInputType.number,
                                  autocorrect: false,
                                  style: AppTypography.settingsInput,
                                  decoration: InputDecoration(
                                    hintText: '11024',
                                    errorText: controller.portError,
                                    errorMaxLines: 3,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      SettingSection(
                        title: l.lanProxyAuthentication,
                        icon: LucideIcons.lockKeyhole,
                        padding: EdgeInsets.zero,
                        dividerIndent: 0,
                        children: [
                          PolicyToggle(
                            key: const ValueKey('lan-proxy-authentication'),
                            controller: controller,
                            field: 'authEnabled',
                            section: 'lanProxy',
                            title: l.lanProxyRequireAuthentication,
                          ),
                          if (controller.authEnabled) ...[
                            _CredentialInput(
                              key: const ValueKey('lan-proxy-username'),
                              controller: controller,
                              label: l.lanProxyUsername,
                              field: LanProxyAuthField.username,
                              editingController: controller.usernameController,
                              focusNode: controller.usernameFocusNode,
                            ),
                            _CredentialInput(
                              key: const ValueKey('lan-proxy-password'),
                              controller: controller,
                              label: l.lanProxyPassword,
                              field: LanProxyAuthField.password,
                              editingController: controller.passwordController,
                              focusNode: controller.passwordFocusNode,
                            ),
                          ] else
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(
                                l.lanProxySecurityHint,
                                style: AppTypography.supporting.copyWith(
                                  color: palette.restartingText,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
        );
      },
    ),
  );
}

class _CredentialInput extends StatelessWidget {
  const _CredentialInput({
    super.key,
    required this.controller,
    required this.label,
    required this.field,
    required this.editingController,
    required this.focusNode,
  });

  final LanProxyController controller;
  final String label;
  final LanProxyAuthField field;
  final TextEditingController editingController;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) {
    // «Раздать VPN»: the password is typed on the other device, so it
    // stays readable.
    final password =
        field == LanProxyAuthField.password && freedoomOneXrayExtras;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: editingController,
        focusNode: focusNode,
        enabled: !controller.blocked,
        obscureText: password,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        keyboardType: password ? TextInputType.visiblePassword : null,
        textInputAction: password ? TextInputAction.done : TextInputAction.next,
        onChanged: (_) => controller.credentialChanged(field),
        style: AppTypography.settingsInput,
        decoration: InputDecoration(
          labelText: label,
          errorText: controller.credentialError(field),
          errorMaxLines: 3,
        ),
      ),
    );
  }
}

/// «Раздать VPN»: «IP:порт» to enter on the other device, one per network
/// (Wi-Fi, the hotspot).
class _ShareAddresses extends StatefulWidget {
  const _ShareAddresses({required this.port});

  final String port;

  @override
  State<_ShareAddresses> createState() => _ShareAddressesState();
}

class _ShareAddressesState extends State<_ShareAddresses> {
  late final Future<List<String>> _addresses = FreedoomShareAddresses.list();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return FutureBuilder<List<String>>(
      future: _addresses,
      builder: (context, snapshot) {
        final addresses = snapshot.data ?? const [];
        return SettingRow(
          key: const ValueKey('fv-share-address'),
          title: l.fvShareAddress,
          titleMaxLines: 2,
          value: addresses.isEmpty
              ? (snapshot.connectionState == ConnectionState.done
                    ? l.fvShareNoAddress
                    : '…')
              : [for (final a in addresses) '$a:${widget.port}'].join('\n'),
          valueTextDirection: TextDirection.ltr,
        );
      },
    );
  }
}
