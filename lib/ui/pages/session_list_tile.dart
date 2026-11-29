import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import '../../data/session_activity.dart';
import '../../data/session_time.dart';
import '../../l10n/strings.dart';
import '../session_environment.dart';
import '../business/common.dart';

class SessionListTile extends StatelessWidget {
  const SessionListTile({
    super.key,
    required this.row,
    required this.computerName,
    required this.selected,
    required this.onTap,
    this.onMenu,
    this.read = false,
    this.pinned,
    this.activity,
    this.userInputTime,
  });

  final SessionSummary row;
  final String computerName;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onMenu;
  final bool read;
  final bool? pinned;
  final SessionActivityKind? activity;
  final DateTime? userInputTime;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final metadata = decodeSessionMetadata(row.metadata);
    final access = metadata['access'] is Map
        ? metadata['access'] as Map
        : const {};
    final source = row.session.provider == Provider.codex
        ? switch (access['runtime'] == 'wsl' ? 'wsl' : access['source']) {
            'cli' => 'CLI',
            'ide' => 'VS Code',
            'wsl' => 'WSL',
            'unknown' => Strings(Localizations.localeOf(context)).t('Other'),
            _ => 'APP',
          }
        : switch ((row.session.provider, row.backend, metadata['runtime'])) {
            (Provider.claude, 'cli', 'wsl') => 'CLI · WSL',
            (Provider.claude, 'cli', _) => 'CLI',
            (Provider.claude, 'code', _) => 'Code',
            (Provider.claude, 'cowork', _) => 'Cowork',
            (Provider.antigravity, 'cli', _) => 'CLI',
            (Provider.antigravity, 'ide', _) => 'IDE',
            (Provider.antigravity, 'app', _) => 'APP',
            (Provider.claude || Provider.antigravity, _, _) => words(
              context,
              '其他来源',
              'Other source',
            ),
            _ => 'APP',
          };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 1.5),
      child: Material(
        color: selected ? colors.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          onLongPress: onMenu,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 17),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (activity != null) ...[
                      _activityDot(context),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Text(
                        row.title.isEmpty ? row.session.id : row.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.6,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (source.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Text(
                        source,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.6,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                if (textValue(metadata['sectionName']).isNotEmpty &&
                    row.session.provider != Provider.codex)
                  Text(
                    textValue(metadata['sectionName']),
                    style: TextStyle(
                      fontSize: 10,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                _subtitle(context, metadata),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _activityDot(BuildContext context) {
    final (color, label) = switch (activity!) {
      SessionActivityKind.running => (const Color(0xff16a34a), 'Running'),
      SessionActivityKind.completed => (
        const Color(0xff3b82f6),
        'Completed, unread',
      ),
      SessionActivityKind.failed => (const Color(0xffd97706), 'Failed, unread'),
      SessionActivityKind.interrupted => (
        const Color(0xffd97706),
        'Stopped, unread',
      ),
      SessionActivityKind.awaiting => (
        const Color(0xffd97706),
        'Awaiting your response',
      ),
      SessionActivityKind.unknown => (
        const Color(0xff94a3b8),
        'Task status unavailable',
      ),
    };
    final text = Strings(Localizations.localeOf(context)).t(label);
    return Tooltip(
      message: text,
      child: Semantics(
        label: text,
        child: Container(
          key: ValueKey(('session-activity', row.session)),
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      ),
    );
  }

  Widget _subtitle(BuildContext context, Map<String, dynamic> metadata) {
    final environment = row.session.environment == 'local'
        ? (Localizations.localeOf(context).languageCode == 'zh'
              ? '此电脑'
              : 'This computer')
        : sessionEnvironmentName(
            row.session.environment,
            computerName: computerName,
            label: row.environmentLabel,
          );
    final directory = row.cwd
        .split(RegExp(r'[/\\]'))
        .where((part) => part.isNotEmpty)
        .lastOrNull;
    final named = textValue(metadata['projectName']).trim();
    final project = named.isNotEmpty ? named : directory;
    final locationText = row.session.provider == Provider.codex
        ? [
            if (metadata['orphanedSideChat'] == true)
              words(
                context,
                '侧边聊天（主聊天不可用）',
                'Side chat (main chat unavailable)',
              ),
            ?project,
            environment,
          ].join(' · ')
        : [
            if (metadata['runtime'] == 'wsl') environment,
            row.cwd,
          ].where((part) => part.isNotEmpty).join(' · ');
    const style = TextStyle(fontSize: 11);
    final location = Text(
      locationText,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    final time = userInputTime;
    if (time == null) {
      return Padding(padding: const EdgeInsets.only(top: 5), child: location);
    }
    final local = time.toLocal();
    final localizations = MaterialLocalizations.of(context);
    final prefix = words(context, '最后一次输入', 'Last user input');
    final timestamp = Tooltip(
      message:
          '$prefix: ${localizations.formatCompactDate(local)} ${chatClock(local)}',
      child: Text(
        chatListTime(local),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (MediaQuery.textScalerOf(context).scale(11) >= 17) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [location, timestamp],
            );
          }
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: location),
              const SizedBox(width: 10),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .62,
                ),
                child: timestamp,
              ),
            ],
          );
        },
      ),
    );
  }
}
