import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';
import 'appearance_settings.dart';
import '../design/composer_icon.dart';

/// Session-menu recovery keeps the server's generation and operation identity.
/// Dismissing this view only stops observation, never a remote recovery.
class CliNetworkPanel extends StatefulWidget {
  const CliNetworkPanel({
    super.key,
    required this.scope,
    required this.title,
    required this.onClose,
  });
  final VoidCallback onClose;
  final String title;
  final SessionBusiness scope;
  @override
  State<CliNetworkPanel> createState() => _CliNetworkPanelState();
}

class _CliNetworkPanelState extends State<CliNetworkPanel> {
  Json? data, confirmation;
  String? confirmationKind, pending, uncertainOperation;
  bool uncertain = false;
  Object? error;
  Timer? timer;
  late final selection = widget.scope.model.selectionGeneration;
  bool get current =>
      mounted &&
      widget.scope.current &&
      widget.scope.model.selectionGeneration == selection;
  @override
  void initState() {
    super.initState();
    request();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> request([Json? body, String kind = 'check']) async {
    if (!current || pending != null) return;
    timer?.cancel();
    setState(() {
      pending = kind;
      error = null;
      confirmation = null;
    });
    try {
      final result = body == null
          ? await widget.scope.read(SessionResource.cliNetwork)
          : await widget.scope.write(SessionCommand.cliNetwork, body);
      if (!current) return;
      if (kind == 'forcePreview') {
        if (result['canForce'] == true &&
            result['generation'] is String &&
            result['scopeLabel'] is String &&
            result['impact'] is List) {
          confirmation = result;
          confirmationKind = 'force';
        } else {
          error = result['message'] ?? 'Unable to verify recovery scope';
        }
      } else {
        data = result;
        uncertain = false;
        uncertainOperation = null;
      }
    } catch (e) {
      if (!current) return;
      error = e;
      if (const {'recover', 'force', 'reconnect'}.contains(kind)) {
        uncertain = true;
        uncertainOperation = body?['requestId'] as String?;
      }
    } finally {
      if (mounted) setState(() => pending = null);
      if (current &&
          error == null &&
          confirmation == null &&
          const {'waiting', 'recovering'}.contains(data?['state']) &&
          data?['operationId'] is String) {
        timer = Timer(const Duration(seconds: 5), () {
          if (current) {
            request({
              'action': 'status',
              'operationId': data!['operationId'],
            }, 'status');
          }
        });
      }
    }
  }

  void confirm(String kind, Json preview) {
    timer?.cancel();
    setState(() {
      confirmation = preview;
      confirmationKind = kind;
    });
  }

  String label(String zh, String en) =>
      words(context, zh, _cliMessages[zh] ?? en);

  Widget note(String zh, String en, {bool heading = false}) => _CliParagraph(
    Text(
      label(zh, en),
      style: heading
          ? const TextStyle(
              fontSize: 16,
              height: 1.2,
              fontWeight: FontWeight.w700,
            )
          : TextStyle(
              fontSize: 13,
              height: 1.7,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
    ),
  );

  Widget action(
    String zh,
    String en,
    VoidCallback run, {
    bool danger = false,
    String icon = 'session-link',
  }) {
    final mobile = MediaQuery.sizeOf(context).width <= 640;
    final colors = Theme.of(context).colorScheme;
    return TextButton(
      onPressed: pending != null || !current ? null : run,
      style: TextButton.styleFrom(
        alignment: Alignment.centerLeft,
        minimumSize: Size(0, mobile ? 46 : 38),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: EdgeInsets.symmetric(
          horizontal: mobile ? 12 : 10,
          vertical: mobile ? 11 : 9,
        ),
        foregroundColor: danger ? colors.error : colors.onSurface,
        textStyle: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(fontSize: 14, height: 1.25, fontWeight: FontWeight.w400),
      ),
      child: Row(
        children: [
          IconTheme(
            data: IconThemeData(
              color: danger ? colors.error : colors.onSurfaceVariant,
            ),
            child: ComposerIcon(Icons.link, name: icon, size: 17),
          ),
          const SizedBox(width: 11),
          Expanded(child: Text(label(zh, en))),
        ],
      ),
    );
  }

  Widget header() {
    final mobile = MediaQuery.sizeOf(context).width <= 640;
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 5),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(10, 9, mobile ? 44 : 34, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label('检查 CLI 网络', 'Check CLI network'),
                  style: TextStyle(
                    fontSize: mobile ? 16 : 14,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  widget.title,
                  style: TextStyle(
                    fontSize: 12,
                    height: 14 / 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            top: mobile ? 8 : 7,
            right: 0,
            child: SizedBox(
              width: mobile ? 44 : 30,
              height: mobile ? 44 : 32,
              child: IconButton(
                tooltip: label('关闭', 'Close'),
                onPressed: widget.onClose,
                style: IconButton.styleFrom(
                  padding: const EdgeInsets.all(5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const ComposerIcon(
                  Icons.close,
                  name: 'session-close',
                  size: 17,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget confirmations(Json preview) {
    final kind = confirmationKind!;
    final appearance = ChatAppearanceScope.of(context);
    final style = FilledButton.styleFrom(
      backgroundColor: appearance.actionAccent,
      foregroundColor: appearance.actionInk,
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.all(10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      textStyle: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(fontSize: 14, height: 1.2, fontWeight: FontWeight.w600),
    );
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Row(
        spacing: 10,
        children: [
          Expanded(
            child: FilledButton(
              style: style,
              onPressed: pending != null || !current
                  ? null
                  : () => request({
                      'confirmed': true,
                      'generation': preview['generation'],
                      if (kind != 'recover') ...{
                        'action': kind,
                        'requestId': widget.scope.model.repository.newId(),
                      },
                      if (kind == 'force')
                        'operationId': preview['operationId'],
                    }, kind),
              child: Text(
                kind == 'force'
                    ? label('确认强制恢复', 'Force recovery')
                    : kind == 'reconnect'
                    ? label('确认重新连接', 'Reconnect')
                    : label('确认恢复', 'Recover'),
              ),
            ),
          ),
          Expanded(
            child: FilledButton(
              style: style,
              onPressed: () => setState(() => confirmation = null),
              child: Text(label('返回检查结果', 'Back to check results')),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = confirmation, value = data;
    final operation = uncertainOperation ?? value?['operationId'];
    final children = <Widget>[
      header(),
      if (error != null)
        Padding(
          padding: const EdgeInsets.all(10),
          child: Text(
            businessError(context, error),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      if (uncertain)
        note(
          '请求结果待核对；不会自动重试。请检查操作结果或重新检查网络。',
          'The result needs review and will not be retried. Check the operation or network again.',
        ),
      if (pending != null)
        note(switch (pending) {
          'status' => '正在核对恢复状态…',
          'cancel' => '正在取消等待…',
          'forcePreview' => '正在核对强制恢复范围…',
          'recover' => '正在提交 CLI 恢复…',
          'force' => '正在提交强制恢复…',
          'reconnect' => '正在提交重新连接…',
          _ => '正在检查 CLI 网络…',
        }, ''),
      if (preview != null) ...[
        if (textValue(preview['message']).isNotEmpty)
          note(textValue(preview['message']), textValue(preview['message'])),
        note(
          confirmationKind == 'force'
              ? '确认强制恢复此配置？'
              : confirmationKind == 'reconnect'
              ? '从当前保存状态重新连接？'
              : '确认恢复共享服务？',
          confirmationKind == 'force'
              ? 'Force recovery of this configuration?'
              : confirmationKind == 'reconnect'
              ? 'Reconnect from the currently saved state?'
              : 'Recover the shared service?',
          heading: true,
        ),
        if (confirmationKind == 'force') ...[
          note(
            textValue(preview['scopeLabel']),
            textValue(preview['scopeLabel']),
          ),
          note(
            '将中断此配置中正在运行或状态未知的任务，影响范围可能包含未列出的会话。聊天历史会保留。',
            'Running or unknown tasks in this configuration will be interrupted, including sessions not listed. Chat history is kept.',
          ),
          _CliParagraph(
            Padding(
              padding: const EdgeInsets.only(left: 24),
              child: Column(
                children: [
                  for (final row in jsonRows(preview['impact']))
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(width: 16, child: Text('•')),
                        Expanded(
                          child: Text(
                            textValue(row['title'] ?? row['sessionId']),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ] else if (confirmationKind == 'reconnect')
          note(
            '以前的接续回执仍未知；此操作不重放旧提供商设置或消息。',
            'The previous continuation is still unconfirmed. Old provider settings and messages are not replayed.',
          )
        else
          note(
            '将等待此配置的全部任务安全结束后恢复。恢复期间请勿从其他客户端发起新任务。',
            'Recovery waits for all tasks in this configuration to finish safely. Do not start tasks from other clients during recovery.',
          ),
        confirmations(preview),
      ] else ...[
        if (value?['message'] != null || value?['notice'] != null)
          note(
            textValue(value!['message'] ?? value['notice']),
            textValue(value['message'] ?? value['notice']),
          )
        else if (value?['connected'] is bool)
          note(
            value!['connected'] ? 'CLI 连接已恢复' : 'CLI 连接尚未确认，请继续原会话或重新检查。',
            value['connected'] ? 'CLI connection restored' : 'CLI connection is unconfirmed. Continue the original chat or check again.',
          ),
        if (value?['state'] != null)
          note(
            switch (value!['state']) {
              'waiting' => '等待任务安全结束',
              'recovering' => '正在恢复共享服务',
              'cancelled' => '已取消等待',
              'complete' => '恢复操作已结束',
              'unknown' => '操作结果待核对',
              'failed' => '恢复未完成',
              'superseded' => '此操作已被新的明确操作替代',
              _ => textValue(value['state']),
            },
            switch (value['state']) {
              'waiting' => 'Waiting for tasks to finish safely',
              'recovering' => 'Recovering shared service',
              'cancelled' => 'Wait canceled',
              'complete' => 'Recovery finished',
              'unknown' => 'Result needs review',
              'failed' => 'Recovery incomplete',
              'superseded' => 'Replaced by a new explicit operation',
              _ => textValue(value['state']),
            },
          ),
        if (value?['canRecover'] == true &&
            value?['generation'] is String &&
            !uncertain)
          action(
            value!['action'] == 'reconnect'
                ? '从当前保存状态重新连接…'
                : value['willWait'] == true || value['state'] == 'waiting'
                ? '等待任务结束后恢复…'
                : '恢复 CLI 连接…',
            value['action'] == 'reconnect'
                ? 'Reconnect from saved state…'
                : value['willWait'] == true || value['state'] == 'waiting'
                ? 'Recover after tasks finish…'
                : 'Recover CLI connection…',
            () => confirm(
              value['action'] == 'reconnect' ? 'reconnect' : 'recover',
              value,
            ),
          ),
        if (value?['canCancel'] == true && value?['operationId'] is String)
          action(
            '取消等待',
            'Cancel wait',
            () => request({
              'action': 'cancel',
              'operationId': value!['operationId'],
            }, 'cancel'),
            icon: 'session-close',
          ),
        if (operation != null)
          action(
            '核对操作结果',
            'Check operation result',
            () => request({
              'action': 'status',
              'operationId': operation,
            }, 'status'),
            icon: 'session-info',
          ),
        action('重新检查网络', 'Recheck network', () => request()),
        action(
          '检查强制恢复范围…',
          'Check forced recovery scope…',
          () => request({'action': 'forcePreview'}, 'forcePreview'),
          danger: true,
          icon: 'session-info',
        ),
      ],
      note(
        '关闭或返回只收起面板，不会取消已提交的恢复。',
        'Closing or going back only hides this panel. Submitted recovery continues.',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++)
          if (children[i] case final _CliParagraph paragraph)
            Padding(
              padding: EdgeInsets.fromLTRB(
                10,
                i > 0 && children[i - 1] is _CliParagraph
                    ? 0
                    : i == 1
                    ? 7
                    : 12,
                10,
                12,
              ),
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  fontSize: 13,
                  height: 1.7,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                child: paragraph.child,
              ),
            )
          else
            children[i],
      ],
    );
  }
}

class _CliParagraph extends StatelessWidget {
  const _CliParagraph(this.child);
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

// Fixed v2.2.2 session-menu translations; unknown server text is unchanged.
const _cliMessages = <String, String>{
  "天": "d",
  "等待任务": "Waiting tasks",
  "收起": "Collapse",
  "检查 CLI 网络": "Check CLI network",
  "正在检查 CLI 网络…": "Checking the CLI network…",
  "CLI 连接尚未确认，请继续原会话或重新检查。": "The CLI connection is not confirmed. Continue the original chat or check again.",
  "正在核对恢复状态…": "Checking recovery status…",
  "正在取消等待…": "Cancelling the wait…",
  "正在核对强制恢复范围…": "Checking the force recovery scope…",
  "正在提交 CLI 恢复…": "Submitting CLI recovery…",
  "正在提交强制恢复…": "Submitting force recovery…",
  "正在提交重新连接…": "Submitting reconnection…",
  "请求结果待核对；不会自动重试。请检查操作结果或重新检查网络。": "The request result is unconfirmed. It will not retry automatically. Check the operation result or check the network again.",
  "确认强制恢复此配置？": "Force recovery for this configuration?",
  "将中断此配置中正在运行或状态未知的任务，影响范围可能包含未列出的会话。聊天历史会保留。": "This interrupts running or unverified tasks in this configuration, including sessions that may not be listed. Saved chat history is preserved.",
  "从当前保存状态重新连接？": "Reconnect from the current saved state?",
  "以前的接续回执仍未知；此操作不重放旧提供商设置或消息。": "The previous resume receipt remains unconfirmed. This does not replay previous provider settings or messages.",
  "确认恢复共享服务？": "Recover the shared service?",
  "将等待此配置的全部任务安全结束后恢复。恢复期间请勿从其他客户端发起新任务。": "Recovery waits for all tasks in this configuration to finish safely. Do not start new tasks from other clients during recovery.",
  "确认强制恢复": "Force recovery",
  "确认重新连接": "Reconnect",
  "确认恢复": "Recover",
  "返回检查结果": "Back to results",
  "等待任务安全结束": "Waiting for tasks to finish safely",
  "正在恢复共享服务": "Recovering the shared service",
  "已取消等待": "Wait cancelled",
  "恢复操作已结束": "Recovery operation finished",
  "操作结果待核对": "Operation result unconfirmed",
  "恢复未完成": "Recovery incomplete",
  "此操作已被新的明确操作替代": "Replaced by a new explicitly confirmed operation",
  "从当前保存状态重新连接…": "Reconnect from saved state…",
  "等待任务结束后恢复…": "Recover after tasks finish…",
  "恢复 CLI 连接…": "Recover CLI connection…",
  "取消等待": "Cancel wait",
  "核对操作结果": "Check operation result",
  "重新检查网络": "Check network again",
  "检查强制恢复范围…": "Review force recovery scope…",
  "关闭或返回只收起面板，不会取消已提交的恢复。": "Closing or going back only dismisses this panel. It does not cancel a submitted recovery.",
  "CLI 连接已恢复": "CLI connection restored",
  "结果待核对": "Result unconfirmed",
  "提供商": "Provider",
  "已取消": "Cancelled",
  "状态未知": "Unknown state",
  "确认恢复共享服务": "Confirm service recovery",
  "客户端": "Client",
  "返回": "Back",
  "重新检查": "Check again",
  "设置": "Settings",
  "继续": "Continue",
  "取消": "Cancel",
  "完成": "Done",
  "聊天": "Chats",
  "重新连接": "Reconnect",
  "关闭": "Close",
  "后恢复": " until reset",
  "重试": "Retry",
  "历史": "History",
  "提交": "Commit",
  "保存": "Save",
  "连接": "Connect",
  "配置": "Configure",
  "中": "Medium",
};
