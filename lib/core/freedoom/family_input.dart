import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/core/freedoom/endpoints.dart';

/// What a family member typed, pasted or scanned.
sealed class FamilyInput {
  const FamilyInput();

  /// Classifies [raw]: an access code, `freedoomvpn://access?code=...`, a
  /// FreedoomVPN subscription link, or anything else with a scheme (foreign:
  /// `vless://`, other sites...). Empty input is [EmptyInput].
  static FamilyInput parse(String raw, FreedoomEndpoints endpoints) {
    final value = raw.trim();
    if (value.isEmpty) {
      return const EmptyInput();
    }
    if (!value.contains('://')) {
      return value.contains(RegExp(r'\s'))
          ? const ForeignInput()
          : AccessCode(value);
    }
    final uri = Uri.tryParse(value);
    if (uri != null &&
        uri.scheme == FreedoomConstants.scheme &&
        uri.host == 'access') {
      final code = uri.queryParameters['code']?.trim() ?? '';
      return code.isEmpty ? const ForeignInput() : AccessCode(code);
    }
    if (endpoints.isOurSubscriptionLink(value)) {
      return SubscriptionLinkInput(value);
    }
    return const ForeignInput();
  }
}

class EmptyInput extends FamilyInput {
  const EmptyInput();
}

class AccessCode extends FamilyInput {
  const AccessCode(this.code);

  final String code;
}

class SubscriptionLinkInput extends FamilyInput {
  const SubscriptionLinkInput(this.link);

  final String link;
}

/// Not FreedoomVPN: refused without contacting the API.
class ForeignInput extends FamilyInput {
  const ForeignInput();
}
