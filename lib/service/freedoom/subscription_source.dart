import 'dart:async';

import 'dart:convert';

import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/test_log.dart';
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

  /// Store key of the running group in automatic mode: the name of a node
  /// in it; absent or unknown = the first group.
  static const groupKey = 'group_choice';

  /// Store key of the server mode: [FreedoomServerGroup.foreign]
  /// («Зарубежный интернет», default) or [FreedoomServerGroup.ru]
  /// («Российские сервисы»). Automatic choice stays within its group.
  static const modeKey = 'server_mode';

  static String modeOf(String? stored) => stored == FreedoomServerGroup.ru
      ? FreedoomServerGroup.ru
      : FreedoomServerGroup.foreign;

  /// Index of the running group: the group of [mode] containing [anchor]
  /// (see [groupKey]), else the first group of [mode], else 0 (the
  /// configuration has no nodes of that mode).
  static int runningGroup(
    List<FreedoomRouteGroup> groups,
    String? anchor, {
    String mode = FreedoomServerGroup.foreign,
  }) {
    bool inMode(FreedoomRouteGroup group) => group.serverGroup == mode;
    if (anchor != null) {
      final index = groups.indexWhere(
        (group) =>
            inMode(group) &&
            group.members.any((member) => member.name == anchor),
      );
      if (index >= 0) return index;
    }
    final first = groups.indexWhere(inMode);
    return first < 0 ? 0 : first;
  }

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
    if (freedoomTestBuild) {
      unawaited(
        FreedoomTestLog.instance.add('sync', {
          'stage': 'loaded',
          'nodes': payload.xray.length,
        }),
      );
    }
    final ping = PingState();
    await ping.readFromPreferences();
    return content(
      payload,
      pinned: await services.store.read(choiceKey),
      group: await services.store.read(groupKey),
      mode: modeOf(await services.store.read(modeKey)),
      probeUrl: ping.realUrl,
      apiSocket: await FreedoomApiSocket.path(),
    );
  }

  /// Saves the manual node choice (`null` = automatic), rebuilds the
  /// profiles from the stored configuration (no network) and reconnects a
  /// running VPN.
  static Future<void> choose(
    String? node, [
    SubscriptionService? service,
  ]) async {
    if (node == null && freedoomTestBuild) {
      // Trial run 21.12.2026: the manual choice was found gone; who cleared it.
      unawaited(
        FreedoomTestLog.instance.add('choice', {
          'stage': 'automatic',
          'by': StackTrace.current.toString().split('\n').take(6).join(' | '),
        }),
      );
    }
    await FreedoomServices.instance.store.write(choiceKey, node);
    // A running VPN moves to the new choice at once (owner, trial run).
    await rebuild(reconnect: true, service: service);
  }

  static FreedoomSourceContent content(
    ConfigPayload payload, {
    String? pinned,
    String? group,
    String mode = FreedoomServerGroup.foreign,
    String probeUrl = FreedoomRouteGroups.defaultProbeUrl,
    String? apiSocket,
    DateTime? now,
  }) {
    final built = FreedoomRouteGroups.build(
      payload.xray,
      pinned: pinned,
      probeUrl: probeUrl,
    );
    // The App connects through the first profile: the running group first.
    final running = runningGroup(built, group, mode: mode);
    final groups = [
      if (built.isNotEmpty) built[running],
      for (var i = 0; i < built.length; i++)
        if (i != running) built[i],
    ];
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

  /// Moves automatic choice to the group of [node] and, when connected,
  /// reconnects through it (the profile differs: a short restart).
  static Future<void> chooseGroup(
    String node, [
    SubscriptionService? service,
  ]) async {
    await FreedoomServices.instance.store.write(groupKey, node);
    await rebuild(reconnect: true, service: service);
  }

  /// Rebuilds the profiles from the stored configuration (no API call)
  /// after a choice changed; with [reconnect], reconnects when connected.
  static Future<void> rebuild({
    bool reconnect = false,
    SubscriptionService? service,
  }) async {
    _reuseStored = true;
    try {
      await sync(service);
    } finally {
      _reuseStored = false;
    }
    if (!reconnect) return;
    await _reconnect();
  }

  static Future<void> _reconnect() async {
    final coordinator = ConnectionCoordinator.instance;
    if (coordinator.state.value.phase == ConnectionPhase.connected) {
      await coordinator.apply(await coordinator.configuration);
    }
  }

  /// Button ↻ on the servers screen: loads the subscription from the
  /// network again; a running VPN restarts with the new list.
  static Future<void> refresh({SubscriptionService? service}) async {
    await sync(service);
    await _reconnect();
  }

  /// App start (owner, trial run 20.12.2026): the subscription is loaded
  /// again in the background. Without a session or a network the App keeps
  /// the last list.
  static Future<void> refreshOnStart() async {
    try {
      if ((await FreedoomServices.instance.session.load()).isEmpty) return;
      await sync();
    } on Object catch (error) {
      if (freedoomTestBuild) {
        unawaited(
          FreedoomTestLog.instance.add('sync', {
            'stage': 'start_refresh_failed',
            'error': '$error',
          }),
        );
      }
    }
  }

  /// Creates the source on first use, otherwise refreshes it. Throws the
  /// API error (trial used, session expired, rejected signature...) or
  /// [FreedoomSourceException] when the profiles could not be saved.
  static Future<void> sync([
    SubscriptionService? service,
    SelectFreedoomSource? select,
  ]) async {
    final subscriptions = service ?? SubscriptionService();
    final started = DateTime.now();
    void trace(String stage, [Map<String, Object?> data = const {}]) {
      // FreedoomVPN Test: where a sync spends its time or fails.
      if (freedoomTestBuild) {
        unawaited(
          FreedoomTestLog.instance.add('sync', {
            'stage': stage,
            'ms': DateTime.now().difference(started).inMilliseconds,
            ...data,
          }),
        );
      }
    }

    trace('start');
    final existing = await subscriptions.findByUrl(
      FreedoomConstants.subscriptionSourceUrl,
    );
    final (status, error) = existing == null
        ? await subscriptions
              .insertSubscription(input)
              .then((r) => (r.success ? null : r.status, r.error))
        : await _withoutRunningProtection(
            subscriptions,
            () => subscriptions.refreshSubscriptionResult(existing),
          ).then(
            (r) => (
              r.status == SubscriptionUpdateResult.success ? null : r.status,
              r.error,
            ),
          );
    trace(existing == null ? 'inserted' : 'refreshed', {
      'status': status?.name ?? 'success',
      if (error != null) 'error': '$error',
    });
    if (status == null) {
      final source = await subscriptions.findByUrl(
        FreedoomConstants.subscriptionSourceUrl,
      );
      if (source != null) {
        await (select ?? selectSource)(source.id);
      }
      trace('selected');
      return;
    }
    if (error is Exception) {
      throw error;
    }
    throw FreedoomSourceException(status);
  }
}

/// OneXray keeps the profiles of the running VPN when it refreshes a
/// subscription. For the FreedoomVPN source that kept the first connected
/// server for good: a new choice added its profile next to the old one and
/// the restarted VPN took the old one again (trial run 27.12.2026, the IP
/// never changed). The source is rebuilt as a whole, so nothing is kept; the
/// running VPN has its own copy of the configuration until it restarts.
Future<T> _withoutRunningProtection<T>(
  SubscriptionService subscriptions,
  Future<T> Function() refresh,
) async {
  final previous = subscriptions.referenceReader;
  subscriptions.referenceReader = () async =>
      const SubscriptionNodeReferences();
  try {
    return await refresh();
  } finally {
    subscriptions.referenceReader = previous;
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
