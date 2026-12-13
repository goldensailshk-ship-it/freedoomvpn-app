import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/core/freedoom/family_input.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/pages/shared/widgets/button_progress.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/session_service.dart';

class CodeState {
  const CodeState({this.busy = false, this.error});

  final bool busy;
  final Object? error;
}

/// Logged in; [result] tells what happened to the device trial.
class CodeDone extends CodeState {
  const CodeDone(this.result);

  final TrialTransfer? result;
}

class CodeController extends PageCubit<CodeState> {
  CodeController(this.session) : super(const CodeState());

  final FreedoomSessionService session;

  Future<void> submit(String raw) async {
    final input = FamilyInput.parse(raw, session.endpoints());
    switch (input) {
      case EmptyInput():
        return;
      case ForeignInput():
        emit(const CodeState(error: ForeignLinkException()));
        return;
      case AccessCode(:final code):
        await _run(() => session.loginWithAccessCode(code));
      case SubscriptionLinkInput(:final link):
        await _run(() async {
          await session.loginWithSubscriptionLink(link);
          return null;
        });
    }
  }

  Future<void> _run(Future<TrialTransfer?> Function() login) async {
    emit(const CodeState(busy: true));
    try {
      emit(CodeDone(await login()));
    } on Exception catch (error) {
      emit(CodeState(error: error));
    }
  }
}

/// Family member: code, QR or subscription link from the payer.
class FreedoomCodePage extends StatefulWidget {
  const FreedoomCodePage({super.key, this.initial});

  /// Link that opened the App (`freedoomvpn://`, family link); filled in for
  /// the user to confirm.
  final String? initial;

  @override
  State<FreedoomCodePage> createState() => _FreedoomCodePageState();
}

class _FreedoomCodePageState extends State<FreedoomCodePage> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => CodeController(FreedoomServices.instance.session),
    child: BlocConsumer<CodeController, CodeState>(
      listenWhen: (previous, next) => next is CodeDone,
      listener: (context, state) =>
          context.go(FreedoomPath.result, extra: (state as CodeDone).result),
      builder: (context, state) {
        final controller = context.read<CodeController>();
        return FreedoomCodeView(
          state: state,
          text: _text,
          canScan: Platform.isAndroid,
          onPaste: () async {
            final data = await Clipboard.getData(Clipboard.kTextPlain);
            final value = data?.text?.trim();
            if (value != null && value.isNotEmpty) {
              _text.text = value;
            }
          },
          onScan: () async {
            final value = await Navigator.of(context).push<String>(
              MaterialPageRoute(builder: (_) => const _QrScannerPage()),
            );
            if (value != null) {
              _text.text = value;
              await controller.submit(value);
            }
          },
          onSubmit: () => controller.submit(_text.text),
        );
      },
    ),
  );
}

class FreedoomCodeView extends StatelessWidget {
  const FreedoomCodeView({
    super.key,
    required this.state,
    required this.text,
    required this.canScan,
    required this.onPaste,
    required this.onScan,
    required this.onSubmit,
  });

  final CodeState state;
  final TextEditingController text;
  final bool canScan;
  final VoidCallback onPaste;
  final VoidCallback onScan;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final error = state.error;
    return FreedoomScaffold(
      title: l.fvCodeTitle,
      children: [
        Text(l.fvCodeHelp, style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 24),
        TextField(
          key: const ValueKey('freedoom-code-field'),
          controller: text,
          enabled: !state.busy,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: l.fvCodeField,
            suffixIcon: IconButton(
              tooltip: l.fvPaste,
              onPressed: state.busy ? null : onPaste,
              icon: const Icon(LucideIcons.clipboardPaste),
            ),
          ),
          onSubmitted: (_) => onSubmit(),
        ),
        const SizedBox(height: 16),
        if (canScan) ...[
          OutlinedButton.icon(
            key: const ValueKey('freedoom-code-scan'),
            onPressed: state.busy ? null : onScan,
            icon: const Icon(LucideIcons.qrCode),
            label: Text(l.fvScanQr),
          ),
          const SizedBox(height: 12),
        ],
        FilledButton(
          key: const ValueKey('freedoom-code-submit'),
          onPressed: state.busy ? null : onSubmit,
          child: ButtonProgress(busy: state.busy, child: Text(l.fvContinue)),
        ),
        FreedoomErrorText(error == null ? null : freedoomErrorText(l, error)),
      ],
    );
  }
}

/// Camera QR scanner; returns the first decoded text.
class _QrScannerPage extends StatefulWidget {
  const _QrScannerPage();

  @override
  State<_QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<_QrScannerPage> {
  bool _returned = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(AppLocalizations.of(context)!.fvScanQr)),
    body: MobileScanner(
      onDetect: (capture) {
        final value = capture.barcodes
            .map((barcode) => barcode.rawValue)
            .whereType<String>()
            .firstOrNull;
        if (value != null && !_returned) {
          _returned = true;
          Navigator.of(context).pop(value);
        }
      },
    ),
  );
}
