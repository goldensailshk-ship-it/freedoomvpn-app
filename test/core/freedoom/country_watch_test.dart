import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/country_watch.dart';

void main() {
  const settings = FreedoomModeSettings();
  final t0 = DateTime.utc(2026, 12, 18, 10);
  DateTime at(int minutes) => t0.add(Duration(minutes: minutes));

  test('settings: defaults, bounds and the country code', () {
    expect(FreedoomModeSettings.fromJson(null).countryStableMinutes, 30);
    final s = FreedoomModeSettings.fromJson({
      'country_stable_minutes': 45,
      'ask_interval_hours': 0,
      'unknown': true,
    });
    expect(s.countryStableMinutes, 45);
    expect(s.askIntervalHours, 24);
    expect(FreedoomModeSettings.countryOf({'country': 'ru'}), 'RU');
    expect(FreedoomModeSettings.countryOf({'country': null}), isNull);
    expect(FreedoomModeSettings.countryOf({'country': 'RUS'}), isNull);
  });

  test('location from MCC and the IP country', () {
    expect(freedoomMcc('mobile:25001'), '250');
    expect(freedoomMcc('mobile:310260'), '310');
    expect(freedoomMcc('wifi:abc'), isNull);
    expect(freedoomMcc('mobile:unknown'), isNull);
    // Mobile: only the MCC of the registered network, the IP is ignored
    // (roaming: a Russian SIM abroad with a Russian IP is abroad).
    expect(
      freedoomLocation(mobile: true, mcc: '250', country: 'DE'),
      FreedoomLocation.russia,
    );
    expect(
      freedoomLocation(mobile: true, mcc: '262', country: 'RU'),
      FreedoomLocation.abroad,
    );
    expect(freedoomLocation(mobile: true, country: 'RU'), isNull);
    // Wi-Fi: only the IP country.
    expect(
      freedoomLocation(mobile: false, mcc: '250', country: 'TR'),
      FreedoomLocation.abroad,
    );
    expect(
      freedoomLocation(mobile: false, country: 'RU'),
      FreedoomLocation.russia,
    );
    expect(freedoomLocation(mobile: false), isNull);
  });

  test('a new country counts after 30 minutes', () {
    var watch = const FreedoomCountryWatch().observe(
      FreedoomLocation.abroad,
      at(0),
      settings,
    );
    expect(watch.confirmed, isNull);
    watch = watch.observe(FreedoomLocation.abroad, at(20), settings);
    expect(watch.confirmed, isNull);
    watch = watch.observe(FreedoomLocation.abroad, at(30), settings);
    expect(watch.confirmed, FreedoomLocation.abroad);
  });

  test('a 5-minute hop to another country changes nothing', () {
    var watch = const FreedoomCountryWatch(confirmed: FreedoomLocation.russia);
    watch = watch.observe(FreedoomLocation.abroad, at(0), settings);
    watch = watch.observe(FreedoomLocation.russia, at(5), settings);
    watch = watch.observe(FreedoomLocation.abroad, at(40), settings);
    expect(watch.confirmed, FreedoomLocation.russia);
    expect(watch.since, at(40));
    // Unknown observations neither confirm nor reset.
    watch = watch.observe(null, at(60), settings);
    watch = watch.observe(FreedoomLocation.abroad, at(70), settings);
    expect(watch.confirmed, FreedoomLocation.abroad);
  });

  test('the state survives a restart', () {
    final watch = const FreedoomCountryWatch(confirmed: FreedoomLocation.russia)
        .observe(FreedoomLocation.abroad, at(0), settings);
    final restored = FreedoomCountryWatch.fromJson(watch.toJson());
    expect(restored.confirmed, FreedoomLocation.russia);
    expect(restored.candidate, FreedoomLocation.abroad);
    expect(restored.since, at(0));
    expect(FreedoomCountryWatch.fromJson('x').confirmed, isNull);
  });

  test('actions: Russia uses foreign, abroad asks once a day', () {
    FreedoomModeAction action({
      FreedoomLocation? location,
      bool automatic = true,
      bool available = true,
      bool russianMode = false,
      DateTime? askedAt,
    }) => freedoomModeAction(
      location: location,
      automatic: automatic,
      available: available,
      russianMode: russianMode,
      askedAt: askedAt,
      now: at(0),
      settings: settings,
    );

    expect(
      action(location: FreedoomLocation.russia, russianMode: true),
      FreedoomModeAction.useForeign,
    );
    expect(action(location: FreedoomLocation.russia), FreedoomModeAction.none);
    expect(action(location: FreedoomLocation.abroad), FreedoomModeAction.ask);
    expect(
      action(location: FreedoomLocation.abroad, askedAt: at(-23 * 60)),
      FreedoomModeAction.none,
    );
    expect(
      action(location: FreedoomLocation.abroad, askedAt: at(-24 * 60)),
      FreedoomModeAction.ask,
    );
    expect(
      action(location: FreedoomLocation.abroad, russianMode: true),
      FreedoomModeAction.none,
    );
    expect(
      action(location: FreedoomLocation.abroad, automatic: false),
      FreedoomModeAction.none,
    );
    expect(
      action(location: FreedoomLocation.abroad, available: false),
      FreedoomModeAction.none,
    );
    expect(action(), FreedoomModeAction.none);
  });
}
