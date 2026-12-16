import 'dart:convert';

import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/freedoom/api_socket.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/servers/subscription/user_info.dart';
import 'package:onexray/service/shared/ping/state.dart';

/// Configuration downloaded for the FreedoomVPN source: provider profiles
/// (one per route group) and the subscription end.
class FreedoomSourceContent {
  const FreedoomSourceContent({required this.text, required this.userInfo});

  /// JSON array of complete Xray configurations, read like a Remnawave
  /// subscription body.
  final String text;
  final SubscriptionUserInfo userInfo;
}

/// The App's only subscription source. It is stored like an OneXray
/// subscription, but its content comes from the signed configuration of the
/// FreedoomVPN API (session, fallback addresses, signature check), never from
/// a plain download of [FreedoomConstants.subscriptionSourceUrl].
abstract final class FreedoomSubscriptionSource {
  static bool isSource(String url) =>
      url == FreedoomConstants.subscriptionSourceUrl;

  static SubscriptionInput get input => const SubscriptionInput(
    name: FreedoomConstants.appName,
    url: FreedoomConstants.subscriptionSourceUrl,
    panel: SubscriptionPanel.remnawave,
    mode: SubscriptionMode.providerManaged,
  );

  /// Store key of the manual node choice (node name); absent = automatic.
  static const choiceKey = 'node_choice';

  static bool _reuseStored = false;

  /// Fetches and verifies the configuration for the current session, or
  /// reuses the last verified one when only the node choice changed.
  static Future<FreedoomSourceContent> load() async {
    final services = FreedoomServices.instance;
    final reuse = _reuseStored;
    _reuseStored = false;
    final payload = reuse
        ? (await services.session.load()).config ??
              await services.session.refreshConfig()
        : await services.session.refreshConfig();
    final ping = PingState();
    await ping.readFromPreferences();
    return content(
      payload,
      pinned: await services.store.read(choiceKey),
      probeUrl: ping.realUrl,
      apiSocket: await FreedoomApiSocket.path(),
    );
  }

  /// Saves the manual node choice (`null` = automatic) and rebuilds the
  /// profiles from the stored configuration, without the network.
  static Future<void> choose(
    String? node, [
    SubscriptionService? service,
  ]) async {
    await FreedoomServices.instance.store.write(choiceKey, node);
    _reuseStored = true;
    try {
      await sync(service);
    } finally {
      _reuseStored = false;
    }
  }

  static FreedoomSourceContent content(
    ConfigPayload payload, {
    String? pinned,
    String probeUrl = FreedoomRouteGroups.defaultProbeUrl,
    String? apiSocket,
    DateTime? now,
  }) {
    final groups = FreedoomRouteGroups.build(
      payload.xray,
      pinned: pinned,
      probeUrl: probeUrl,
    );
    final isPinned =
        pinned != null &&
        groups.length == 1 &&
        groups.single.members.every((member) => member.name == pinned);
    final configs = [
      for (final group in groups)
        {
          ...(apiSocket == null
              ? group.config
              : FreedoomRouteGroups.withApi(group.config, apiSocket)),
          'remarks': isPinned
              ? pinned
              : groupName(group, single: groups.length == 1),
        },
    ];
    return FreedoomSourceContent(
      text: jsonEncode(configs),
      userInfo: SubscriptionUserInfo(
        expireTimestamp: payload.expiresAt.millisecondsSinceEpoch ~/ 1000,
        updatedAt: now ?? DateTime.now(),
      ),
    );
  }

  /// One group: the brand. Several: the nodes it chooses from.
  static String groupName(FreedoomRouteGroup group, {required bool single}) {
    if (single) {
      return FreedoomConstants.appName;
    }
    final names = {for (final member in group.members) member.name};
    return names.join(', ');
  }

  /// Creates the source on first use, otherwise refreshes it. Throws the
  /// API error (trial used, session expired, rejected signature...) or
  /// [FreedoomSourceException] when the profiles could not be saved.
  static Future<void> sync([
    SubscriptionService? service,
    SelectFreedoomSource? select,
  ]) async {
    final subscriptions = service ?? SubscriptionService();
    final existing = await subscriptions.findByUrl(
      FreedoomConstants.subscriptionSourceUrl,
    );
    final (status, error) = existing == null
        ? await subscriptions
              .insertSubscription(input)
              .then((r) => (r.success ? null : r.status, r.error))
        : await subscriptions
              .refreshSubscriptionResult(existing)
              .then(
                (r) => (
                  r.status == SubscriptionUpdateResult.success
                      ? null
                      : r.status,
                  r.error,
                ),
              );
    if (status == null) {
      final source = await subscriptions.findByUrl(
        FreedoomConstants.subscriptionSourceUrl,
      );
      if (source != null) {
        await (select ?? selectSource)(source.id);
      }
      return;
    }
    if (error is Exception) {
      throw error;
    }
    throw FreedoomSourceException(status);
  }
}

/// Makes the App connect through the FreedoomVPN source: automatic choice
/// among its profiles, never a server or raw configuration left over from
/// OneXray settings. Unchanged settings are not written again.
typedef SelectFreedoomSource = Future<void> Function(int sourceId);

Future<void> selectSource(int sourceId) async {
  final coordinator = ConnectionCoordinator.instance;
  final stored = await coordinator.configuration;
  final next = freedoomSelection(stored, sourceId);
  if (next != null) {
    await coordinator.apply(next);
  }
}

/// The configuration with the FreedoomVPN source selected, or `null` when it
/// already is.
ConnectionConfiguration? freedoomSelection(
  ConnectionConfiguration stored,
  int sourceId,
) {
  final selection = stored.connection.selection;
  if (!stored.connection.expert &&
      selection.kind == SelectionKind.source &&
      selection.id == sourceId) {
    return null;
  }
  return ConnectionConfiguration(
    policy: stored.policy,
    connection: ConnectionSettings.fromJson({
      ...stored.connection.toJson(),
      'expert': false,
      'selection': ServerSelection.source(sourceId).toJson(),
    }),
  );
}

/// The configuration arrived but could not be stored or validated.
class FreedoomSourceException implements Exception {
  const FreedoomSourceException(this.status);

  final SubscriptionUpdateResult status;

  @override
  String toString() => 'FreedoomSourceException(${status.name})';
}
