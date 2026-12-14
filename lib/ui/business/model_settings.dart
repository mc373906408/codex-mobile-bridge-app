import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../../data/chat_quota.dart';
import 'chat_quota.dart';
import 'common.dart';
import 'appearance_settings.dart';
import '../design/bridge_picker.dart';
import '../design/selection_controls.dart';
import 'offline_inspection.dart';
import 'model_choices.dart';

Future<void> scopedModelDialog(BuildContext context, SessionBusiness scope) =>
    inspectingOffline(scope)
    ? openOfflineInspection(context, scope, models: true)
    : showDialog<void>(
        context: context,
        barrierColor: const Color(0x66111827),
        builder: (_) => ListenableBuilder(
          listenable: scope.model,
          builder: (_, _) => _ModelSettings(scope: scope),
        ),
      );

class _ModelSettings extends StatefulWidget {
  const _ModelSettings({required this.scope});
  final SessionBusiness scope;
  @override
  State<_ModelSettings> createState() => _ModelSettingsState();
}

class _ModelSettingsState extends State<_ModelSettings> {
  final customModel = TextEditingController(),
      customEffort = TextEditingController();
  Json catalog = {};
  String model = '', effort = '';
  bool loading = true, saving = false, fast = false, fastEdited = false;
  Object? error;
  int revision = 0;
  bool selectionEdited = false;
  SessionBusiness get scope => widget.scope;
  bool get codex => scope.session.provider == Provider.codex;
  bool get available =>
      !scope.localOnly &&
      scope.current &&
      scope.model.fresh &&
      scope.model.selected == scope.session &&
      scope.model.snapshot?.connected == true &&
      scope.model.snapshot?.accountIdentity == scope.snapshot.accountIdentity &&
      scope.model.snapshot?.capabilities.models == true;
  List<Json> get models => jsonRows(catalog['models']);
  Json get selected =>
      models
          .where(
            (r) =>
                r['id'] ==
                (model == '__custom__' ? customModel.text.trim() : model),
          )
          .firstOrNull ??
      {};
  Json get caps => {
    ...jsonObject(catalog['capabilities']),
    ...scope.capabilities,
  };
  bool get manualModels => codex || caps['manualModels'] == true;
  List<String> get catalogEfforts => modelEfforts(selected).keys.toList();
  bool get staleModel =>
      model.isNotEmpty &&
      (model == '__custom__' ? !manualModels : selected.isEmpty);
  bool get staleEffort =>
      effort.isNotEmpty &&
      (effort == '__custom__'
          ? caps['manualEffort'] != true
          : !efforts.contains(effort));
  List<String> get efforts {
    if (caps['effort'] == false || model.isEmpty) return const [];
    final offered = catalogEfforts;
    return offered.isNotEmpty || !codex
        ? offered
        : const [
            '',
            'none',
            'minimal',
            'low',
            'medium',
            'high',
            'xhigh',
            'max',
            'ultra',
          ];
  }

  bool get fastAvailable =>
      jsonObject(catalog['fastMode'])['allowed'] == true &&
      scope.state['provider'] ==
          (jsonObject(catalog['fastMode'])['provider'] ?? 'openai') &&
      selected['fastTier'] != null;
  @override
  void initState() {
    super.initState();
    final cached = scope.localOnly
        ? null
        : scope.model.cachedModelCatalog(scope.snapshot);
    if (cached != null) useCatalog(cached);
    final updated = jsonObject(cached?['cache'])['updatedAt'];
    final stale =
        updated is! num ||
        updated <= 0 ||
        DateTime.now().millisecondsSinceEpoch / 1000 - updated >= 60;
    load(refresh: scope.session.provider == Provider.antigravity && stale);
  }

  @override
  void dispose() {
    revision++;
    customModel.dispose();
    customEffort.dispose();
    super.dispose();
  }

  void selectModel(String value, {String? initialEffort}) {
    model = value;
    final options = efforts;
    final preferred = initialEffort ?? textValue(selected['defaultEffort']);
    final defaultEffort = textValue(selected['defaultEffort']);
    effort = options.contains(preferred)
        ? preferred
        : options.contains(defaultEffort)
        ? defaultEffort
        : options.firstOrNull ?? '';
    if (preferred.isNotEmpty &&
        !options.contains(preferred) &&
        caps['manualEffort'] == true) {
      effort = '__custom__';
      customEffort.text = preferred;
    }
    final tier = scope.state.containsKey('serviceTier')
        ? scope.state['serviceTier']
        : catalog.containsKey('currentServiceTier')
        ? catalog['currentServiceTier']
        : jsonObject(catalog['fastMode'])['defaultServiceTier'] ??
              selected['defaultServiceTier'];
    fast =
        tier != null &&
        ['fast', 'priority', selected['fastTier']].contains(tier);
    fastEdited = false;
  }

  Future<void> load({bool refresh = false}) async {
    final request = ++revision;
    setState(() => loading = true);
    try {
      final result = scope.localOnly
          ? await scope.read(SessionResource.catalog)
          : await scope.model.loadModelCatalog(
              scope.snapshot,
              refresh: refresh,
            );
      if (!mounted || revision != request) return;
      setState(() {
        useCatalog(result, preserve: refresh || selectionEdited);
        error = null;
      });
    } catch (e) {
      if (mounted && revision == request) setState(() => error = e);
    } finally {
      if (mounted && revision == request) setState(() => loading = false);
    }
  }

  void useCatalog(Json result, {bool preserve = false}) {
    catalog = result;
    if (preserve && selectionEdited && model.isNotEmpty) {
      loading = false;
      return;
    }
    final current = scope.snapshot.model.isNotEmpty
        ? scope.snapshot.model
        : textValue(result['currentModel']);
    final choice = models.any((row) => row['id'] == current)
        ? current
        : manualModels && (result['modelSource'] != 'api' || models.isEmpty)
        ? '__custom__'
        : '';
    customModel.text = current;
    selectModel(
      choice,
      initialEffort: scope.snapshot.effort.isNotEmpty
          ? scope.snapshot.effort
          : textValue(result['currentEffort']),
    );
    loading = false;
  }

  Future<void> save() async {
    final chosen = model == '__custom__' ? customModel.text.trim() : model;
    final reasoning = effort == '__custom__'
        ? customEffort.text.trim()
        : effort;
    if (!available ||
        saving ||
        staleModel ||
        staleEffort ||
        chosen.isEmpty ||
        (effort == '__custom__' && reasoning.isEmpty)) {
      return;
    }
    setState(() => saving = true);
    try {
      final identity = jsonObject(catalog['cache'])['identity'];
      await scope.write(SessionCommand.settings, {
        'model': chosen,
        if (reasoning.isNotEmpty) 'effort': reasoning,
        if (scope.session.provider != Provider.codex &&
            identity is String &&
            identity.isNotEmpty)
          'modelCatalogIdentity': identity,
        if (!codex && model == '__custom__') 'manualModel': true,
        if (!codex && effort == '__custom__') 'manualEffort': true,
        if (fastAvailable && fastEdited) 'fastMode': fast,
      });
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final height = size.height - MediaQuery.viewInsetsOf(context).bottom;
    final compact = height <= 700;
    final spacing = compact ? 14.0 : 18.0;
    final updated = jsonObject(catalog['cache'])['updatedAt'];
    final date = updated is num && updated > 0
        ? DateTime.fromMillisecondsSinceEpoch((updated * 1000).round())
        : null;
    final localizations = MaterialLocalizations.of(context);
    final enabled = !saving && available;
    final quota = scope.localOnly
        ? null
        : scope.model.chatQuota(scope.snapshot);
    Widget field(String zh, String en, Widget child) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          words(context, zh, en),
          style: TextStyle(
            fontSize: 12,
            height: 15 / 12,
            fontWeight: FontWeight.w600,
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 9),
        child,
      ],
    );
    final refresh = words(context, '刷新', 'Refresh');
    final refreshAction = enabled && !loading
        ? () => load(refresh: true)
        : null;
    final notice = textValue(catalog['notice']);
    final choices = ModelChoices(context, models);
    final labels = modelEfforts(selected);
    final unavailable =
        staleModel ||
        staleEffort ||
        model.isEmpty && catalog['modelSource'] == 'api' && models.isNotEmpty;
    final saveEnabled =
        enabled &&
        !loading &&
        !unavailable &&
        catalog.isNotEmpty &&
        error == null &&
        model.isNotEmpty &&
        (model != '__custom__' || customModel.text.trim().isNotEmpty) &&
        (effort != '__custom__' || customEffort.text.trim().isNotEmpty);
    return PopScope(
      canPop: true,
      child: BridgePicker(
        key: const Key('model-settings-dialog'),
        title: words(context, '模型设置', 'Model settings'),
        closeEnabled: true,
        width: 460,
        headerSpacing: compact ? 12 : 20,
        headerActions: [
          if (size.width > 350)
            OutlinedButton.icon(
              key: const Key('refresh-models'),
              onPressed: refreshAction,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(34, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                shape: const StadiumBorder(),
                textStyle: TextStyle(
                  fontFamily: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.fontFamily,
                  fontSize: 11,
                ),
              ),
              icon: const Icon(Icons.refresh, size: 15),
              label: Text(refresh),
            )
          else
            IconButton(
              key: const Key('refresh-models'),
              onPressed: refreshAction,
              tooltip: refresh,
              style: IconButton.styleFrom(
                minimumSize: const Size(34, 32),
                maximumSize: const Size(34, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.refresh, size: 18),
            ),
        ],
        child: Column(
          spacing: spacing,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (date != null && codex)
              Text(
                '${words(context, '更新于：', 'Updated at: ')}${localizations.formatCompactDate(date)} ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(date))}',
                style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
              ),
            field(
              '模型',
              'Model',
              models.isEmpty && (loading || !manualModels || catalog.isEmpty)
                  ? Text(
                      words(
                        context,
                        loading ? '读取模型列表…' : '暂未提供可用模型',
                        loading ? 'Loading models…' : 'No models available',
                      ),
                    )
                  : BridgeOptionList(
                      headings: choices.headings,
                      options: {
                        ...choices.options,
                        if (manualModels)
                          '__custom__': words(
                            context,
                            '自定义模型…',
                            'Custom model…',
                          ),
                      },
                      value: model,
                      height: math.min(
                        compact ? 173.0 : 218.0,
                        height * (compact ? .24 : .34),
                      ),
                      trailing: (id) {
                        final row = models
                            .where((option) => option['id'] == id)
                            .firstOrNull;
                        final windows = QuotaWindow.read(row?['quotaWindows']);
                        final routed =
                            codex &&
                            id.contains('/') &&
                            models.any(
                              (item) => item['id'] == id.split('/').last,
                            );
                        final badge = routed
                            ? words(context, '聚合', 'Routed')
                            : textValue(row?['quotaTag']);
                        return windows.isNotEmpty
                            ? QuotaBadges(windows, stale: quota?.stale == true)
                            : badge.isNotEmpty
                            ? Text(
                                badge,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 10),
                              )
                            : null;
                      },
                      onChanged: enabled
                          ? (value) => setState(() {
                              selectionEdited = true;
                              selectModel(
                                value,
                                initialEffort: codex
                                    ? scope.snapshot.effort
                                    : null,
                              );
                            })
                          : null,
                    ),
            ),
            if (model == '__custom__')
              field(
                '自定义模型 ID',
                'Custom model ID',
                TextField(
                  controller: customModel,
                  enabled: enabled,
                  maxLength: codex ? 200 : 300,
                  onChanged: (_) => setState(() {
                    selectionEdited = true;
                    if (codex) {
                      selectModel(model, initialEffort: scope.snapshot.effort);
                    }
                  }),
                  decoration: bridgeFieldDecoration(
                    context,
                    hint: words(
                      context,
                      '输入当前 API 服务支持的模型 ID',
                      'Enter a model ID supported by your API service',
                    ),
                  ),
                ),
              ),
            if (efforts.isNotEmpty || caps['manualEffort'] == true)
              field(
                '思考强度',
                'Reasoning effort',
                BridgeChoiceGrid(
                  options: {
                    for (final value in efforts)
                      value: value.isEmpty
                          ? words(context, '沿用原生默认', 'Use the native default')
                          : effortLabel(context, labels, value),
                    if (caps['manualEffort'] == true)
                      '__custom__': words(context, '自定义', 'Custom'),
                  },
                  value: effort,
                  onChanged: enabled
                      ? (value) => setState(() {
                          selectionEdited = true;
                          effort = value;
                        })
                      : null,
                ),
              ),
            if (effort == '__custom__')
              TextField(
                controller: customEffort,
                enabled: enabled,
                maxLength: 64,
                onChanged: (_) => setState(() => selectionEdited = true),
                decoration: InputDecoration(
                  labelText: words(context, '思考强度', 'Reasoning effort'),
                ),
              ),
            if (fastAvailable)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 13, 2, 0),
                    child: InkWell(
                      onTap: enabled
                          ? () => setState(() {
                              fast = !fast;
                              fastEdited = true;
                            })
                          : null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 34),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                words(context, 'Fast 模式', 'Fast mode'),
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            BridgeSwitch(
                              value: fast,
                              activeColor: ChatAppearanceScope.of(context)
                                  .actionAccent,
                              onChanged: enabled
                                  ? (value) => setState(() {
                                      fast = value;
                                      fastEdited = true;
                                    })
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            if (quota?.visible == true)
              QuotaSummary(value: quota!, models: models)
            else if (notice.isNotEmpty)
              Text(
                notice,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            if (date != null && !codex)
              Text(
                '${words(context, '更新于：', 'Updated at: ')}${localizations.formatCompactDate(date)} ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(date))}',
                style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
              ),
            if (unavailable || error != null)
              Text(
                error != null
                    ? businessError(context, error)
                    : staleEffort && !staleModel
                    ? words(
                        context,
                        '所选思考强度已不可用，请重新选择模型或思考强度。',
                        'The selected effort is unavailable. Choose a model or effort again.',
                      )
                    : words(
                        context,
                        '当前聊天模型不在上游列表中，请选择可用模型后应用。',
                        'The current chat model is not in the upstream list. Choose an available model and apply it.',
                      ),
                style: TextStyle(fontSize: 12, color: colors.error),
              ),
            if (codex && !unavailable && error == null)
              const SizedBox(height: 16),
            if (!codex)
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(words(context, '取消', 'Cancel')),
                  ),
                  _applyButton(context, saveEnabled),
                ],
              )
            else
              _applyButton(context, saveEnabled),
          ],
        ),
      ),
    );
  }

  Widget _applyButton(BuildContext context, bool enabled) => FilledButton(
    key: const Key('apply-model'),
    onPressed: enabled ? save : null,
    style: FilledButton.styleFrom(
      minimumSize: const Size(0, 44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      textStyle: TextStyle(
        fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
        fontSize: 14,
        height: 20 / 14,
        fontWeight: FontWeight.w600,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
    ),
    child: saving
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(words(context, '应用到此聊天', 'Apply to this chat')),
  );
}
