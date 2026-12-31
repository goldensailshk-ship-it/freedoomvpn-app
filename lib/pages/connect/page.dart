import 'dart:async';

import 'package:onexray/pages/freedoom/account/account.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/pages/freedoom/background/ask.dart';
import 'package:onexray/pages/main/navigation.dart';
import 'package:onexray/pages/shared/widgets/page_app_bar.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/advanced/platform_policy.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:onexray/pages/shared/widgets/app_activity.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:onexray/pages/connect/controller.dart';
import 'package:onexray/core/freedoom/features.dart';
import 'package:onexray/pages/freedoom/mode/switch.dart';
import 'package:onexray/pages/connect/view.dart';
import 'package:onexray/pages/main/page_visibility.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final controller = ConnectController();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.initialize();
    });
  }

  @override
  void dispose() {
    unawaited(controller.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocProvider.value(
    value: controller,
    child: PageVisibility(
      onChanged: controller.setPageVisible,
      child: Scaffold(
        appBar: PageAppBar(
          title: Text(AppLocalizations.of(context)!.fvNavHome),
          actions: const [AppActivityIndicator()],
        ),
        body: SafeArea(
          child: BlocBuilder<ConnectController, ConnectPageState>(
            buildWhen: (previous, next) => !previous.sameContentAs(next),
            builder: (context, state) {
              final l = AppLocalizations.of(context)!;
              if (state.failed) {
                return Center(
                  child: FilledButton(
                    onPressed: () => controller.initialize(),
                    child: Text(l.prototypeRetry),
                  ),
                );
              }
              if (!state.ready) {
                return Center(
                  child: Semantics(
                    label: l.prototypePleaseWait,
                    child: const CircularProgressIndicator(),
                  ),
                );
              }
              // FreedoomVPN: server mode above the usual connect screen.
              return FreedoomAccountBuilder(
                builder: (context, account, now) => Column(
                  children: [
                    const FreedoomModeSwitch(),
                    // FreedoomVPN: device trial — time left and the login
                    // (owner, 31.12.2026).
                    FreedoomTrialBanner(view: account, now: now),
                    if (!freedoomTestBuild &&
                        (account?.trialOver(now) ?? false))
                      const FreedoomTrialOverCard()
                    else
                      Expanded(
                        child: ListenableBuilder(
                          // One source for «which server now» on «Главная» and
                          // «Серверы» (trial run 21.12.2026).
                          listenable: Listenable.merge([
                            FreedoomAutoSwitchService.instance.active,
                            FreedoomModeService.instance.state,
                            FreedoomServersCheckService.instance.predicted,
                          ]),
                          builder: (context, _) {
                            // Not known yet: «определяется…», never another
                            // node's name (notes п. 28).
                            final active =
                                FreedoomAutoSwitchService
                                    .instance
                                    .active
                                    .value ??
                                l.fvActiveDetecting;
                            final manual =
                                FreedoomModeService.instance.state.value.node;
                            final modeLabel = manual == null
                                ? l.fvServersAuto
                                : l.fvServersManual;
                            final predicted = manual == null
                                ? FreedoomServersCheckService
                                      .instance
                                      .predicted
                                      .value
                                : null;
                            return ConnectView(
                              view: state.connectionView,
                              showCaptureMode:
                                  connectionPlatform ==
                                      ConnectionPlatform.macos ||
                                  connectionPlatform ==
                                      ConnectionPlatform.windows ||
                                  connectionPlatform ==
                                      ConnectionPlatform.linux,
                              proxyMode: state.configuration.policy.usesProxy(
                                connectionPlatform,
                              ),
                              proxyPort: state.configuration.policy.proxyPort,
                              trafficBuilder: (desktop) =>
                                  BlocSelector<
                                    ConnectController,
                                    ConnectPageState,
                                    ConnectionView
                                  >(
                                    selector: (state) => state.connectionView,
                                    builder: (context, view) => TrafficReadout(
                                      view: view,
                                      desktop: desktop,
                                    ),
                                  ),
                              hasServers: state.servers.isNotEmpty,
                              expert: state.configuration.connection.expert,
                              raws: state.raws,
                              pendingChange: state.pendingChange,
                              activeRawId: state.configuration.connection.expert
                                  ? state.configuration.connection.rawId
                                  : null,
                              location: controller.selectionTitle(l),
                              targetKind: controller.selectionKindLabel(l),
                              runningPath: controller.runningRoute?.path,
                              fallbackMessage: controller.fallbackMessage(l),
                              locationDetail: controller.selectionDetail(l),
                              // FreedoomVPN «Текущий сеанс»: the node in use and
                              // the mode; with the VPN off in «Автовыбор», the
                              // node it would choose (owner, 21.12.2026).
                              locationHealth: modeLabel,
                              sessionName: active,
                              idleSessionName: predicted,
                              idleSessionDetail: predicted == null
                                  ? null
                                  : l.fvSessionPredicted,
                              method: controller.homeMethodTitle(l),
                              methodDetail:
                                  state.configuration.connection.expert ||
                                      controller.providerConfiguration ||
                                      state
                                              .configuration
                                              .connection
                                              .trafficMode ==
                                          TrafficMode.custom
                                  ? controller.methodDescription(l)
                                  : null,
                              methodEnabled:
                                  !state.configuration.connection.expert &&
                                  !controller.providerConfiguration,
                              onConnection: () {
                                // FreedoomVPN: the phone must not cut the
                                // App's network (notes п. 37).
                                unawaited(
                                  freedoomAskBackground(
                                    context,
                                    location: true,
                                  ),
                                );
                                unawaited(controller.connectionAction(context));
                              },
                              onAddServers: () =>
                                  controller.addServers(context),
                              // FreedoomVPN: own server screen (automatic or one node).
                              // The «Серверы» tab (owner, 21.12.2026).
                              onServer: () => context.go(
                                AppPrimaryDestination.servers.rootPath,
                              ),
                              // FreedoomVPN: hidden OneXray function — the panel's
                              // groups are chosen automatically or on the servers
                              // screen (core/freedoom/features.dart).
                              providerConfigurationCount: freedoomOneXrayExtras
                                  ? state.catalog.providerConfigurations.length
                                  : 0,
                              onProviderConfigurations: () => controller
                                  .chooseProviderConfigurations(context),
                              onMethod: () =>
                                  controller.chooseTrafficMethod(context),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}
