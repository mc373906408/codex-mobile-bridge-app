import '../design/bridge_theme.dart';

import 'dart:convert';

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';
import 'model_settings.dart';
import 'context_usage.dart';
import 'skill_picker.dart';
import 'session_permissions.dart';
import 'message_management.dart';
export 'message_management.dart';
import 'session_notifications.dart';
export 'session_notifications.dart';

class SessionControlsPage extends StatefulWidget {
  const SessionControlsPage({super.key, required this.scope});
  final SessionBusiness scope;
  @override
  State<SessionControlsPage> createState() => _SessionControlsState();
}

class _SessionControlsState extends State<SessionControlsPage> {
  SessionBusiness get scope => widget.scope;
  bool busy = false;
  Future<void> run(Future<void> Function() task) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await task();
      if (scope.current) {
        await scope.refresh();
      }
    } catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = scope.model, caps = scope.capabilities, state = scope.state;
    final editing = model.selected == scope.session && model.draftEditable;
    final goal = jsonObject(state['goal']);
    final access = jsonObject(state['access']);
    return Scaffold(
      appBar: BridgeNavigationBar(
        title: Text(words(context, '任务与聊天设置', 'Task & chat settings')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (busy) const LinearProgressIndicator(),
          ListTile(
            title: Text(
              words(context, '模型与思考强度', 'Model and reasoning effort'),
            ),
            subtitle: Text(
              '${scope.snapshot.model} · ${scope.snapshot.effort}',
            ),
            enabled: !busy && scope.snapshot.capabilities.models,
            onTap: () => run(() async {
              await scopedModelDialog(context, scope);
            }),
          ),
          if (editing) ...[
            ListTile(
              title: Text(words(context, '发送方式', 'Delivery mode')),
              subtitle: Text(
                model.effectiveFollowUp == 'steer'
                    ? words(context, '补充当前任务', 'Steer current task')
                    : words(context, '完成后发送', 'Send when done'),
              ),
              onTap: busy
                  ? null
                  : () async {
                      final value = await chooseValue(
                        context,
                        words(context, '发送方式', 'Delivery mode'),
                        {
                          if (caps['queue'] != false)
                            'queue': words(context, '排队发送', 'Queue'),
                          if (scope.snapshot.capabilities.steer)
                            'steer': words(
                              context,
                              '补充当前任务',
                              'Steer current task',
                            ),
                        },
                      );
                      if (value != null && mounted && scope.current) {
                        model.setComposerPreferences(
                          scope.session.computerId,
                          model.composerPreferences.withFollowUp(value),
                        );
                        setState(() {});
                      }
                    },
            ),
            ListTile(
              title: Text(words(context, '工作模式', 'Work mode')),
              subtitle: Text(
                textValue(model.draftOptions['workMode'] ?? 'default'),
              ),
              enabled: model.composerSendMode != 'steer',
              onTap: busy
                  ? null
                  : () async {
                      final value = await chooseValue(
                        context,
                        words(context, '工作模式', 'Work mode'),
                        {
                          'default': words(context, '普通', 'Default'),
                          if (caps['plan'] != false)
                            'plan': words(context, '先规划再执行', 'Plan'),
                          if (caps['goal'] == true ||
                              scope.session.provider == Provider.codex &&
                                  access['canUseGoal'] == true &&
                                  state['goalRuntimeAvailable'] != false)
                            'goal': words(
                              context,
                              '目标：持续执行至完成、暂停或取消',
                              'Goal: continue until complete, paused or canceled',
                            ),
                        },
                      );
                      if (value != null && mounted) {
                        model.setDraftOption('workMode', value);
                        setState(() {});
                      }
                    },
            ),
            if (caps['skills'] == true ||
                scope.session.provider == Provider.codex &&
                    access['canSelectSkills'] == true)
              ListTile(
                title: const Text('Skill'),
                subtitle: Text(
                  (model.draftOptions['skills'] as List? ?? []).join(', '),
                ),
                onTap: busy
                    ? null
                    : () async {
                        await skillPickerDialog(context, scope);
                        if (mounted) setState(() {});
                      },
              ),
            for (final ref in model.fileReferences)
              ListTile(
                leading: const Icon(Icons.insert_drive_file_outlined),
                title: Text(textValue(ref['path'])),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    model.setDraftOption(
                      'references',
                      model.fileReferences
                          .where((r) => r['path'] != ref['path'])
                          .toList(),
                    );
                    setState(() {});
                  },
                ),
              ),
          ],
          if (caps['permissions'] == true ||
              access['canChangePermissions'] == true)
            ListTile(
              title: Text(words(context, '权限', 'Permissions')),
              subtitle: Text(sessionPermissionLabel(context, state)),
              onTap: busy ? null : permissions,
            ),
          ListTile(
            title: Text(
              words(context, '队列与未确认消息', 'Queued & unconfirmed messages'),
            ),
            onTap: busy ? null : () => openMessageManagement(context, scope),
          ),
          ContextUsageCard(state: state),
          if (caps['compact'] == true)
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => run(() async {
                      if (await confirmContextCompaction(context) && mounted) {
                        await scope.write(SessionCommand.compact, {});
                      }
                    }),
              child: Text(words(context, '压缩上下文', 'Compact context')),
            ),
          if (goal.isNotEmpty) ...[
            ListTile(
              title: Text(words(context, '目标', 'Goal')),
              subtitle: SelectableText(textValue(goal['objective'])),
            ),
            Text(
              '${goal['status']} · ${goal['tokensUsed'] ?? 0} / ${goal['tokenBudget'] ?? "∞"} tokens',
            ),
            Wrap(
              spacing: 8,
              children: [
                if (goal['status'] == 'paused' || caps['goalResume'] == true)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => run(
                            () => goalAction('status', {'status': 'active'}),
                          ),
                    child: Text(words(context, '恢复目标', 'Resume goal')),
                  ),
                if (goal['status'] != 'paused' &&
                    goal['status'] != 'complete' &&
                    caps['goalPause'] != false)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => run(
                            () => goalAction('status', {'status': 'paused'}),
                          ),
                    child: Text(words(context, '暂停目标', 'Pause goal')),
                  ),
                if (goal['status'] == 'paused' && caps['goalEdit'] != false)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => run(() async {
                            final text = await promptText(
                              context,
                              words(context, '修改目标', 'Edit goal'),
                              initial: textValue(goal['objective']),
                              multiline: true,
                            );
                            if (text?.trim().isNotEmpty == true) {
                              await goalAction('edit', {
                                'objective': text!.trim(),
                              });
                            }
                          }),
                    child: Text(words(context, '修改目标', 'Edit goal')),
                  ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => run(() async {
                          if (await confirmAction(
                            context,
                            words(context, '关闭目标？', 'Cancel goal?'),
                            words(
                              context,
                              '关闭目标不会撤销已经执行的操作；当前回复可能继续运行。',
                              'Canceling does not undo completed operations. The current reply may continue.',
                            ),
                          )) {
                            await goalAction('cancel', {});
                          }
                        }),
                  child: Text(words(context, '关闭目标', 'Clear goal')),
                ),
              ],
            ),
          ],
          if (caps['notifications'] != false)
            ListTile(
              title: Text(words(context, '此聊天的通知', 'Chat notifications')),
              onTap: busy ? null : () => run(notifications),
            ),
          if (scope.session.provider == Provider.codex &&
              access['runtime'] == 'cli')
            ListTile(
              title: Text(
                words(context, 'CLI 网络诊断', 'CLI network diagnostics'),
              ),
              onTap: busy
                  ? null
                  : () => run(() async {
                      final value = await scope.read(
                        SessionResource.cliNetwork,
                      );
                      if (context.mounted) {
                        await Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => DetailTextPage(
                              title: 'CLI',
                              text: const JsonEncoder.withIndent('  ')
                                  .convert(value),
                            ),
                          ),
                        );
                      }
                    }),
            ),
        ],
      ),
    );
  }

  Future<void> permissions() async {
    await sessionPermissions(context, scope);
    if (mounted) setState(() {});
  }

  Future<void> goalAction(String action, Json fields) async {
    final goal = jsonObject(scope.state['goal']);
    final expected = <String, dynamic>{
      for (final key in [
        'objective',
        'status',
        'createdAt',
        'createdAtMs',
        'goalId',
        'revision',
      ])
        if (goal[key] != null) key: goal[key],
    };
    await scope.write(
      scope.session.provider == Provider.codex
          ? {
              'edit': SessionCommand.goalEdit,
              'status': SessionCommand.goalStatus,
              'cancel': SessionCommand.goalCancel,
            }[action]!
          : SessionCommand.goal,
      {
        ...fields,
        'expected': expected,
        if (scope.session.provider != Provider.codex) 'operation': action,
      },
    );
  }

  Future<void> notifications() => openSessionNotifications(context, scope);
}
