import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import 'common.dart';

Future<void> openSessionNotifications(
  BuildContext context,
  SessionBusiness scope,
) => showDialog<void>(
  context: context,
  barrierColor: const Color(0x660c1626),
  builder: (_) => _SessionNotifications(scope: scope),
);

class _SessionNotifications extends StatefulWidget {
  const _SessionNotifications({required this.scope});
  final SessionBusiness scope;

  @override
  State<_SessionNotifications> createState() => _SessionNotificationsState();
}

class _SessionNotificationsState extends State<_SessionNotifications> {
  SessionBusiness get scope => widget.scope;
  late final selection = scope.model.selectionGeneration;
  String requests = 'inherit', completion = 'inherit';
  bool loading = true,
      loaded = false,
      saving = false,
      uncertain = false,
      closing = false;
  Json? value;
  Object? error;

  bool get current =>
      mounted &&
      scope.current &&
      selection == scope.model.selectionGeneration &&
      (scope.model.selected != scope.session ||
          scope.model.snapshot?.accountIdentity ==
              scope.snapshot.accountIdentity);

  @override
  void initState() {
    super.initState();
    value = scope.model.notificationSettingsReading(scope.snapshot);
    requests = textValue(value?['requests'] ?? 'inherit');
    completion = textValue(value?['completion'] ?? 'inherit');
    load();
  }

  Future<void> load() async {
    try {
      final result = await scope.read(SessionResource.notifications);
      if (!current) return;
      value = result;
      loaded = true;
      scope.model.rememberNotificationSettings(scope.snapshot, result);
      requests = textValue(result['requests'] ?? 'inherit');
      completion = textValue(result['completion'] ?? 'inherit');
    } catch (failure) {
      if (current) error = failure;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> save() async {
    if (!current || loading || saving || uncertain || !loaded) return;
    setState(() {
      saving = true;
      error = null;
    });
    final body = {'requests': requests, 'completion': completion};
    try {
      final result = await scope.write(SessionCommand.notifications, body);
      if (!mounted || !current || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      scope.model.rememberNotificationSettings(scope.snapshot, {
        ...?value,
        ...body,
        ...result,
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            words(context, '聊天提醒设置已保存', 'Chat notification settings saved'),
          ),
        ),
      );
      Navigator.pop(context);
    } catch (failure) {
      if (!current) return;
      setState(() {
        error = failure;
        uncertain =
            failure is! BusinessWriteFailure ||
            failure.kind != OutcomeKind.notSubmitted;
      });
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget field(
    String key,
    String zh,
    String en,
    String selected,
    ValueChanged<String> changed,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          words(context, zh, en),
          style: const TextStyle(fontSize: 13, height: 16 / 13),
        ),
        const SizedBox(height: 8),
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(4),
          ),
          child: SizedBox(
            height: 21,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: ValueKey(key),
                  value: const {'inherit', 'on', 'off'}.contains(selected)
                      ? selected
                      : 'inherit',
                  isExpanded: true,
                  isDense: true,
                  style: TextStyle(
                    fontFamily: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.fontFamily,
                    fontSize: 13,
                    color: colors.onSurface,
                  ),
                  icon: const Icon(Icons.unfold_more, size: 12),
                  iconDisabledColor: colors.onSurface,
                  disabledHint: Text(switch (selected) {
                    'on' => words(context, '开启', 'On'),
                    'off' => words(context, '关闭', 'Close'),
                    _ => words(context, '跟随全局设置', 'Use global setting'),
                  }, style: TextStyle(color: colors.onSurface)),
                  items: [
                    for (final entry in {
                      'inherit': words(context, '跟随全局设置', 'Use global setting'),
                      'on': words(context, '开启', 'On'),
                      'off': words(context, '关闭', 'Close'),
                    }.entries)
                      DropdownMenuItem(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                  ],
                  onChanged: loading || !loaded
                      ? null
                      : (v) => setState(() => changed(v!)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scope.model,
    builder: (context, _) {
      if (!current) {
        if (!closing) {
          closing = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          });
        }
        return const SizedBox.shrink();
      }
      final colors = Theme.of(context).colorScheme;
      return BridgePicker(
        title: words(context, '聊天通知设置', 'Chat notification settings'),
        closeTooltip: words(context, '关闭通知设置', 'Close notification settings'),
        closeIcon: Text(
          '×',
          style: TextStyle(
            fontSize: 23,
            height: 1,
            color: colors.onSurfaceVariant,
          ),
        ),
        headerSpacing: 16,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            field(
              'notification-requests',
              '请求处理通知',
              'Approval notifications',
              requests,
              (v) => requests = v,
            ),
            const SizedBox(height: 16),
            field(
              'notification-completion',
              '运行完毕通知',
              'Completion notifications',
              completion,
              (v) => completion = v,
            ),
            const SizedBox(height: 16),
            if (value != null) ...[
              Text(
                value!['available'] == true
                    ? words(context, '通知通道已开启', 'Notification channel enabled')
                    : words(
                        context,
                        '尚未配置通知通道，请在第三方通知中配置。',
                        'No notification channel configured. Set one up in Third-party notifications.',
                      ),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.6,
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (error != null) ...[
              Text(
                businessError(context, error),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.6,
                  color: colors.error,
                ),
              ),
              const SizedBox(height: 12),
            ],
            FilledButton(
              onPressed: loading || saving || uncertain || !loaded
                  ? null
                  : save,
              style: FilledButton.styleFrom(
                disabledBackgroundColor: Color.alphaBlend(
                  colors.primary.withValues(alpha: .45),
                  Theme.of(context).scaffoldBackgroundColor,
                ),
                disabledForegroundColor: Color.alphaBlend(
                  colors.onPrimary.withValues(alpha: .45),
                  Theme.of(context).scaffoldBackgroundColor,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                minimumSize: const Size(0, 41),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: TextStyle(
                  fontFamily: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.fontFamily,
                  fontSize: 14,
                  height: 17 / 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
              child: Text(words(context, '保存配置', 'Save settings')),
            ),
          ],
        ),
      );
    },
  );
}
