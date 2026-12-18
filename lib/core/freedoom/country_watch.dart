/// Thresholds of automatic mode choice: the signed `mode` object of
/// `GET /app/config` (owner decision of 17.12.2026). Values outside sane
/// bounds fall back to the defaults; unknown fields are ignored.
class FreedoomModeSettings {
  const FreedoomModeSettings({
    this.countryStableMinutes = 30,
    this.askIntervalHours = 24,
  });

  /// A new country counts only after it held this long.
  final int countryStableMinutes;

  /// The «outside Russia» question at most this often.
  final int askIntervalHours;

  factory FreedoomModeSettings.fromJson(Object? json) {
    const d = FreedoomModeSettings();
    if (json is! Map) return d;
    int integer(String key, int fallback, int min, int max) {
      final value = json[key];
      return value is int && value >= min && value <= max ? value : fallback;
    }

    return FreedoomModeSettings(
      countryStableMinutes: integer(
        'country_stable_minutes',
        d.countryStableMinutes,
        5,
        24 * 60,
      ),
      askIntervalHours: integer(
        'ask_interval_hours',
        d.askIntervalHours,
        1,
        24 * 30,
      ),
    );
  }

  /// `country` of the same signed object: ISO 3166-1 alpha-2 in upper case,
  /// `null` when absent or not a code.
  static String? countryOf(Object? json) {
    if (json is! Map) return null;
    final value = json['country'];
    if (value is! String) return null;
    final code = value.trim().toUpperCase();
    return RegExp(r'^[A-Z]{2}$').hasMatch(code) ? code : null;
  }
}

/// Where the phone is, for mode choice: only «in Russia» or not matters.
enum FreedoomLocation { russia, abroad }

/// Location without the location permission (main chat, 18.12.2026):
/// on a mobile network only the MCC of the network the phone is registered
/// in (the country of stay; 250 is Russia). The IP country is not used
/// there: in roaming a Russian SIM usually goes out through its home
/// operator with a Russian IP. On Wi-Fi (and other networks) only the IP
/// country; `null` when the backend could not tell or is unreachable.
FreedoomLocation? freedoomLocation({
  required bool mobile,
  String? mcc,
  String? country,
}) {
  FreedoomLocation of(bool russia) =>
      russia ? FreedoomLocation.russia : FreedoomLocation.abroad;
  if (mobile) return mcc == null ? null : of(mcc == '250');
  return country == null ? null : of(country == 'RU');
}

/// MCC of a mobile network key (`mobile:25001` → `250`), else `null`.
String? freedoomMcc(String networkKey) {
  final match = RegExp(r'^mobile:(\d{3})\d{2,3}$').firstMatch(networkKey);
  return match?.group(1);
}

/// Keeps the confirmed location: a new one counts only after it held
/// [FreedoomModeSettings.countryStableMinutes] (short hops to a tower of
/// another country change nothing). Serializable, so a restart of the App
/// keeps the clock. Pure, no timers.
class FreedoomCountryWatch {
  const FreedoomCountryWatch({this.confirmed, this.candidate, this.since});

  final FreedoomLocation? confirmed;

  /// Seen since [since], not confirmed yet.
  final FreedoomLocation? candidate;
  final DateTime? since;

  /// One observation; `null` (no answer) leaves the state as it is.
  FreedoomCountryWatch observe(
    FreedoomLocation? location,
    DateTime now,
    FreedoomModeSettings settings,
  ) {
    if (location == null) return this;
    if (location == confirmed) {
      return FreedoomCountryWatch(confirmed: confirmed);
    }
    if (location != candidate || since == null) {
      return FreedoomCountryWatch(
        confirmed: confirmed,
        candidate: location,
        since: now,
      );
    }
    if (now.difference(since!) >=
        Duration(minutes: settings.countryStableMinutes)) {
      return FreedoomCountryWatch(confirmed: location);
    }
    return this;
  }

  Map<String, Object?> toJson() => {
    'confirmed': confirmed?.name,
    'candidate': candidate?.name,
    'since': since?.toUtc().toIso8601String(),
  };

  factory FreedoomCountryWatch.fromJson(Object? json) {
    if (json is! Map) return const FreedoomCountryWatch();
    FreedoomLocation? location(Object? value) =>
        FreedoomLocation.values.where((l) => l.name == value).firstOrNull;
    final since = json['since'];
    return FreedoomCountryWatch(
      confirmed: location(json['confirmed']),
      candidate: location(json['candidate']),
      since: since is String ? DateTime.tryParse(since)?.toUtc() : null,
    );
  }
}

/// What automatic mode choice does now.
enum FreedoomModeAction { none, useForeign, ask }

/// In Russia: «Зарубежный интернет» without a question. Abroad in
/// «Зарубежный интернет»: the question, at most every
/// [FreedoomModeSettings.askIntervalHours]. Nothing when automatic choice is
/// off or there are no Russian servers.
FreedoomModeAction freedoomModeAction({
  required FreedoomLocation? location,
  required bool automatic,
  required bool available,
  required bool russianMode,
  required DateTime? askedAt,
  required DateTime now,
  required FreedoomModeSettings settings,
}) {
  if (!automatic || !available || location == null) {
    return FreedoomModeAction.none;
  }
  if (location == FreedoomLocation.russia) {
    return russianMode
        ? FreedoomModeAction.useForeign
        : FreedoomModeAction.none;
  }
  if (russianMode) return FreedoomModeAction.none;
  if (askedAt != null &&
      now.difference(askedAt) < Duration(hours: settings.askIntervalHours)) {
    return FreedoomModeAction.none;
  }
  return FreedoomModeAction.ask;
}
