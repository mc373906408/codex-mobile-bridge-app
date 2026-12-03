import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import '../design/composer_icon.dart';
import 'common.dart';

String permissionIconName(String preset) => switch (preset) {
  'ask' || 'default' || 'build' => 'permissions',
  'auto-review' || 'guarded' => 'permission-review',
  'full-access' ||
  'bypassPermissions' ||
  'auto-allow' ||
  'yolo' => 'permission-full',
  'acceptEdits' => 'edit',
  'plan' => 'plan',
  'desktop' => 'permission-desktop',
  'mobile-ask' => 'permission-mobile',
  _ => 'permission-custom',
};

String sessionPermissionLabel(BuildContext context, Json state) {
  final label = textValue(state['permissionLabel']);
  if (label.isNotEmpty) return label;
  return switch (state['permissionMode']) {
    'ask' => words(context, '请求批准', 'Ask for approval'),
    'auto-review' => words(context, '帮我批准', 'Approve for me'),
    'full-access' => words(context, '完全访问', 'Full access'),
    _ => words(context, '权限', 'Permissions'),
  };
}

Future<void> sessionPermissions(BuildContext context, SessionBusiness scope) =>
    showDialog<void>(
      context: context,
      barrierColor: const Color(0x66111827),
      builder: (_) => _PermissionDialog(scope: scope),
    );

class _PermissionDialog extends StatefulWidget {
  const _PermissionDialog({required this.scope});
  final SessionBusiness scope;
  @override
  State<_PermissionDialog> createState() => _PermissionDialogState();
}

class _PermissionDialogState extends State<_PermissionDialog> {
  SessionBusiness get scope => widget.scope;
  late final String runtime, account;
  bool get codex => scope.session.provider == Provider.codex;
  bool get current {
    final snapshot = scope.model.snapshot;
    final metadata = jsonObject(snapshot?.metadata);
    final state = metadata['session'] is Map
        ? jsonObject(metadata['session'])
        : metadata;
    return scope.current &&
        scope.model.selected == scope.session &&
        snapshot?.accountIdentity == account &&
        (!codex ||
            (jsonObject(state['access'])['runtime'] ?? 'desktop') == runtime);
  }

  List<Json> options = [];
  String selected = '';
  String? pending;
  bool loading = true, saving = false;
  Object? error;
  int revision = 0;

  @override
  void initState() {
    super.initState();
    // Freeze the opening identity before the first asynchronous refresh.
    runtime = textValue(
      jsonObject(scope.state['access'])['runtime'] ?? 'desktop',
    );
    account = scope.snapshot.accountIdentity;
    load();
  }

  @override
  void dispose() {
    revision++;
    super.dispose();
  }

  Future<void> load() async {
    if (!current) return;
    final request = ++revision;
    setState(() => loading = true);
    try {
      await scope.refresh();
      if (!mounted || request != revision || !current) return;
      final state = scope.state, access = jsonObject(scope.state['access']);
      if (codex && (access['runtime'] ?? 'desktop') != runtime) {
        throw StateError('Session runtime changed; reopen permission settings');
      }
      if (codex && access['canChangePermissions'] != true ||
          !codex && scope.capabilities['permissions'] != true) {
        throw StateError('Permissions are unavailable for this chat');
      }
      // The ordinary desktop API only supports permission writes. Its GET
      // endpoint is reserved for capability checks on Linux and native CLI.
      final data =
          codex && runtime != 'cli' && state['linuxPermissionChecks'] != true
          ? <String, dynamic>{
              'current': state['permissionMode'],
              'options': [
                for (final preset in ['ask', 'auto-review', 'full-access'])
                  {'preset': preset, 'available': true},
              ],
            }
          : await scope.read(SessionResource.permissions);
      if (!mounted || request != revision || !current) return;
      setState(() {
        options = jsonRows(data['options'])
            .where(
              (option) =>
                  !codex ||
                  const {
                    'ask',
                    'auto-review',
                    'full-access',
                  }.contains(option['preset']),
            )
            .toList();
        selected = textValue(
          data['current'] ?? data['mode'] ?? state['permissionMode'],
        );
        error = null;
      });
      if (pending != null && selected == pending) complete();
    } catch (e) {
      if (mounted && request == revision) setState(() => error = e);
    } finally {
      if (mounted && request == revision) setState(() => loading = false);
    }
  }

  String optionId(Json option) =>
      textValue(option['preset'] ?? option['value'] ?? option['id']);
  bool available(Json option) =>
      codex ? option['available'] == true : option['available'] != false;

  void complete() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final messenger = ScaffoldMessenger.of(context);
    final text = words(context, '权限已更新', 'Permissions updated');
    Navigator.pop(context);
    messenger.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> save(Json option) async {
    if (!current ||
        saving ||
        loading ||
        pending != null ||
        !available(option)) {
      return;
    }
    final chosen = optionId(option);
    if (chosen.isEmpty) return;
    if (chosen == selected) {
      Navigator.pop(context);
      return;
    }
    setState(() => saving = true);
    final elevated =
        chosen == 'full-access' ||
        chosen == 'bypassPermissions' ||
        option['requiresConfirmation'] == true;
    try {
      if (elevated &&
          !await confirmAction(
            context,
            words(context, '启用完全访问？', 'Enable full access?'),
            words(
              context,
              '允许此会话完全访问电脑文件和网络？请仅在信任任务内容时开启。',
              'Allow this chat full access to computer files and the network? Enable only for tasks you trust.',
            ),
            danger: true,
          )) {
        return;
      }
      if (!mounted || !current) return;
      setState(() {
        pending = chosen;
        error = null;
      });
      final result = await scope.write(
        SessionCommand.permissions,
        codex
            ? {
                'preset': chosen,
                'confirmed': elevated,
                'expectedRuntime': runtime,
              }
            : {'mode': chosen, if (elevated) 'confirmed': true},
      );
      if (!mounted || !current) return;
      if (codex
          ? result['confirmed'] == true
          : result['mode'] == chosen ||
                scope.state['permissionMode'] == chosen) {
        complete();
      }
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  (String, String, IconData) copyFor(BuildContext context, Json option) =>
      switch (optionId(option)) {
        'ask' => (
          words(context, '请求批准', 'Ask for approval'),
          words(
            context,
            '需要额外权限时询问你。',
            'Ask you when extra permissions are needed.',
          ),
          Icons.shield_outlined,
        ),
        'auto-review' => (
          words(context, '帮我批准', 'Approve for me'),
          words(
            context,
            '由 Codex 审核需要额外权限的操作。',
            'Codex reviews actions that need extra permissions.',
          ),
          Icons.verified_user_outlined,
        ),
        'full-access' => (
          words(context, '完全访问权限', 'Full access'),
          words(
            context,
            '允许访问工作区外的文件和网络，无需逐次批准。',
            'Allow access to files outside the workspace and the network without individual approval.',
          ),
          Icons.bolt_outlined,
        ),
        _ => (
          textValue(option['label'] ?? option['name'] ?? optionId(option)),
          textValue(option['description']),
          Icons.shield_outlined,
        ),
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scope.model,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      return PopScope(
        canPop: true,
        child: BridgePicker(
          key: const Key('session-permissions-dialog'),
          title: words(context, '会话权限', 'Chat permissions'),
          closeKey: const Key('close-permissions'),
          closeEnabled: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                words(
                  context,
                  '保存后从下一轮生效',
                  'Applies from the next turn after saving',
                ),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.6,
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              if (loading || saving && pending != null)
                const LinearProgressIndicator(minHeight: 2),
              for (final option in options) ...[
                Builder(
                  builder: (context) {
                    final (title, description, icon) = copyFor(context, option);
                    final chosen = optionId(option) == selected;
                    final allowed = available(option);
                    return Semantics(
                      selected: chosen,
                      child: Material(
                        color: chosen
                            ? colors.primaryContainer
                            : colors.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: chosen
                                ? colors.primary
                                : colors.outlineVariant,
                          ),
                        ),
                        child: InkWell(
                          key: ValueKey('permission-${optionId(option)}'),
                          borderRadius: BorderRadius.circular(14),
                          onTap:
                              current &&
                                  !loading &&
                                  !saving &&
                                  pending == null &&
                                  allowed
                              ? () => save(option)
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 17,
                              vertical: 19,
                            ),
                            child: Row(
                              spacing: 16,
                              children: [
                                IconTheme(
                                  data: IconThemeData(
                                    color: allowed
                                        ? colors.onSurface
                                        : colors.onSurfaceVariant,
                                  ),
                                  child: ComposerIcon(
                                    icon,
                                    name: permissionIconName(optionId(option)),
                                    size: 24,
                                  ),
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        title,
                                        style: TextStyle(
                                          fontSize: 16,
                                          height: 1.5,
                                          fontWeight: FontWeight.w600,
                                          color: allowed
                                              ? colors.onSurface
                                              : colors.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        allowed
                                            ? description
                                            : textValue(option['reason'])
                                                  .isNotEmpty
                                            ? textValue(option['reason'])
                                            : words(
                                                context,
                                                '当前运行环境不支持此权限。',
                                                'Unavailable in this runtime.',
                                              ),
                                        style: TextStyle(
                                          fontSize: 13,
                                          height: 1.55,
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: chosen
                                      ? IconTheme(
                                          data: IconThemeData(
                                            color: colors.primary,
                                          ),
                                          child: const ComposerIcon(
                                            Icons.check,
                                            size: 18,
                                          ),
                                        )
                                      : null,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
              ],
              if (!current ||
                  error != null ||
                  pending != null ||
                  !loading && options.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    !current
                        ? words(
                            context,
                            '聊天或运行环境已切换，请重新打开权限设置。',
                            'Chat or runtime changed. Reopen permission settings.',
                          )
                        : error != null
                        ? businessError(context, error)
                        : pending != null
                        ? words(
                            context,
                            '已提交权限设置，等待桌面确认。',
                            'Permissions submitted. Waiting for desktop confirmation.',
                          )
                        : words(
                            context,
                            '当前客户端未提供可用的权限选项。',
                            'No permission options are available.',
                          ),
                    style: TextStyle(
                      fontSize: 12,
                      color: error != null
                          ? colors.error
                          : colors.onSurfaceVariant,
                    ),
                  ),
                ),
              if (error != null ||
                  pending != null ||
                  !loading && options.isEmpty)
                TextButton.icon(
                  key: const Key('refresh-permissions'),
                  onPressed: loading || saving || !current ? null : load,
                  icon: const Icon(Icons.refresh),
                  label: Text(words(context, '刷新', 'Refresh')),
                ),
            ],
          ),
        ),
      );
    },
  );
}
