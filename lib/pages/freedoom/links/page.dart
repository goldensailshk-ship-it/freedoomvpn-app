import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/main/url.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';

class LinksState {
  const LinksState({this.busyNumber, this.error, this.done = false});

  /// Link being applied.
  final int? busyNumber;
  final Object? error;
  final bool done;
}

class LinksController extends PageCubit<LinksState> {
  LinksController(
    this.session, {
    this._syncSource = FreedoomSubscriptionSource.sync,
  }) : super(const LinksState());

  final FreedoomSessionService session;

  /// Saves the signed configuration as the App's provider profiles.
  final Future<void> Function() _syncSource;

  Future<void> syncSource() => _syncSource();

  /// Remembers the link for this device and fetches its configuration.
  Future<void> choose(int number) async {
    emit(LinksState(busyNumber: number));
    try {
      await session.chooseLink(number);
      await syncSource();
      emit(const LinksState(done: true));
    } on Exception catch (error) {
      emit(LinksState(error: error));
    }
  }
}

/// Accounts with several links (Family, Corporate): which one this device uses.
class FreedoomLinksPage extends StatelessWidget {
  const FreedoomLinksPage({super.key, required this.links});

  final List<SubscriptionLink> links;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => LinksController(FreedoomServices.instance.session),
    child: BlocConsumer<LinksController, LinksState>(
      listenWhen: (previous, next) => next.done,
      listener: (context, state) => context.go(RouterPath.connect),
      builder: (context, state) => FreedoomLinksView(
        links: links,
        state: state,
        onChoose: context.read<LinksController>().choose,
      ),
    ),
  );
}

class FreedoomLinksView extends StatelessWidget {
  const FreedoomLinksView({
    super.key,
    required this.links,
    required this.state,
    required this.onChoose,
  });

  final List<SubscriptionLink> links;
  final LinksState state;
  final ValueChanged<int> onChoose;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final error = state.error;
    return FreedoomScaffold(
      title: l.fvLinksTitle,
      children: [
        for (final link in links)
          Card(
            child: ListTile(
              key: ValueKey('freedoom-link-${link.number}'),
              leading: const Icon(LucideIcons.link),
              title: Text(link.label ?? l.fvLinkNumber(link.number)),
              trailing: state.busyNumber == link.number
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(LucideIcons.chevronRight),
              enabled: state.busyNumber == null,
              onTap: () => onChoose(link.number),
            ),
          ),
        FreedoomErrorText(error == null ? null : freedoomErrorText(l, error)),
      ],
    );
  }
}
