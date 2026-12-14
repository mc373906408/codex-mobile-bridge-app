import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';
import 'appearance_settings.dart';
import 'files_panel.dart';
import 'git_panel.dart';
import 'tasks_panel.dart';
import 'terminal_panel.dart';

enum WorkspaceTool {
  files,
  terminal,
  git,
  sideChat,
  subagents;

  String label(BuildContext context) => switch (this) {
    files => words(context, '文件', 'Files'),
    git => 'Git',
    terminal => words(context, '终端', 'Terminal'),
    sideChat => words(context, '侧边聊天', 'Side chat'),
    subagents => words(context, '子智能体', 'Subagents'),
  };

  String description(BuildContext context) => switch (this) {
    files => words(
      context,
      '浏览项目文件、上传与下载',
      'Browse, upload and download project files',
    ),
    git => words(
      context,
      '历史、暂存、提交与分支管理',
      'History, staging, commits and branches',
    ),
    terminal => words(
      context,
      '运行项目命令、构建与查看输出',
      'Run commands, build and view output',
    ),
    sideChat => words(
      context,
      '新建或继续原生侧边聊天',
      'Create or continue a native side chat',
    ),
    subagents => words(
      context,
      '查看派生任务关系与执行记录',
      'View task relationships and execution history',
    ),
  };

  bool available(SessionBusiness scope) {
    if (this == files || this == git) return true;
    final capabilities = scope.capabilities;
    if (this == terminal) return capabilities['terminal'] != false;
    if (scope.session.provider != Provider.codex) {
      return this == subagents && capabilities['tasks'] == true;
    }
    final access = jsonObject(scope.state['access']);
    final canUseSideChat =
        access.isEmpty ||
        (access['readOnly'] != true &&
            (access['canUseSideChat'] ?? (access['source'] == 'desktop')) ==
                true);
    return canUseSideChat &&
        (this != sideChat || capabilities['sideChat'] != false);
  }

  Widget panel(
    SessionBusiness scope, {
    Key? key,
    required bool active,
    void Function(String id, String title, Widget preview)? onPreview,
    void Function(SessionRef target, String title)? onSideChat,
    VoidCallback? onReferenceAdded,
    ValueChanged<String>? onTerminalState,
  }) => switch (this) {
    files => FilesPanel(
      scope: scope,
      onPreview: onPreview,
      onReferenceAdded: onReferenceAdded,
    ),
    git => GitPanel(key: key, scope: scope),
    terminal => TerminalPanel(
      scope: scope,
      active: active,
      onConnectionState: onTerminalState,
    ),
    sideChat => TasksPanel(
      scope: scope,
      kind: WorkspaceTaskKind.sideChats,
      active: active,
      onSideChat: onSideChat,
    ),
    subagents => TasksPanel(
      key: key,
      scope: scope,
      kind: scope.session.provider == Provider.codex
          ? WorkspaceTaskKind.subagents
          : WorkspaceTaskKind.background,
      active: active,
      onReferenceAdded: onReferenceAdded,
    ),
  };
}

Future<WorkspaceTool?> chooseWorkspaceTool(
  BuildContext context,
  SessionBusiness scope, {
  required ChatLayout layout,
}) => showDialog<WorkspaceTool>(
  context: context,
  barrierColor: const Color(0x660C1626),
  builder: (dialog) {
    final theme = Theme.of(dialog), colors = theme.colorScheme;
    final size = MediaQuery.sizeOf(dialog);
    final compact = size.width <= 720;
    return Dialog(
      backgroundColor: theme.scaffoldBackgroundColor,
      insetPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 16),
      constraints: BoxConstraints(
        maxWidth: 480,
        maxHeight: size.height * (compact ? .9 : .85),
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: EdgeInsets.all(compact ? 21 : 23),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    words(dialog, '新标签页', 'New tab'),
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      height: 1.16,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: words(dialog, '关闭', 'Close'),
                  onPressed: () => Navigator.pop(dialog),
                  style: IconButton.styleFrom(
                    fixedSize: const Size(24, 22),
                    minimumSize: Size.zero,
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.close, size: 16),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    for (final tool in layout.toolOrder.map(
                      (id) => id == 'agents'
                          ? WorkspaceTool.subagents
                          : WorkspaceTool.values.byName(id),
                    ))
                      OutlinedButton(
                        key: ValueKey(('new-workspace-tool', tool)),
                        onPressed: tool.available(scope)
                            ? () => Navigator.pop(dialog, tool)
                            : null,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 70),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 12,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          alignment: Alignment.centerLeft,
                          foregroundColor: colors.onSurface,
                          backgroundColor: colors.surfaceContainerLow,
                          disabledBackgroundColor: colors.surfaceContainerLow,
                          side: BorderSide(color: colors.outlineVariant),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 6,
                          children: [
                            Text(
                              tool.label(dialog),
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                              ),
                            ),
                            Text(
                              tool.available(scope)
                                  ? tool.description(dialog)
                                  : words(
                                      dialog,
                                      '当前客户端尚未提供此能力',
                                      'This client does not provide this capability yet',
                                    ),
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.25,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  },
);
