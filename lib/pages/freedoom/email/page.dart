import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/pages/shared/widgets/button_progress.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/session_service.dart';

class EmailState {
  const EmailState({
    this.email,
    this.busy = false,
    this.error,
    this.done = false,
    this.transfer,
  });

  /// Address the code was sent to; `null` while asking for the address.
  final String? email;
  final bool busy;
  final Object? error;
  final bool done;
  final TrialTransfer? transfer;
}

class EmailController extends PageCubit<EmailState> {
  EmailController(this.session) : super(const EmailState());

  final FreedoomSessionService session;

  Future<void> requestCode(String email) async {
    final address = email.trim();
    if (!address.contains('@')) {
      return;
    }
    emit(const EmailState(busy: true));
    try {
      await session.requestEmailCode(address);
      emit(EmailState(email: address));
    } on Exception catch (error) {
      emit(EmailState(error: error));
    }
  }

  Future<void> verify(String code) async {
    final email = state.email;
    if (email == null || code.trim().isEmpty) {
      return;
    }
    emit(EmailState(email: email, busy: true));
    try {
      final transfer = await session.verifyEmailCode(email, code.trim());
      emit(EmailState(email: email, done: true, transfer: transfer));
    } on Exception catch (error) {
      emit(EmailState(email: email, error: error));
    }
  }

  void changeEmail() => emit(const EmailState());
}

/// Fallback login for accounts with a linked email (Telegram unavailable).
class FreedoomEmailPage extends StatefulWidget {
  const FreedoomEmailPage({super.key});

  @override
  State<FreedoomEmailPage> createState() => _FreedoomEmailPageState();
}

class _FreedoomEmailPageState extends State<FreedoomEmailPage> {
  final _email = TextEditingController();
  final _code = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => EmailController(FreedoomServices.instance.session),
    child: BlocConsumer<EmailController, EmailState>(
      listenWhen: (previous, next) => next.done && !previous.done,
      listener: (context, state) =>
          context.go(FreedoomPath.result, extra: state.transfer),
      builder: (context, state) {
        final controller = context.read<EmailController>();
        return FreedoomEmailView(
          state: state,
          email: _email,
          code: _code,
          onRequest: () => controller.requestCode(_email.text),
          onVerify: () => controller.verify(_code.text),
          onChangeEmail: () {
            _code.clear();
            controller.changeEmail();
          },
        );
      },
    ),
  );
}

class FreedoomEmailView extends StatelessWidget {
  const FreedoomEmailView({
    super.key,
    required this.state,
    required this.email,
    required this.code,
    required this.onRequest,
    required this.onVerify,
    required this.onChangeEmail,
  });

  final EmailState state;
  final TextEditingController email;
  final TextEditingController code;
  final VoidCallback onRequest;
  final VoidCallback onVerify;
  final VoidCallback onChangeEmail;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final sentTo = state.email;
    final error = state.error;
    return FreedoomScaffold(
      title: l.fvEmailTitle,
      children: [
        Text(l.fvEmailHelp, style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 24),
        if (sentTo == null) ...[
          TextField(
            key: const ValueKey('freedoom-email-field'),
            controller: email,
            enabled: !state.busy,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: InputDecoration(labelText: l.fvEmailField),
            onSubmitted: (_) => onRequest(),
          ),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('freedoom-email-send'),
            onPressed: state.busy ? null : onRequest,
            child: ButtonProgress(
              busy: state.busy,
              child: Text(l.fvEmailSendCode),
            ),
          ),
        ] else ...[
          Text(l.fvEmailCodeSent(sentTo)),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('freedoom-email-code'),
            controller: code,
            enabled: !state.busy,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: l.fvEmailCodeField),
            onSubmitted: (_) => onVerify(),
          ),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('freedoom-email-verify'),
            onPressed: state.busy ? null : onVerify,
            child: ButtonProgress(busy: state.busy, child: Text(l.fvContinue)),
          ),
          TextButton(
            onPressed: state.busy ? null : onChangeEmail,
            child: Text(l.fvEmailField),
          ),
        ],
        FreedoomErrorText(error == null ? null : freedoomErrorText(l, error)),
      ],
    );
  }
}
