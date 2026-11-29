import 'dart:convert';

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import '../design/bridge_theme.dart';
import '../design/selection_controls.dart';
import 'appearance_settings.dart';
import 'common.dart';
import 'message_content.dart';

Future<void> reviewApproval(
  BuildContext context,
  BridgeViewModel model,
  SessionSnapshot snapshot,
  ApprovalRequest request,
) => Navigator.push(
  context,
  MaterialPageRoute<void>(
    builder: (_) =>
        ApprovalPage(model: model, snapshot: snapshot, request: request),
  ),
);

class _McpNumberStepper extends StatelessWidget {
  const _McpNumberStepper({
    required this.controller,
    required this.integer,
    required this.label,
    required this.enabled,
  });
  final TextEditingController controller;
  final bool integer, enabled;
  final String label;

  void step(int direction) {
    final value = num.tryParse(controller.text);
    final next = value == null || !value.isFinite
        ? direction
        : integer
        ? (direction > 0 ? value.floor() + 1 : value.ceil() - 1)
        : value + direction;
    final text = next == next.roundToDouble()
        ? next.toInt().toString()
        : next.toString();
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Column(
      children: [
        for (final direction in [1, -1])
          Expanded(
            child: Semantics(
              button: true,
              enabled: enabled,
              label:
                  '${words(context, direction > 0 ? '增加' : '减少', direction > 0 ? 'Increase' : 'Decrease')} $label',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: enabled ? () => step(direction) : null,
                child: Center(
                  child: Icon(
                    direction > 0
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 12,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class ApprovalPage extends StatefulWidget {
  const ApprovalPage({
    super.key,
    required this.model,
    required this.snapshot,
    required this.request,
    this.inline = false,
    this.followsContent = false,
  });
  final BridgeViewModel model;
  final SessionSnapshot snapshot;
  final ApprovalRequest request;
  final bool inline;
  final bool followsContent;
  @override
  State<ApprovalPage> createState() => _ApprovalState();
}

class _ApprovalState extends State<ApprovalPage>
    with AutomaticKeepAliveClientMixin<ApprovalPage> {
  final Map<String, TextEditingController> inputs = {};
  final Map<String, Set<String>> selections = {};
  final Json mcp = {};
  final feedback = TextEditingController();
  static const _ownAnswer = '\u0000';
  bool expandedPlan = false;
  Object? error;
  ApprovalRequest get request => widget.request;
  bool get disabled => !widget.model.canRespond(widget.snapshot, request);
  Json get raw => jsonObject(request.metadata);
  bool get codex => widget.snapshot.session.provider == Provider.codex;
  Json get params => jsonObject(codex ? raw['params'] : raw['input']);
  String get method => textValue(raw['method']);
  List<Json> get questions => jsonRows(params['questions']);

  @override
  bool get wantKeepAlive => widget.inline;

  @override
  void didUpdateWidget(covariant ApprovalPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.fingerprint == request.fingerprint) return;
    final previous = jsonObject(oldWidget.request.metadata);
    final keep = <String>{};
    if (method == 'bridge/requestUserInputAsync' &&
        previous['method'] == method) {
      final oldQuestions = jsonRows(
        jsonObject(previous['params'])['questions'],
      );
      for (final question in questions) {
        if (question['id'] is String &&
            oldQuestions.any(
              (old) => jsonEncode(old) == jsonEncode(question),
            )) {
          keep.add(question['id'] as String);
        }
      }
    }
    for (final key in inputs.keys.toList()) {
      if (!keep.contains(key)) inputs.remove(key)?.dispose();
    }
    selections.removeWhere((key, _) => !keep.contains(key));
    mcp.clear();
    feedback.clear();
    expandedPlan = false;
    error = null;
  }

  @override
  void dispose() {
    for (final c in inputs.values) {
      c.dispose();
    }
    feedback.dispose();
    super.dispose();
  }

  Future<void> submit(Json response) async {
    if (disabled) return;
    final sentRequest = request;
    setState(() => error = null);
    try {
      final reply = await widget.model.respondToApproval(
        widget.snapshot,
        request,
        response,
      );
      if (!mounted || request.fingerprint != sentRequest.fingerprint) return;
      if (reply.outcome.kind == OutcomeKind.notSubmitted) {
        setState(() => error = reply.outcome.message);
      } else if (!widget.inline &&
          reply.outcome.kind == OutcomeKind.accepted &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted && request.fingerprint == sentRequest.fingerprint) {
        setState(() => error = e);
      }
    }
  }

  String questionKey(Json q, int i) => textValue(q['id'] ?? q['question'] ?? i);
  void answers() {
    final Json values = {};
    for (var i = 0; i < questions.length; i++) {
      final key = questionKey(questions[i], i),
          text = inputs[key]?.text.trim() ?? '';
      final chosen = selections[key] ?? const <String>{};
      final single = codex && questions[i]['multiSelect'] != true;
      final answers = [
        ...chosen.where((value) => value != _ownAnswer),
        if (text.isNotEmpty &&
            (!single || chosen.isEmpty || chosen.contains(_ownAnswer)))
          text,
      ];
      if (answers.isEmpty) {
        setState(
          () =>
              error = words(context, '请回答所有问题', 'Please answer every question'),
        );
        return;
      }
      values[key] = codex ? answers : {'answers': answers};
    }
    submit({'answers': values, if (!codex) 'decision': 'accept'});
  }

  void acceptMcp() {
    final schema = jsonObject(params['requestedSchema']);
    final content = <String, dynamic>{...mcp};
    for (final entry in jsonObject(schema['properties']).entries) {
      final field = jsonObject(entry.value), key = entry.key;
      if (field['enum'] is List || field['type'] == 'boolean') continue;
      final text = inputs[key]?.text ?? '';
      if (text.isEmpty) continue;
      if (field['type'] == 'integer' || field['type'] == 'number') {
        final number = field['type'] == 'integer'
            ? int.tryParse(text)
            : num.tryParse(text);
        if (number == null) {
          setState(
            () => error =
                '${words(context, '请输入有效数字', 'Enter a valid number')}: $key',
          );
          return;
        }
        content[key] = number;
      } else {
        content[key] = text;
      }
    }
    for (final key in schema['required'] as List? ?? []) {
      if (!content.containsKey(key) || content[key] == '') {
        setState(
          () => error =
              '${words(context, '请填写必填项', 'Complete the required field')}: $key',
        );
        return;
      }
    }
    submit({'action': 'accept', 'content': content});
  }

  Color _approvalBorder(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xff665234)
      : const Color(0xffe7d5aa);

  Widget _action(
    String title,
    VoidCallback? onPressed, {
    bool primary = false,
  }) {
    final theme = Theme.of(context);
    final appearance = ChatAppearanceScope.of(context);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );
    final textStyle = TextStyle(
      fontFamily: theme.textTheme.bodyMedium?.fontFamily,
      fontSize: 14,
      letterSpacing: 0,
      height: 17 / 14,
      fontWeight: primary ? FontWeight.w600 : FontWeight.w400,
    );
    if (primary) {
      return FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          shape: shape,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          minimumSize: const Size(0, 41),
          textStyle: textStyle,
          backgroundColor: appearance.actionAccent,
          foregroundColor: appearance.actionInk,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text(title),
      );
    }
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        shape: shape,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        minimumSize: const Size(0, 41),
        textStyle: textStyle,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: theme.brightness == Brightness.dark
            ? const Color(0xffe0be79)
            : const Color(0xff856329),
        side: BorderSide(color: _approvalBorder(context)),
      ),
      child: Text(title),
    );
  }

  Widget button(String zh, String en, Json response, {bool primary = false}) =>
      _action(
        words(context, zh, en),
        disabled ? null : () => submit(response),
        primary: primary,
      );

  Widget _actions(
    List<Widget> children, {
    bool expandFirst = false,
    bool expandLast = false,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      if ((expandFirst || expandLast) &&
          children.isNotEmpty &&
          constraints.maxWidth >= 245 &&
          MediaQuery.textScalerOf(context).scale(14) <= 17) {
        return Row(
          spacing: 8,
          children: [
            if (expandFirst) Expanded(child: children.first),
            ...children
                .skip(expandFirst ? 1 : 0)
                .take(children.length - (expandFirst || expandLast ? 1 : 0)),
            if (expandLast) Expanded(child: children.last),
          ],
        );
      }
      return Wrap(spacing: 8, runSpacing: 8, children: children);
    },
  );

  Widget _planActions(List<Widget> buttons) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 274 ||
          MediaQuery.textScalerOf(context).scale(14) > 21) {
        return _actions(buttons);
      }
      return IntrinsicHeight(
        child: Row(
          spacing: 8,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 45, child: buttons.first),
            Expanded(flex: 55, child: buttons.last),
          ],
        ),
      );
    },
  );

  Widget _copy(String text, {bool muted = false}) => SelectableText(
    text,
    style: TextStyle(
      fontSize: 13,
      height: 1.7,
      color: muted ? Theme.of(context).colorScheme.onSurfaceVariant : null,
    ),
  );

  Widget _code(Object value) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 220),
    child: SingleChildScrollView(
      primary: false,
      child: SelectableText(
        value is String
            ? value
            : const JsonEncoder.withIndent('  ').convert(value),
        style: const TextStyle(
          fontFamily: 'monospace',
          fontSize: 11,
          height: 1.6,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListenableBuilder(
      listenable: widget.model,
      builder: (context, _) => _buildRequest(context),
    );
  }

  Widget _buildRequest(BuildContext context) {
    final computer = jsonObject(params['computerUse']);
    final isInput = questions.isNotEmpty,
        asyncInput = method == 'bridge/requestUserInputAsync';
    final isMcp = method == 'mcpServer/elicitation/request',
        isPlan = method == 'item/plan/requestImplementation';
    final hasFeedback = feedback.text.trim().isNotEmpty;
    final offered = params['availableDecisions'] as List?;
    final receipt = widget.model.approvalReceipt(widget.snapshot, request);
    final title = !codex
        ? request.title
        : switch (method) {
            _ when isPlan => words(context, '计划已就绪', 'Plan ready'),
            _ when computer.isNotEmpty => words(
              context,
              '允许使用电脑应用？',
              'Allow computer app access?',
            ),
            _
                when isInput ||
                    method.toLowerCase().contains('requestuserinput') =>
              words(context, 'Codex 需要你的回复', 'Codex needs your reply'),
            _ when method.contains('commandExecution') => words(
              context,
              '允许运行此命令？',
              'Allow this command?',
            ),
            _ when method.contains('fileChange') => words(
              context,
              '允许修改文件？',
              'Allow file changes?',
            ),
            _ when method.contains('permissions') => words(
              context,
              '允许本轮权限？',
              'Allow permissions for this turn?',
            ),
            _ => words(context, '待确认请求', 'Pending confirmation'),
          };
    final replyButton = _action(
      words(context, '提交回复', 'Submit reply'),
      disabled ? null : answers,
      primary: true,
    );
    final children = <Widget>[
      Text(
        title,
        style: const TextStyle(
          fontSize: 14,
          height: 17 / 14,
          letterSpacing: 0,
          fontWeight: FontWeight.w700,
        ),
      ),
      if (!request.supported)
        Text(
          textValue(params['message']).isNotEmpty
              ? textValue(params['message'])
              : words(
                  context,
                  '请在桌面 App 处理此请求',
                  'Handle this request in the desktop App',
                ),
        ),
      if (request.supported && !isPlan && computer.isEmpty && !asyncInput) ...[
        if (!codex && !isInput && request.detail.trim().isNotEmpty)
          _copy(request.detail),
        if (codex) ...[
          if (textValue(params['reason']).isNotEmpty)
            _copy(textValue(params['reason'])),
          if (params['command'] case final command?) _code(command),
          if (textValue(params['cwd']).isNotEmpty)
            _copy(textValue(params['cwd']), muted: true),
          for (final name in [
            'changes',
            'grantRoot',
            'permissions',
            'networkApprovalContext',
          ])
            if (params[name] case final field?) _code(field),
          if (isMcp && textValue(params['message']).isNotEmpty)
            _copy(textValue(params['message'])),
        ],
      ],
      if (request.supported && raw['decisions'] is List)
        _actions([
          for (final decision in jsonRows(raw['decisions']))
            button(textValue(decision['label']), textValue(decision['label']), {
              'decision': decision['id'],
            }),
        ])
      else if (request.supported && isPlan) ...[
        InkWell(
          onTap: () => setState(() => expandedPlan = !expandedPlan),
          child: Row(
            spacing: 4,
            children: [
              Icon(
                expandedPlan ? Icons.arrow_drop_down : Icons.arrow_right,
                size: 16,
              ),
              Text(
                words(context, '查看计划', 'View plan'),
                style: const TextStyle(fontSize: 13, height: 16 / 13),
              ),
            ],
          ),
        ),
        if (expandedPlan)
          RichMessageText(text: textValue(params['planContent'])),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                words(context, '修改意见（可选）', 'Requested changes (optional)'),
                style: const TextStyle(
                  fontSize: 13,
                  height: 16 / 13,
                  letterSpacing: 0,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: feedback,
                enabled: !disabled,
                onChanged: (_) => setState(() {}),
                minLines: 2,
                maxLines: 8,
                maxLength: 20000,
                style: const TextStyle(
                  fontSize: 16,
                  height: 18 / 16,
                  letterSpacing: 0,
                ),
                decoration: bridgeFieldDecoration(context).copyWith(
                  fillColor: Theme.of(context).scaffoldBackgroundColor,
                  constraints: const BoxConstraints(minHeight: 64),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 9),
          child: _planActions([
            _action(
              words(context, '按照当前规划结果执行', 'Execute the current plan'),
              disabled || hasFeedback
                  ? null
                  : () => submit({'action': 'implement'}),
              primary: !hasFeedback,
            ),
            _action(
              words(context, '按照修改意见继续规划', 'Revise the plan using feedback'),
              disabled || !hasFeedback
                  ? null
                  : () => submit({'action': 'revise', 'text': feedback.text}),
              primary: hasFeedback,
            ),
          ]),
        ),
      ] else if (request.supported && computer.isNotEmpty) ...[
        if (textValue(computer['app']).isNotEmpty)
          _copy(textValue(computer['app'])),
        if (textValue(params['message']).isNotEmpty)
          _copy(textValue(params['message'])),
        _actions([
          if ((computer['persistModes'] as List? ?? []).contains('always'))
            button('始终允许', 'Always allow', {
              'action': 'accept',
              'persist': 'always',
            }),
          button('拒绝', 'Deny', {'action': 'decline'}),
          if ((computer['persistModes'] as List? ?? []).contains('session'))
            button('允许此对话', 'Allow for this chat', {
              'action': 'accept',
              'persist': 'session',
            }, primary: true)
          else
            button('本次允许', 'Allow once', {'action': 'accept'}, primary: true),
        ], expandLast: true),
      ] else if (request.supported && isInput) ...[
        for (var index = 0; index < questions.length; index++) ...[
          question(questions[index], index),
          if (asyncInput)
            _actions([
              button('跳过', 'Skip', {
                'action': 'skip',
                'questionId': questions[index]['id'],
              }),
              if (questions.length == 1) replyButton,
            ], expandLast: questions.length == 1),
        ],
        if (!asyncInput || questions.length > 1)
          _actions([
            replyButton,
            if (!codex && widget.snapshot.session.provider == Provider.claude)
              button('拒绝', 'Deny', {'decision': 'decline'}),
          ], expandFirst: codex),
      ] else if (request.supported && isMcp) ...[
        for (final entry in jsonObject(
          jsonObject(params['requestedSchema'])['properties'],
        ).entries)
          mcpField(entry.key, jsonObject(entry.value)),
        _actions([
          _action(
            words(context, '本次允许', 'Allow once'),
            disabled ? null : acceptMcp,
            primary: true,
          ),
          button('拒绝', 'Deny', {'action': 'decline'}),
          button('取消', 'Cancel', {'action': 'cancel'}),
        ], expandFirst: true),
      ] else if (request.supported)
        _actions(
          [
            for (final decision
                in offered ??
                    (codex
                        ? [
                            'accept',
                            'decline',
                            if (method.contains('commandExecution') ||
                                method.contains('fileChange'))
                              'cancel',
                          ]
                        : ['accept', 'decline']))
              button(
                {
                      'accept': '本次允许',
                      'decline': '拒绝',
                      'cancel': '取消',
                      'acceptForSession': '允许此对话',
                    }[decision] ??
                    textValue(decision),
                {
                      'accept': 'Allow once',
                      'decline': 'Deny',
                      'cancel': 'Cancel',
                      'acceptForSession': 'Allow for this chat',
                    }[decision] ??
                    textValue(decision),
                {'decision': decision},
                primary: decision == 'accept',
              ),
          ],
          expandFirst:
              codex && (offered == null || offered.firstOrNull == 'accept'),
        ),
      if (receipt?.kind == OutcomeKind.accepted)
        _copy(
          words(
            context,
            '已发送，等待桌面确认…',
            'Sent. Waiting for the desktop to confirm…',
          ),
        ),
      if (error != null || receipt?.kind == OutcomeKind.unknown)
        SelectableText(
          businessError(context, error ?? receipt?.message),
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.error,
          ),
        ),
    ];
    if (widget.inline) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      return Padding(
        padding: EdgeInsets.only(
          top: widget.followsContent ? 0 : 22,
          bottom: 22,
        ),
        child: Container(
          key: const Key('approval-surface'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: dark ? const Color(0xff332c20) : const Color(0xfffff7e6),
            border: Border.all(color: _approvalBorder(context)),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: children,
          ),
        ),
      );
    }
    return Scaffold(
      appBar: BridgeNavigationBar(
        title: Text(words(context, '审核请求', 'Review request')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          for (final child in children)
            Padding(padding: const EdgeInsets.only(bottom: 12), child: child),
        ],
      ),
    );
  }

  Widget question(Json q, int i) {
    final key = questionKey(q, i),
        controller = inputs.putIfAbsent(key, () => TextEditingController());
    final selected = selections.putIfAbsent(key, () => {});
    final options = jsonRows(q['options']);
    final dropdown = codex && q['multiSelect'] != true && options.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(
            textValue(q['question'] ?? q['header'] ?? key),
            style: const TextStyle(fontSize: 13, height: 16 / 13),
          ),
          if (dropdown)
            _select<String>(
              key: ValueKey((key, request.fingerprint)),
              value: selected.firstOrNull,
              choices: {
                for (final option in options)
                  textValue(option['label']): [
                    textValue(option['label']),
                    textValue(option['description']),
                  ].where((part) => part.isNotEmpty).join(' — '),
                _ownAnswer: words(context, '自行填写', 'Write your own reply'),
              },
              onChanged: disabled
                  ? null
                  : (value) => setState(() {
                      selected.clear();
                      if (value != null) selected.add(value);
                    }),
            )
          else
            for (final option in options)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(textValue(option['label'])),
                subtitle: Text(textValue(option['description'])),
                value: selected.contains(option['label']),
                onChanged: disabled
                    ? null
                    : (v) => setState(() {
                        if (q['multiSelect'] != true) selected.clear();
                        if (v == true) {
                          selected.add(textValue(option['label']));
                        } else {
                          selected.remove(option['label']);
                        }
                      }),
              ),
          if (!dropdown || selected.contains(_ownAnswer))
            TextField(
              controller: controller,
              enabled: !disabled,
              minLines: q['isSecret'] == true ? 1 : 2,
              maxLines: q['isSecret'] == true ? 1 : 5,
              obscureText: q['isSecret'] == true,
              decoration: bridgeFieldDecoration(context).copyWith(
                hintText: words(context, '输入你的回复', 'Enter your reply'),
              ),
            ),
        ],
      ),
    );
  }

  Widget mcpField(String key, Json field) {
    final title = textValue(field['title'] ?? key);
    final boolean = field['type'] == 'boolean';
    final choices = field['enum'] as List?;
    final names = field['enumNames'] as List? ?? [];
    if (boolean) mcp.putIfAbsent(key, () => false);
    return Padding(
      padding: EdgeInsets.only(
        top: 6,
        bottom:
            jsonObject(jsonObject(params['requestedSchema'])['properties'])
                    .keys
                    .last ==
                key
            ? 6
            : 0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 0,
        children: [
          if (!boolean)
            Text(title, style: const TextStyle(fontSize: 13, height: 16 / 13)),
          if (textValue(field['description']).isNotEmpty) ...[
            _copy(textValue(field['description']), muted: true),
            const SizedBox(height: 21),
          ],
          if (!boolean && textValue(field['description']).isEmpty)
            const SizedBox(height: 8),
          if (boolean)
            SizedBox(
              height: 22,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      style: const TextStyle(fontSize: 13, height: 16 / 13),
                    ),
                  ),
                  BridgeCheckbox(
                    key: ValueKey('mcp-$key'),
                    size: 12,
                    value: mcp[key] == true,
                    activeColor: ChatAppearanceScope.of(context).actionAccent,
                    borderColor: Theme.of(context).colorScheme.onSurfaceVariant,
                    onChanged: disabled
                        ? null
                        : (v) => setState(() => mcp[key] = v),
                  ),
                ],
              ),
            )
          else if (choices != null)
            _select<int>(
              key: ValueKey(('mcp-$key', request.fingerprint)),
              value: mcp.containsKey(key) ? choices.indexOf(mcp[key]) : null,
              choices: {
                for (var i = 0; i < choices.length; i++)
                  i: textValue(i < names.length ? names[i] : choices[i]),
              },
              onChanged: disabled
                  ? null
                  : (i) {
                      if (i != null) setState(() => mcp[key] = choices[i]);
                    },
            )
          else
            TextField(
              key: ValueKey('mcp-$key'),
              controller: inputs.putIfAbsent(
                key,
                () => TextEditingController(),
              ),
              enabled: !disabled,
              keyboardType: ['number', 'integer'].contains(field['type'])
                  ? const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    )
                  : TextInputType.text,
              style: const TextStyle(fontSize: 16, height: 1.25),
              decoration: bridgeFieldDecoration(context).copyWith(
                suffixIcon: ['number', 'integer'].contains(field['type'])
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: _McpNumberStepper(
                          controller: inputs[key]!,
                          integer: field['type'] == 'integer',
                          label: title,
                          enabled: !disabled,
                        ),
                      )
                    : null,
                suffixIconConstraints: const BoxConstraints.tightFor(
                  width: 42,
                  height: 18,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _select<T>({
    required Key key,
    required T? value,
    required Map<T, String> choices,
    required ValueChanged<T?>? onChanged,
  }) {
    final style = Theme.of(context).textTheme.bodySmall!
        .copyWith(fontSize: 13, height: 1, letterSpacing: 0);
    final placeholder = words(context, '请选择…', 'Choose…');
    final measure = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    var width = 0.0;
    for (final label in [placeholder, ...choices.values]) {
      measure.text = TextSpan(text: label, style: style);
      measure.layout();
      if (measure.width > width) width = measure.width;
    }
    measure.dispose();
    return Container(
      width: width + 26,
      height: MediaQuery.textScalerOf(context).scale(13) + 8,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(5),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          key: key,
          value: value,
          isDense: true,
          isExpanded: true,
          icon: const Icon(Icons.unfold_more, size: 12),
          iconSize: 12,
          style: style,
          hint: Text(
            placeholder,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          items: [
            for (final choice in choices.entries)
              DropdownMenuItem(
                value: choice.key,
                child: Text(
                  choice.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}
