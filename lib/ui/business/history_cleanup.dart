import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../design/bridge_picker.dart';
import '../design/selection_controls.dart';
import 'appearance_settings.dart';
import 'common.dart';

Future<bool?> openHistoryCleanup(
  BuildContext context,
  BridgeViewModel model, {
  String? computerId,
  Set<String> initialScopes = const {},
}) => showDialog<bool>(
  context: context,
  barrierColor: const Color(0x660c1626),
  builder: (_) => _HistoryCleanupPicker(
    model: model,
    computerId: computerId,
    initialScopes: initialScopes,
  ),
);

class _HistoryCleanupPicker extends StatefulWidget {
  const _HistoryCleanupPicker({
    required this.model,
    this.computerId,
    required this.initialScopes,
  });
  final BridgeViewModel model;
  final String? computerId;
  final Set<String> initialScopes;
  @override
  State<_HistoryCleanupPicker> createState() => _HistoryCleanupPickerState();
}

class _HistoryCleanupPickerState extends State<_HistoryCleanupPicker> {
  late final generation = widget.model.connectionGeneration;
  late final repository = widget.model.repository as RetainedHistoryRepository;
  late final cleanup = widget.model.repository as HistoryCleanupRepository;
  late final selected = {...widget.initialScopes};
  final days = <String>{};
  List<LocalArchiveAccount> accounts = [];
  final dates = <String, Set<String>>{};
  bool loading = true,
      all = false,
      confirming = false,
      submitting = false,
      invalid = false;
  Object? error;

  bool get current =>
      mounted &&
      !invalid &&
      widget.model.foreground &&
      widget.model.connectionGeneration == generation;

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_changed);
    widget.model.repository.archiveAccessChanges?.addListener(_invalidate);
    _load();
  }

  @override
  void dispose() {
    widget.model.removeListener(_changed);
    widget.model.repository.archiveAccessChanges?.removeListener(_invalidate);
    super.dispose();
  }

  void _changed() {
    if (!widget.model.foreground ||
        widget.model.connectionGeneration != generation) {
      _invalidate(force: true);
    }
  }

  void _invalidate({bool force = false}) {
    if (mounted && (!submitting || force)) {
      setState(() {
        invalid = true;
        accounts = [];
        dates.clear();
      });
    }
  }

  String day(int milliseconds) {
    final value = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
  }

  Future<void> _load() async {
    try {
      final rows = await repository.retainedHistory(includePartial: true);
      if (!current) return;
      final available = rows
          .where(
            (row) =>
                widget.computerId == null ||
                row.computerId == widget.computerId,
          )
          .toList();
      final inventory = await Future.wait(
        available.map((row) => cleanup.retainedQuestionTimes(row)),
      );
      if (!current) return;
      setState(() {
        accounts = available;
        for (var i = 0; i < available.length; i++) {
          dates[available[i].scope] = inventory[i]
              .where((time) => time > 0)
              .map(day)
              .toSet();
        }
      });
    } catch (failure) {
      if (current) setState(() => error = failure);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _submit() async {
    if (!current || submitting || error != null) return;
    if (!confirming) {
      setState(() => confirming = true);
      return;
    }
    final targets = accounts
        .where((row) => selected.contains(row.scope))
        .toList();
    final sorted = days.toList()..sort();
    final ranges = all
        ? [const ArchiveDateRange(start: 0, end: 0x7fffffffffffffff)]
        : [
            for (final value in sorted)
              ArchiveDateRange(
                start: DateTime.parse(value).millisecondsSinceEpoch,
                end: DateTime(
                  DateTime.parse(value).year,
                  DateTime.parse(value).month,
                  DateTime.parse(value).day + 1,
                ).millisecondsSinceEpoch,
              ),
          ];
    setState(() => submitting = true);
    try {
      for (final account in targets) {
        if (!current) return;
        await cleanup.clearRetainedDates(account, ranges);
      }
      if (mounted && current && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (failure) {
      if (current) setState(() => error = failure);
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final availableDays = {
      for (final account in accounts.where(
        (row) => selected.contains(row.scope),
      ))
        ...?dates[account.scope],
    }.toList()..sort((a, b) => b.compareTo(a));
    final selectedDays = days.toList()..sort();
    Widget heading(String label, {bool first = false}) => Padding(
      padding: EdgeInsets.only(top: first ? 6.62 : 18.62, bottom: 18.62),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 14,
          height: 17 / 14,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    Widget choice(String label, bool value, ValueChanged<bool> changed) =>
        InkWell(
          onTap: submitting ? null : () => changed(!value),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3.9, horizontal: 2),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 23),
              child: Row(
                spacing: 2,
                children: [
                  BridgeCheckbox(
                    value: value,
                    size: 12,
                    borderColor: colors.onSurfaceVariant,
                    onChanged: submitting ? null : changed,
                    activeColor: ChatAppearanceScope.of(context).actionAccent,
                  ),
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(fontSize: 13, height: 1.25),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
    return PopScope(
      canPop: true,
      child: BridgePicker(
        title: words(context, '清理本机缓存', 'Clear local cache'),
        scrollWhole: true,
        closeEnabled: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!current)
              Text(
                words(
                  context,
                  '缓存已变更，请重新打开',
                  'Cache changed; reopen this dialog',
                ),
              )
            else if (loading)
              Text(words(context, '正在读取…', 'Loading…'))
            else if (error != null)
              Text(
                businessError(context, error),
                style: TextStyle(color: colors.error),
              )
            else if (accounts.isEmpty)
              Text(
                words(
                  context,
                  '此浏览器暂无已缓存的回合。',
                  'No cached turns in this browser.',
                ),
              )
            else if (confirming) ...[
              Text(
                words(
                  context,
                  '将清除以下网关在此浏览器的缓存。',
                  'Cached content for these gateways will be removed from this browser.',
                ),
                style: const TextStyle(fontSize: 12, height: 1.6),
              ),
              for (final account in accounts.where(
                (row) => selected.contains(row.scope),
              ))
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '${account.name} · ${all ? words(context, '全部日期', 'All dates') : selectedDays.join('、')}',
                    style: const TextStyle(fontSize: 12, height: 1.6),
                  ),
                ),
            ] else ...[
              heading(words(context, '选择网关', 'Choose gateways'), first: true),
              for (final (index, account) in accounts.indexed) ...[
                if (index > 0) const SizedBox(height: 16),
                choice(
                  account.name,
                  selected.contains(account.scope),
                  (checked) => setState(() {
                    if (checked) {
                      selected.add(account.scope);
                    } else {
                      selected.remove(account.scope);
                    }
                    all = false;
                    days.clear();
                  }),
                ),
              ],
              if (selected.isNotEmpty) ...[
                heading(words(context, '按提问日期清理', 'Clear by question date')),
                choice(
                  words(context, '全部日期', 'All dates'),
                  all,
                  (value) => setState(() {
                    all = value;
                    days.clear();
                  }),
                ),
                if (!all)
                  for (final value in availableDays) ...[
                    const SizedBox(height: 16),
                    choice(
                      value,
                      days.contains(value),
                      (checked) => setState(() {
                        if (checked) {
                          days.add(value);
                        } else {
                          days.remove(value);
                        }
                      }),
                    ),
                  ],
              ],
            ],
            if (current && !loading && accounts.isNotEmpty) ...[
              SizedBox(height: confirming ? 12 : 16),
              FilledButton(
                onPressed:
                    submitting ||
                        error != null ||
                        selected.isEmpty ||
                        !all && days.isEmpty
                    ? null
                    : _submit,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(41),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                  backgroundColor: ChatAppearanceScope.of(context).actionAccent,
                  foregroundColor: ChatAppearanceScope.of(context).actionInk,
                  disabledBackgroundColor: Color.lerp(
                    colors.surface,
                    ChatAppearanceScope.of(context).actionAccent,
                    .45,
                  ),
                  disabledForegroundColor: Color.lerp(
                    colors.surface,
                    ChatAppearanceScope.of(context).actionInk,
                    .45,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
                child: Text(
                  submitting
                      ? words(context, '正在清理…', 'Clearing…')
                      : confirming
                      ? words(context, '确认清理', 'Confirm cleanup')
                      : words(context, '下一步', 'Next'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
