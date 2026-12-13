import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/api_models.dart';

void main() {
  test('tokens round-trip and refuse an unknown scope', () {
    final json = {
      'access_token': 'a',
      'refresh_token': 'r',
      'scope': 'link',
      'access_expires_in': 900,
    };
    final tokens = ApiTokens.fromJson(json);
    expect(tokens.scope, TokenScope.link);
    expect(ApiTokens.fromJson(tokens.toJson()).accessToken, 'a');
    expect(
      () => ApiTokens.fromJson({...json, 'scope': 'admin'}),
      throwsFormatException,
    );
  });

  test('trial transfer maps the API results', () {
    final transfer = TrialTransfer.fromJson({
      'result': 'extended',
      'days_added': 3,
      'text': 'Пробный период продлён на 3 дн.',
    });
    expect(transfer?.result, TrialTransferResult.extended);
    expect(transfer?.daysAdded, 3);
    expect(TrialTransfer.fromJson(null), isNull);
    expect(
      TrialTransfer.fromJson({'result': 'one_device'})?.result,
      TrialTransferResult.oneDevice,
    );
  });

  test('a confirmed Telegram login must carry tokens', () {
    expect(
      () => TelegramLoginState.fromJson({'status': 'confirmed'}),
      throwsFormatException,
    );
    expect(
      TelegramLoginState.fromJson({'status': 'denied'}).status,
      TelegramLoginStatus.denied,
    );
  });

  test('subscription links keep labels and skip broken items', () {
    final info = SubscriptionInfo.fromJson({
      'status': 'active',
      'expires_at': '2027-01-01T00:00:00Z',
      'trial': false,
      'tariff_name': 'Семейный',
      'links': [
        {'n': 1, 'label': null},
        {'n': 2, 'label': 'Мама'},
        {'label': 'no number'},
      ],
    });
    expect(info.links.map((link) => link.number), [1, 2]);
    expect(info.links.last.label, 'Мама');
    expect(info.expiresAt, DateTime.utc(2027));
  });

  test('remote config defaults to no payments', () {
    final config = AppRemoteConfig.fromJson({'trial_days': 2});
    expect(config.paymentsEnabled, isFalse);
    expect(config.whitelistEnabled, isFalse);
    expect(config.trialDays, 2);
    expect(config.botUsername, isNull);
  });
}
