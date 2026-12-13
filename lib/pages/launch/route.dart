import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/main/url.dart';
import 'package:onexray/service/launch/bootstrap.dart';

extension LaunchDestinationRoute on LaunchDestination {
  String get route {
    switch (this) {
      case LaunchDestination.setup:
        return RouterPath.setup;
      case LaunchDestination.freedoom:
        return FreedoomPath.welcome;
      case LaunchDestination.connect:
        return RouterPath.connect;
    }
  }
}
