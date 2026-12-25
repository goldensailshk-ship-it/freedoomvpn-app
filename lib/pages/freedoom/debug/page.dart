import 'dart:async';
import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/country_watch.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/service/freedoom/test_debug_service.dart';

/// FreedoomVPN Test only (owner test run, 18.12.2026): measurements and
/// switches for checking the App without the backend. Russian texts only:
/// the screen never ships in the working build.
class FreedoomTestDebugPageState {
  const FreedoomTestDebugPageState({
    this.data,
    this.busy = false,
    this.message,
  });

  final FreedoomTestDebugState? data;
  final bool busy;
  final String? message;
}

class FreedoomTestDebugController
    extends PageCubit<FreedoomTestDebugPageState> {
  FreedoomTestDebugController([FreedoomTestDebugService? service])
    : _service = service ?? FreedoomTestDebugService.instance,
      super(const FreedoomTestDebugPageState()) {
    unawaited(reload());
  }

  final FreedoomTestDebugService _service;

  Future<void> reload() => _run(() async {});

  Future<void> setMark(String node, bool? value) =>
      _run(() => _service.setMark(node, value));

  Future<void> setIpCountry(String? code) =>
      _run(() => _service.setIpCountry(code));

  Future<void> clearLog() => _run(_service.clearLog);

  Future<void> share() => _run(_service.share);

  Future<void> _run(Future<void> Function() action) async {
    emit(FreedoomTestDebugPageState(data: state.data, busy: true));
    String? message;
    try {
      await action();
    } on Object catch (error) {
      message = 'Ошибка: $error';
    }
    try {
      final data = await _service.load();
      emit(FreedoomTestDebugPageState(data: data, message: message));
    } on Object catch (error) {
      emit(
        FreedoomTestDebugPageState(
          data: state.data,
          message: message ?? 'Ошибка: $error',
        ),
      );
    }
  }
}

class FreedoomTestDebugPage extends StatelessWidget {
  const FreedoomTestDebugPage({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => FreedoomTestDebugController(),
    child: BlocBuilder<FreedoomTestDebugController, FreedoomTestDebugPageState>(
      builder: (context, state) {
        final controller = context.read<FreedoomTestDebugController>();
        return FreedoomTestDebugView(
          state: state,
          onReload: controller.reload,
          onMark: controller.setMark,
          onIpCountry: controller.setIpCountry,
          onShare: controller.share,
          onClearLog: controller.clearLog,
        );
      },
    ),
  );
}

class FreedoomTestDebugView extends StatelessWidget {
  const FreedoomTestDebugView({
    super.key,
    required this.state,
    required this.onReload,
    required this.onMark,
    required this.onIpCountry,
    required this.onShare,
    required this.onClearLog,
  });

  final FreedoomTestDebugPageState state;
  final VoidCallback onReload;
  final void Function(String node, bool? value) onMark;
  final void Function(String? code) onIpCountry;
  final VoidCallback onShare;
  final VoidCallback onClearLog;

  static String _location(FreedoomLocation? l) => switch (l) {
    FreedoomLocation.russia => 'Россия',
    FreedoomLocation.abroad => 'за границей',
    null => 'неизвестно',
  };

  @override
  Widget build(BuildContext context) {
    final data = state.data;
    final theme = Theme.of(context);
    Widget title(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
      child: Text(text, style: theme.textTheme.titleSmall),
    );
    return FreedoomScaffold(
      title: 'Отладка (тест)',
      children: [
        if (state.busy) const LinearProgressIndicator(),
        if (state.message != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              state.message!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              key: const ValueKey('freedoom-test-share'),
              onPressed: state.busy ? null : onShare,
              child: const Text('Выгрузить замеры'),
            ),
            OutlinedButton(
              onPressed: state.busy ? null : onReload,
              child: const Text('Обновить'),
            ),
            TextButton(
              onPressed: state.busy ? null : onClearLog,
              child: const Text('Очистить журнал'),
            ),
          ],
        ),
        if (data != null) ...[
          title('Сеть и страна'),
          Text('Сеть: ${data.network}'),
          if (data.operatorName != null) Text('Оператор: ${data.operatorName}'),
          Text(
            'Страна подтверждена: ${_location(data.watch.confirmed)}'
            '${data.watch.candidate == null ? '' : ', новая: '
                      '${_location(data.watch.candidate)} с '
                      '${data.watch.since?.toLocal()}'}',
          ),
          Text(
            'Режим: ${data.mode.mode == 'ru' ? 'Российские сервисы' : 'Зарубежный интернет'}'
            ', автоматический выбор: ${data.mode.automatic ? 'вкл.' : 'выкл.'}',
          ),
          const SizedBox(height: 8),
          const Text(
            'Страна по IP на Wi-Fi (бэкенда нет, задаётся вручную; на '
            'мобильной сети не используется):',
          ),
          SegmentedButton<String>(
            key: const ValueKey('freedoom-test-ip-country'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: '', label: Text('Нет')),
              ButtonSegment(value: 'RU', label: Text('Россия')),
              ButtonSegment(value: 'DE', label: Text('Другая')),
            ],
            selected: {
              data.ipCountry == null
                  ? ''
                  : data.ipCountry == 'RU'
                  ? 'RU'
                  : 'DE',
            },
            onSelectionChanged: state.busy
                ? null
                : (s) => onIpCountry(s.first.isEmpty ? null : s.first),
          ),
          title('Трафик проверок по часам'),
          if (data.trafficHours.isEmpty) const Text('Пока нет.'),
          for (final entry in data.trafficHours.entries.take(24))
            Text('${entry.key}:00 — ${_megabytes(entry.value)}'),
          title('Серверы: отметка «Россия»'),
          const Text(
            'Авто — по флагу 🇷🇺 или слову RUS в названии хоста. '
            'После смены подписка заново читается из панели.',
          ),
          for (final node in data.nodes)
            ListTile(
              key: ValueKey('freedoom-test-node-${node.name}'),
              contentPadding: EdgeInsets.zero,
              title: Text(node.name),
              subtitle: Text(node.russian ? 'Россия' : 'зарубежный'),
              trailing: DropdownButton<int>(
                value: node.manual == null ? 0 : (node.manual! ? 1 : 2),
                items: [
                  DropdownMenuItem(
                    value: 0,
                    child: Text('Авто (${node.automatic ? 'Россия' : 'нет'})'),
                  ),
                  const DropdownMenuItem(value: 1, child: Text('Россия')),
                  const DropdownMenuItem(value: 2, child: Text('Не Россия')),
                ],
                onChanged: state.busy
                    ? null
                    : (v) => onMark(node.name, v == 0 ? null : v == 1),
              ),
            ),
          title('Замеры на телефоне: ${data.probes}'),
          title('Журнал (новые сверху, до 300)'),
          for (final entry in data.log)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                _line(entry),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
            ),
        ],
      ],
    );
  }

  static String _line(Map<String, dynamic> entry) {
    final at = DateTime.tryParse(entry['at'] as String? ?? '')?.toLocal();
    final time = at == null
        ? ''
        : '${at.hour.toString().padLeft(2, '0')}:'
              '${at.minute.toString().padLeft(2, '0')}:'
              '${at.second.toString().padLeft(2, '0')}';
    final rest = Map<String, dynamic>.of(entry)
      ..remove('at')
      ..remove('kind');
    // A line written for people (Android's network messages, notes п. 41).
    final text = rest['text'];
    if (rest.length == 1 && text is String) return '$time $text';
    return '$time ${entry['kind']} ${jsonEncode(rest)}';
  }
}

/// «1.25 МБ»: bytes of node checks for the debug screen.
String _megabytes(int bytes) => '${(bytes / 1000000).toStringAsFixed(2)} МБ';
