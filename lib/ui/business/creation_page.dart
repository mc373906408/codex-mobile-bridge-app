import '../design/bridge_theme.dart';

import 'package:flutter/material.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';
import 'model_choices.dart';
import '../design/selection_controls.dart';
import '../design/bridge_picker.dart';
import '../provider_name.dart';

Future<void> openCreationDialog(
  BuildContext context,
  BridgeViewModel model,
) async {
  if (model.computer == null || !model.authenticated) return;
  final scope = GatewayBusiness(model);
  try {
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x660c1626),
      builder: (_) => CreationDialog(scope: scope),
    );
  } finally {
    scope.dispose();
  }
}

class CreationDialog extends StatefulWidget {
  const CreationDialog({super.key, required this.scope});
  final GatewayBusiness scope;
  @override
  State<CreationDialog> createState() => _CreationState();
}

class _CreationState extends State<CreationDialog> {
  final title = TextEditingController(),
      message = TextEditingController(),
      manualModel = TextEditingController(),
      manualEffort = TextEditingController();
  Json? projects, catalog;
  String projectKey = '', environment = '', modelId = '', effort = '';
  Object? error;
  bool loading = true, saving = false, showLocation = false;
  int revision = 0;
  GatewayBusiness get scope => widget.scope;
  bool get codex => scope.provider == Provider.codex;
  Json get project =>
      jsonRows(projects?['projects'])
          .where((r) => r['key'] == projectKey)
          .firstOrNull ??
      {};
  Json get env =>
      jsonRows(projects?['environments'])
          .where((r) => r['key'] == environment)
          .firstOrNull ??
      {};
  Json get selectedModel =>
      jsonRows(catalog?['models'])
          .where((r) => r['id'] == modelId)
          .firstOrNull ??
      {};
  Json get caps => jsonObject(catalog?['capabilities']);
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    for (final c in [title, message, manualModel, manualEffort]) {
      c.dispose();
    }
    revision++;
    super.dispose();
  }

  Future<void> load() async {
    try {
      final data = await scope.read(GatewayResource.projects);
      if (!mounted) return;
      setState(() {
        projects = data;
        environment =
            jsonRows(data['environments']).firstOrNull?['key']?.toString() ??
            '';
        projectKey =
            jsonRows(data['projects']).firstOrNull?['key']?.toString() ?? '';
        if (project.isNotEmpty) environment = textValue(project['environment']);
        loading = false;
      });
      await loadModels();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e;
          loading = false;
        });
      }
    }
  }

  Future<void> loadModels({bool refresh = false}) async {
    final rev = ++revision;
    final previousModel = modelId, previousEffort = effort;
    final previousIdentity = jsonObject(catalog?['cache'])['identity'];
    if (projects?['createModels'] != true || projectKey.isEmpty) {
      setState(() => catalog = null);
      return;
    }
    setState(() {
      loading = true;
      catalog = null;
      modelId = '';
      effort = '';
      error = null;
    });
    try {
      final data = await scope.read(GatewayResource.creationModels, {
        if (codex) ...{
          'project': projectKey,
          'kind': textValue(project['type'] ?? env['type'] ?? 'desktop'),
        } else ...{
          'projectKey': projectKey,
          'environment': environment,
        },
        if (refresh) 'refresh': true,
      });
      if (!mounted || rev != revision) return;
      final models = jsonRows(data['models']);
      setState(() {
        catalog = data;
        if (refresh &&
            previousModel.isNotEmpty &&
            previousIdentity != null &&
            previousIdentity == jsonObject(data['cache'])['identity']) {
          modelId = previousModel;
          effort = previousEffort;
          return;
        }
        modelId = textValue(
          data['currentModel'] ??
              models.where((r) => r['isDefault'] == true).firstOrNull?['id'],
        );
        if (modelId.isNotEmpty &&
            !models.any((r) => r['id'] == modelId) &&
            caps['manualModels'] == true) {
          manualModel.text = modelId;
          modelId = '__manual__';
        }
        effort = textValue(
          data['currentEffort'] ?? selectedModel['defaultEffort'],
        );
      });
    } catch (e) {
      if (mounted && rev == revision) setState(() => error = e);
    } finally {
      if (mounted && rev == revision) setState(() => loading = false);
    }
  }

  Future<void> browse() async {
    if (env.isEmpty) return;
    final path = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => ProjectDirectoryPage(
          scope: scope,
          environment: env,
          initialPath: textValue(project['cwd']),
        ),
      ),
    );
    if (!mounted) return;
    if (path == null) {
      await refreshProjectOperations();
      return;
    }
    try {
      final result = await scope.write(GatewayCommand.registerProject, {
        'path': path,
        'createDirectory': false,
        if (codex) ...{
          'host': env['host'],
          'kind': env['type'] ?? 'desktop',
        } else ...{
          'environment': environment,
        },
      });
      final row = jsonObject(result['project']);
      final value = await scope.read(GatewayResource.projects);
      if (!mounted) return;
      setState(() {
        projects = value;
        projectKey = textValue(row['key']);
      });
      await loadModels();
    } catch (e) {
      if (mounted) setState(() => error = e);
      await refreshProjectOperations();
    }
  }

  Future<void> refreshProjectOperations() async {
    if (!mounted || projects == null) return;
    try {
      final current = await scope.read(GatewayResource.projects);
      if (mounted) {
        setState(
          () => projects!['pendingProjectOperations'] =
              current['pendingProjectOperations'],
        );
      }
    } catch (e) {
      if (mounted && error == null) setState(() => error = e);
    }
  }

  Future<void> reviewProjectOperation(Json operation) async {
    final confirmed = await confirmAction(
      context,
      projectReviewLabel(operation),
      words(
        context,
        '请先在电脑端核对这次项目操作的结果，再标记为已核对。',
        'Check the outcome of this project operation on the computer before marking it reviewed.',
      ),
      confirm: words(context, '标记为已核对', 'Mark reviewed'),
    );
    if (!confirmed || !mounted || saving) return;
    final id = textValue(operation['id']);
    setState(() => saving = true);
    try {
      await scope.markProjectOperationReviewed(
        id,
        textValue(operation['identity']),
      );
      if (mounted) {
        setState(() {
          projects!['pendingProjectOperations'] = jsonRows(
            projects!['pendingProjectOperations'],
          ).where((pending) => pending['id'] != id).toList();
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  String projectReviewLabel(Json operation) => switch (operation['action']) {
    'gateway/BrowseProjects' => words(
      context,
      '核对目录操作',
      'Review directory operation',
    ),
    'gateway/RegisterProject' => words(
      context,
      '核对项目登记',
      'Review project registration',
    ),
    _ => words(context, '核对工作区授权', 'Review workspace trust'),
  };

  Future<void> create() async {
    if (saving || loading || project.isEmpty) {
      return;
    }
    final requiresMessage =
        projects?['createRequiresMessage'] == true ||
        project['createRequiresMessage'] == true ||
        env['createRequiresMessage'] == true;
    if (requiresMessage && message.text.trim().isEmpty) {
      setState(
        () => error = words(context, '请填写首条消息', 'Enter an opening message'),
      );
      return;
    }
    final options = <String, Object?>{
      'managementIdentity': scope.identity,
      if (codex)
        'kind': textValue(project['type'] ?? env['type'] ?? 'desktop')
      else if (environment.isNotEmpty)
        'environment': environment,
    };
    if (projects?['createModels'] == true) {
      final id = modelId == '__manual__' ? manualModel.text.trim() : modelId;
      final chosenEffort = effort == '__manual__'
          ? manualEffort.text.trim()
          : effort;
      final offered = modelEfforts(selectedModel);
      if (id.isEmpty ||
          jsonObject(catalog?['cache'])['identity'] == null ||
          (modelId == '__manual__'
              ? caps['manualModels'] != true
              : selectedModel.isEmpty) ||
          (effort == '__manual__'
              ? caps['manualEffort'] != true || chosenEffort.isEmpty
              : (offered.isNotEmpty || effort.isNotEmpty) &&
                    !offered.containsKey(effort))) {
        setState(
          () => error = words(
            context,
            '请选择有效的模型与思考强度',
            'Select a valid model and reasoning effort',
          ),
        );
        return;
      }
      options.addAll({
        'model': id,
        'modelCatalogIdentity': jsonObject(catalog?['cache'])['identity'],
        if (modelId == '__manual__') 'manualModel': true,
        if (chosenEffort.isNotEmpty) 'effort': chosenEffort,
        if (effort == '__manual__') 'manualEffort': true,
      });
    }
    setState(() => saving = true);
    try {
      if (codex &&
              options['kind'] == 'desktop' &&
              project['independent'] != true ||
          !codex && env['surface'] == 'desktop') {
        final trust = await scope.write(GatewayCommand.trustProject, {
          codex ? 'key' : 'projectKey': projectKey,
          'confirmed': false,
        });
        if (trust['required'] == true || !codex && trust['trusted'] != true) {
          if (!mounted) return;
          if (!await confirmAction(
            context,
            words(context, '信任此工作区？', 'Trust this workspace?'),
            words(
              context,
              '原客户端会读取此目录的配置并可能运行其配置命令。仅信任来源已知的目录。',
              'The client reads this directory’s configuration and may run configured commands. Trust only directories from a known source.',
            ),
          )) {
            return;
          }
          await scope.write(GatewayCommand.trustProject, {
            codex ? 'key' : 'projectKey': projectKey,
            'confirmed': true,
            if (trust['confirmation'] != null)
              'confirmation': trust['confirmation'],
          });
        }
      }
      final offered = await scope.model.repository.projectsForEntry(
        scope.computer,
        scope.provider,
        scope.entry,
        textValue(project['host'] ?? 'local'),
      );
      final selected = offered.where((p) => p.key == projectKey).firstOrNull;
      if (selected == null) {
        throw StateError('Project changed; select it again');
      }
      scope.check();
      if (!mounted) return;
      await scope.model.createChat(
        selected,
        title.text.trim(),
        message.text,
        expectedConnection: scope.connection,
        reveal: () => mounted && ModalRoute.of(context)?.isCurrent == true,
        options: options,
      );
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          scope.model.error == null) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) setState(() => error = e);
      await refreshProjectOperations();
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  String kindOf(Json row) =>
      textValue(row['type'] ?? row['surface'] ?? 'desktop');
  void selectEnvironment(String value) {
    setState(() {
      environment = value;
      projectKey = textValue(
        jsonRows(projects?['projects'])
            .where((row) => row['environment'] == value)
            .firstOrNull?['key'],
      );
    });
    loadModels();
  }

  @override
  Widget build(BuildContext context) {
    final environments = jsonRows(projects?['environments']);
    final kind = kindOf(env);
    final choices = environments
        .where((row) => !codex || kindOf(row) == kind)
        .toList();
    final rows = jsonRows(projects?['projects'])
        .where((r) => environment.isEmpty || r['environment'] == environment)
        .toList();
    final models = jsonRows(catalog?['models']);
    final modelChoices = ModelChoices(context, models);
    final efforts = modelEfforts(selectedModel);
    return BridgePicker(
      title: words(context, '新建聊天', 'New chat'),
      padding: 24,
      maxHeight: MediaQuery.sizeOf(context).height - 28,
      insetPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 14),
      actionsSpacing: 30,
      subtitle: codex
          ? switch (kind) {
              'desktop' => 'Codex App',
              'cli' => 'Codex CLI',
              'wsl' => 'WSL',
              _ => kind,
            }
          : providerName(scope.provider),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 41),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: Theme.of(context).colorScheme.primary,
            textStyle: TextStyle(
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: 12,
            ),
          ),
          onPressed: () => Navigator.pop(context),
          child: Text(words(context, '取消', 'Cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: Size(
              MediaQuery.sizeOf(context).width <= 380 ? 0 : 132,
              41,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: TextStyle(
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
            ),
          ),
          onPressed: saving || loading ? null : create,
          child: Text(words(context, '创建并打开', 'Create and open')),
        ),
      ],
      child: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (loading || saving) const LinearProgressIndicator(),
            for (final operation in jsonRows(
              projects?['pendingProjectOperations'],
            ))
              TextButton(
                onPressed: saving
                    ? null
                    : () => reviewProjectOperation(operation),
                child: Text(projectReviewLabel(operation)),
              ),
            if (codex && environments.isNotEmpty) ...[
              _CreationField(
                label: words(context, '会话类型', 'Conversation type'),
                child: _CreationSelect(
                  value: kind,
                  items: [
                    for (final type in environments.map(kindOf).toSet())
                      DropdownMenuItem(
                        value: type,
                        child: Text(switch (type) {
                          'desktop' => 'Codex App',
                          'cli' => 'Codex CLI',
                          'wsl' => 'WSL',
                          _ => type,
                        }),
                      ),
                  ],
                  onChanged: saving
                      ? null
                      : (value) => selectEnvironment(
                          textValue(
                            environments.firstWhere(
                              (row) => kindOf(row) == value,
                            )['key'],
                          ),
                        ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (choices.length > 1 || !codex && choices.isNotEmpty) ...[
              _CreationField(
                label: words(context, '运行环境', 'Runtime environment'),
                child: _CreationSelect(
                  value: choices.any((row) => row['key'] == environment)
                      ? environment
                      : null,
                  items: [
                    for (final row in choices)
                      DropdownMenuItem(
                        value: textValue(row['key']),
                        child: Text(
                          textValue(row['name'] ?? row['key']),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: saving ? null : (v) => selectEnvironment(v!),
                ),
              ),
              const SizedBox(height: 16),
            ],
            Material(
              color: Theme.of(context).colorScheme.primaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.all(
                  MediaQuery.sizeOf(context).width <= 380 ? 12 : 16,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _CreationField(
                      label: words(context, '项目', 'Projects'),
                      child: _CreationSelect(
                        value: rows.any((r) => r['key'] == projectKey)
                            ? projectKey
                            : null,
                        items: [
                          for (final row in rows)
                            DropdownMenuItem(
                              value: textValue(row['key']),
                              child: Text(
                                row['independent'] == true
                                    ? words(context, '不选择项目', 'No project')
                                    : textValue(row['name'] ?? row['key']),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: saving
                            ? null
                            : (v) {
                                setState(() => projectKey = v!);
                                loadModels();
                              },
                      ),
                    ),
                    if (textValue(project['cwd']).isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Semantics(
                        expanded: showLocation,
                        button: true,
                        child: InkWell(
                          onTap: () =>
                              setState(() => showLocation = !showLocation),
                          child: Row(
                            children: [
                              Icon(
                                showLocation
                                    ? Icons.arrow_drop_down
                                    : Icons.arrow_right,
                                size: 13,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              Expanded(
                                child: Text(
                                  textValue(project['cwd'])
                                      .split(RegExp(r'[/\\]'))
                                      .where((part) => part.isNotEmpty)
                                      .toList()
                                      .reversed
                                      .take(2)
                                      .toList()
                                      .reversed
                                      .join(' / '),
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.5,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (showLocation)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: SelectableText(
                            textValue(project['cwd']),
                            style: const TextStyle(
                              fontSize: 11,
                              fontFamily: 'PlexMono',
                            ),
                          ),
                        ),
                    ],
                    if ((env['canBrowse'] == true ||
                            projects?['browseDirectories'] == true) &&
                        env.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: Align(
                          alignment: Alignment.topLeft,
                          heightFactor: 32 / 36,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              alignment: Alignment.centerLeft,
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 36),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              foregroundColor: Theme.of(context)
                                  .colorScheme
                                  .primary,
                              textStyle: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontSize: 12),
                            ),
                            onPressed: saving ? null : browse,
                            icon: const Icon(Icons.folder_open, size: 17),
                            label: Text(
                              words(
                                context,
                                projectKey.isEmpty ? '选择目录' : '更换目录',
                                projectKey.isEmpty
                                    ? 'Choose directory'
                                    : 'Change directory',
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (projects?['createModels'] == true) ...[
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(words(context, '模型', 'Model')),
              ),
              const SizedBox(height: 9),
              BridgeOptionList(
                headings: modelChoices.headings,
                options: {
                  ...modelChoices.options,
                  if (caps['manualModels'] == true)
                    '__manual__': words(context, '自定义模型…', 'Custom model…'),
                },
                value: modelId,
                onChanged: saving
                    ? null
                    : (value) => setState(() {
                        modelId = value;
                        effort = textValue(selectedModel['defaultEffort']);
                      }),
              ),
              if (modelId == '__manual__')
                TextField(
                  controller: manualModel,
                  maxLength: 300,
                  decoration: InputDecoration(
                    labelText: words(context, '模型名称', 'Model name'),
                  ),
                ),
              if (efforts.isNotEmpty || caps['manualEffort'] == true) ...[
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(words(context, '思考强度', 'Reasoning effort')),
                ),
                const SizedBox(height: 9),
                BridgeChoiceGrid(
                  options: {
                    for (final value in efforts.keys)
                      value: effortLabel(context, efforts, value),
                    if (caps['manualEffort'] == true)
                      '__manual__': words(context, '自定义', 'Custom'),
                  },
                  value: effort,
                  onChanged: saving
                      ? null
                      : (value) => setState(() => effort = value),
                ),
              ],
              if (effort == '__manual__')
                TextField(controller: manualEffort, maxLength: 64),
              TextButton(
                onPressed: loading || saving
                    ? null
                    : () => loadModels(refresh: true),
                child: Text(words(context, '刷新模型', 'Refresh models')),
              ),
            ],
            const SizedBox(height: 18),
            _CreationField(
              label: words(context, '聊天名称', 'Chat name'),
              child: TextField(
                controller: title,
                maxLength: 120,
                style: const TextStyle(
                  fontSize: 16,
                  height: 1.45,
                  letterSpacing: 0,
                ),
                decoration:
                    bridgeFieldDecoration(
                      context,
                      hint: words(
                        context,
                        '留空将由Agent自行命名',
                        'Leave blank to let the agent name the chat',
                      ),
                    ).copyWith(
                      hintStyle: const TextStyle(
                        fontSize: 16,
                        color: Color(0xffa0a1a4),
                        letterSpacing: 0,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 12,
                      ),
                    ),
              ),
            ),
            if (!codex) ...[
              const SizedBox(height: 16),
              TextField(
                controller: message,
                minLines: 2,
                maxLines: 5,
                maxLength: 100000,
                decoration: InputDecoration(
                  labelText: words(context, '首条消息', 'First message'),
                ),
              ),
            ],
            if (error != null) SelectableText(businessError(context, error)),
          ],
        ),
      ),
    );
  }
}

class _CreationField extends StatelessWidget {
  const _CreationField({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 7,
    children: [
      Text(
        label,
        style: TextStyle(
          fontSize: 12,
          height: 15 / 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      child,
    ],
  );
}

class _CreationSelect extends StatelessWidget {
  const _CreationSelect({
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String? value;
  final List<DropdownMenuItem<String>> items;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: MediaQuery.textScalerOf(context).scale(16) + 7,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            isDense: true,
            isExpanded: true,
            style: TextStyle(
              color: colors.onSurface,
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: 16,
              height: 1.25,
              letterSpacing: 0,
            ),
            icon: Icon(Icons.unfold_more, color: colors.onSurface, size: 18),
            value: value,
            items: items,
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }
}

class ProjectDirectoryPage extends StatefulWidget {
  const ProjectDirectoryPage({
    super.key,
    required this.scope,
    required this.environment,
    this.initialPath = '',
  });
  final GatewayBusiness scope;
  final Json environment;
  final String initialPath;
  @override
  State<ProjectDirectoryPage> createState() => _ProjectDirectoryState();
}

class _ProjectDirectoryState extends State<ProjectDirectoryPage> {
  Json? data;
  Object? error;
  bool hidden = false, busy = false;
  late final path = TextEditingController(text: widget.initialPath);
  @override
  void initState() {
    super.initState();
    load(widget.initialPath.isEmpty ? null : widget.initialPath);
  }

  @override
  void dispose() {
    path.dispose();
    super.dispose();
  }

  Future<void> load(String? value, {String? name}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final result = await widget.scope.write(GatewayCommand.browseProjects, {
        if (widget.scope.provider == Provider.codex)
          'host': widget.environment['host']
        else
          'environment': widget.environment['key'],
        'path': value,
        'hidden': hidden,
        'name': name,
        'identity': name == null ? null : data?['identity'],
      });
      if (mounted) {
        setState(() {
          data = result;
          path.text = textValue(result['path']);
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: BridgeNavigationBar(
      title: Text(words(context, '选择目录', 'Choose directory')),
      actions: [
        IconButton(
          onPressed: busy
              ? null
              : () async {
                  final name = await promptText(
                    context,
                    words(context, '新文件夹名称', 'New folder name'),
                  );
                  if (name?.trim().isNotEmpty == true) {
                    await load(path.text, name: name!.trim());
                  }
                },
          icon: const Icon(Icons.create_new_folder_outlined),
        ),
        IconButton(
          onPressed: busy
              ? null
              : () {
                  hidden = !hidden;
                  load(path.text);
                },
          icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
        ),
      ],
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            controller: path,
            decoration: InputDecoration(
              labelText: words(context, '目录路径', 'Directory path'),
            ),
            onSubmitted: busy ? null : load,
          ),
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(businessError(context, error)),
        Expanded(
          child: ListView(
            children: [
              if (data?['parent'] != null)
                ListTile(
                  leading: const Icon(Icons.arrow_upward),
                  title: const Text('..'),
                  onTap: busy ? null : () => load(textValue(data!['parent'])),
                ),
              for (final row in [
                ...jsonRows(data?['roots']),
                ...jsonRows(data?['directories']),
              ])
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(textValue(row['name'] ?? row['path'])),
                  onTap: busy ? null : () => load(textValue(row['path'])),
                ),
            ],
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: FilledButton(
              onPressed: busy || data?['path'] == null
                  ? null
                  : () => Navigator.pop(context, textValue(data!['path'])),
              child: Text(words(context, '选择此目录', 'Choose this directory')),
            ),
          ),
        ),
      ],
    ),
  );
}
