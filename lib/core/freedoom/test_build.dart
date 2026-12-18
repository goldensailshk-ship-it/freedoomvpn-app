/// FreedoomVPN Test (owner test run without the backend, 18.12.2026).
///
/// `--dart-define=FREEDOOM_TEST=true` builds `org.freedoomvpn.app.test`. All
/// test-only code sits behind [freedoomTestBuild], a compile-time constant:
/// in the working build it is `false` and the compiler drops that code.
/// The build fails if [FreedoomTestBuild.marker] is found in a working APK
/// (build_scripts/app/android.py).
const freedoomTestBuild = bool.fromEnvironment('FREEDOOM_TEST');

abstract final class FreedoomTestBuild {
  /// Marks the unsigned configuration taken straight from the panel; only
  /// test-only code reads or writes it.
  static const marker = 'FV-TEST-ONLY';

  /// Store key of the panel subscription link.
  static const panelLinkKey = 'test_panel_link';

  /// Store key of manual «Россия» marks: JSON `{node name: true|false}`.
  static const marksKey = 'test_ru_marks';

  /// Configuration lifetime: refreshed from the panel on every start.
  static const lifetime = Duration(days: 7);

  /// Automatic «Россия» mark of a panel host: the 🇷🇺 flag or the word
  /// `RUS` in its name.
  static bool looksRussian(String remarks) =>
      remarks.contains('🇷🇺') ||
      RegExp(
        r'(^|[^A-Za-z])RUS([^A-Za-z]|$)',
        caseSensitive: false,
      ).hasMatch(remarks);

  /// The panel's Xray JSON array as an unsigned configuration in the agreed
  /// payload format, nodes marked with `group` the way the backend will
  /// (manual [marks] win over [looksRussian]).
  static Map<String, Object?> envelope({
    required List<Map<String, dynamic>> xray,
    required String hwid,
    required DateTime now,
    Map<String, bool> marks = const {},
  }) => {
    'fv_test': marker,
    'payload': {
      'hwid': hwid,
      'scope': 'link',
      'link_n': null,
      'issued_at': now.toUtc().toIso8601String(),
      'expires_at': now.add(lifetime).toUtc().toIso8601String(),
      'sub_status': 'active',
      'xray': [
        for (final node in xray)
          {
            ...node,
            'group': (marks[_name(node)] ?? looksRussian(_name(node)))
                ? 'ru'
                : 'foreign',
          },
      ],
    },
  };

  static bool isEnvelope(Object? json) =>
      json is Map && json['fv_test'] == marker && json['payload'] is Map;

  static String _name(Map<String, dynamic> node) =>
      node['remarks'] is String ? node['remarks'] as String : '';
}
