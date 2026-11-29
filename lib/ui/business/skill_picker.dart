import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import 'common.dart';

Future<void> skillPickerDialog(BuildContext context, SessionBusiness scope) =>
    showDialog<void>(
      context: context,
      barrierColor: const Color(0x66111827),
      builder: (_) => SkillPickerDialog(scope: scope),
    );

class SkillPickerDialog extends StatefulWidget {
  const SkillPickerDialog({super.key, required this.scope});
  final SessionBusiness scope;

  @override
  State<SkillPickerDialog> createState() => _SkillPickerState();
}

class _SkillPickerState extends State<SkillPickerDialog> {
  final searchController = TextEditingController();
  final listController = ScrollController();
  List<Json> rows = [];
  List<String> notices = [];
  String query = '', cacheState = '';
  int total = 0, loaded = 0, revision = 0;
  bool loading = true;
  Timer? searchTimer;
  Object? error;
  SessionBusiness get scope => widget.scope;
  bool get current =>
      scope.current &&
      scope.model.selected == scope.session &&
      scope.model.snapshot?.accountIdentity == scope.snapshot.accountIdentity;

  @override
  void initState() {
    super.initState();
    listController.addListener(_loadNearEnd);
    load();
  }

  @override
  void dispose() {
    revision++;
    searchTimer?.cancel();
    searchController.dispose();
    listController.dispose();
    super.dispose();
  }

  void search(String value) {
    searchTimer?.cancel();
    revision++;
    setState(() {
      query = value;
      rows = [];
      notices = [];
      cacheState = '';
      loaded = total = 0;
      error = null;
      loading = true;
    });
    searchTimer = Timer(const Duration(milliseconds: 200), load);
  }

  Future<void> load({bool more = false, bool refresh = false}) async {
    searchTimer?.cancel();
    if (!current) return;
    final request = ++revision, offset = more ? loaded : 0;
    final searchQuery = query;
    setState(() => loading = true);
    try {
      final data = await scope.read(SessionResource.catalog, {
        'kind': 'skills',
        'q': searchQuery,
        'offset': offset,
        'limit': 200,
        'refresh': refresh,
      });
      if (!mounted || request != revision || !current) return;
      final offered = jsonRows(data['skills']);
      final visible = offered.where(
        (row) =>
            scope.session.provider == Provider.codex ||
            searchQuery.isEmpty ||
            '${row['name']} ${row['displayName']} ${row['description']}'
                .toLowerCase()
                .contains(searchQuery.toLowerCase()),
      );
      setState(() {
        rows = [if (more) ...rows, ...visible];
        loaded = offset + offered.length;
        total = offered.isEmpty
            ? loaded
            : (data['total'] as num?)?.toInt() ?? loaded;
        cacheState = textValue(jsonObject(data['cache'])['state']);
        notices = [
          ...(data['errors'] as List? ?? []).whereType<String>(),
          if (data['refreshError'] is String) data['refreshError'] as String,
        ].where((value) => value.isNotEmpty).toList();
        error = null;
      });
    } catch (failure) {
      if (mounted && request == revision) setState(() => error = failure);
    } finally {
      if (mounted && request == revision) setState(() => loading = false);
    }
  }

  void select(String id, bool checked) {
    final model = scope.model;
    if (!current || !model.draftEditable || model.busy) return;
    final selected = (model.draftOptions['skills'] as List? ?? [])
        .whereType<String>()
        .toSet();
    if (checked && selected.length >= 8 && !selected.contains(id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            words(context, '最多选择 8 个 Skill', 'Select up to 8 Skills'),
          ),
        ),
      );
      return;
    }
    checked ? selected.add(id) : selected.remove(id);
    model.setDraftOption('skills', selected.toList());
  }

  void _loadNearEnd() {
    if (!loading &&
        current &&
        error == null &&
        loaded < total &&
        listController.hasClients &&
        listController.position.extentAfter < 240) {
      unawaited(load(more: true));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scope.model,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final selected = (scope.model.draftOptions['skills'] as List? ?? [])
          .whereType<String>()
          .toSet();
      final enabled = current && scope.model.draftEditable && !scope.model.busy;
      final view = MediaQuery.of(context);
      final height = math.max(
        0.0,
        (view.size.height - view.viewInsets.bottom) * .48,
      );
      final caption = TextStyle(
        fontSize: 12,
        height: 1.6,
        color: colors.onSurfaceVariant,
      );
      return BridgePicker(
        key: const Key('skill-picker-dialog'),
        title: words(context, '选择 Skill', 'Choose Skills'),
        closeKey: const Key('close-skills'),
        closeTooltip: words(context, '关闭 Skill 选择', 'Close Skill picker'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              words(
                context,
                '选择后随下一条消息一起发送，最多 8 个。',
                'Selected Skills are sent with your next message. Choose up to 8.',
              ),
              style: caption,
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('skill-search'),
              controller: searchController,
              enabled: current,
              textInputAction: TextInputAction.search,
              style: const TextStyle(fontSize: 16, height: 1.2),
              decoration:
                  bridgeFieldDecoration(
                    context,
                    hint: words(
                      context,
                      '搜索已安装 Skill',
                      'Search installed Skills',
                    ),
                  ).copyWith(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 13,
                    ),
                    constraints: const BoxConstraints(minHeight: 46),
                  ),
              onChanged: search,
              onSubmitted: (_) => load(),
            ),
            const SizedBox(height: 12),
            if (rows.isEmpty)
              Text(
                loading
                    ? words(
                        context,
                        '正在读取已安装 Skill…',
                        'Loading installed Skills…',
                      )
                    : error != null
                    ? words(
                        context,
                        'Skill 加载失败，请点击刷新重试',
                        'Could not load Skills. Click Refresh to retry.',
                      )
                    : words(context, '没有匹配的 Skill', 'No matching Skills'),
                style: caption,
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height),
                child: ListView.separated(
                  key: const Key('skill-list'),
                  controller: listController,
                  primary: false,
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final row = rows[index], id = textValue(rows[index]['id']);
                    final chosen = selected.contains(id);
                    final allowed =
                        enabled && id.isNotEmpty && row['selectable'] != false;
                    final description = textValue(row['description']);
                    return Material(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(9),
                      clipBehavior: Clip.antiAlias,
                      child: MergeSemantics(
                        child: InkWell(
                          key: ValueKey('skill-$id'),
                          onTap: allowed ? () => select(id, !chosen) : null,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 12,
                              children: [
                                SizedBox.square(
                                  dimension: 13,
                                  child: Transform.scale(
                                    scale: .73,
                                    child: Checkbox(
                                      value: chosen,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      onChanged: allowed
                                          ? (value) => select(id, value == true)
                                          : null,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        textValue(
                                          row['displayName'] ??
                                              row['name'] ??
                                              id,
                                        ),
                                        style: const TextStyle(
                                          fontSize: 13,
                                          height: 1.25,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (description.isNotEmpty) ...[
                                        const SizedBox(height: 5),
                                        Text(
                                          description,
                                          style: caption.copyWith(
                                            fontSize: 11,
                                            height: 1.5,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            if (cacheState == 'stale' || cacheState == 'legacy')
              Text(
                cacheState == 'legacy'
                    ? words(
                        context,
                        '正在显示旧版缓存 Skill，后台会自动刷新。',
                        'Showing older cached skills. They will refresh in the background.',
                      )
                    : words(
                        context,
                        '正在显示缓存 Skill，后台会自动刷新。',
                        'Showing cached skills. They will refresh in the background.',
                      ),
                style: caption,
              ),
            if (error != null || notices.isNotEmpty || !current)
              Text(
                !current
                    ? words(
                        context,
                        '聊天已切换，请重新打开 Skill 选择。',
                        'Chat changed. Reopen the Skill picker.',
                      )
                    : [
                        if (error != null) businessError(context, error),
                        ...notices,
                      ].join('\n'),
                style: caption.copyWith(color: colors.error),
              ),
            const SizedBox(height: 27),
            Row(
              spacing: 10,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 120),
                  child: TextButton(
                    key: const Key('refresh-skills'),
                    onPressed: loading || !current
                        ? null
                        : () => load(refresh: true),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 41),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      foregroundColor: colors.primary,
                      textStyle: TextStyle(
                        fontFamily: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.fontFamily,
                        fontSize: 12,
                      ),
                    ),
                    child: Text(
                      words(context, '刷新列表', 'Refresh list'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                Expanded(
                  child: FilledButton(
                    key: const Key('done-skills'),
                    onPressed: () => Navigator.pop(context),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 41),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      textStyle: TextStyle(
                        fontFamily: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.fontFamily,
                        fontSize: 14,
                        height: 17 / 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    child: Text(words(context, '完成', 'Done')),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
