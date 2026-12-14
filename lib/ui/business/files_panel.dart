import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/bridge_repository.dart';
import '../../data/chat_attachment_preparation.dart';
import '../../data/workspace_download.dart';
import 'common.dart';
import 'content_preview.dart';
import 'appearance_settings.dart';
import 'workspace_file_icon.dart';
import 'workspace_preview.dart';
import 'pdf_preview.dart';
import '../image_preview_dialog.dart';

class FilesPanel extends StatefulWidget {
  const FilesPanel({
    super.key,
    required this.scope,
    this.initialFile,
    this.initialLine = 1,
    this.onPreview,
    this.onReferenceAdded,
    this.pickingReference = false,
  });
  final SessionBusiness scope;
  final String? initialFile;
  final int initialLine;
  final void Function(String id, String title, Widget preview)? onPreview;
  final VoidCallback? onReferenceAdded;
  final bool pickingReference;
  @override
  State<FilesPanel> createState() => _FilesPanelState();
}

class _FilesPanelState extends State<FilesPanel>
    with AutomaticKeepAliveClientMixin {
  final _address = TextEditingController();
  final _searchBox = TextEditingController();
  String path = '', search = '';
  String sort = 'name-asc';
  bool sortAvailable = false;
  String? project, projectPath, parentPath;
  bool host = true;
  bool hostReferences = false, referencing = false;
  bool hidden = false, loading = false, downloading = false, uploading = false;
  bool choosingUpload = false;
  bool get transferring =>
      downloading || uploading || choosingUpload || referencing;
  int received = 0, total = 0, totalEntries = 0, generation = 0;
  int? nextOffset;
  List<Json> entries = [];
  Object? error;
  @override
  bool get wantKeepAlive => true;
  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void dispose() {
    _address.dispose();
    _searchBox.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    await load();
    if (!mounted || !widget.scope.current || widget.initialFile == null) return;
    var target = widget.initialFile!.replaceAll('\\', '/');
    if (!host) {
      final root = widget.scope.snapshot.cwd
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'/+$'), '');
      final windows = RegExp(r'^(?:[A-Za-z]:/|//)').hasMatch(root);
      if (root.isNotEmpty &&
          (windows
              ? target.toLowerCase().startsWith('${root.toLowerCase()}/')
              : target.startsWith('$root/'))) {
        target = target.substring(root.length + 1);
      }
    }
    await open({
      'path': target,
      'name': target.split('/').last,
      'kind': 'file',
      'line': widget.initialLine,
    });
  }

  Future<void> navigate(String directory) async {
    if (transferring) return;
    final target = !host && directory.trim() == widget.scope.snapshot.cwd
        ? ''
        : directory.trim();
    _searchBox.clear();
    setState(() {
      path = target;
      _address.text = path;
      search = '';
    });
    await load();
  }

  Future<void> openAddress() async {
    if (transferring || loading) return;
    final input = _address.text.trim();
    if (!widget.pickingReference || !host || input.isEmpty) {
      await navigate(input);
      return;
    }
    final request = ++generation;
    setState(() => loading = true);
    try {
      final info = await widget.scope.read(SessionResource.fileInfo, {
        'path': input,
        'scope': 'host',
      });
      if (!mounted ||
          request != generation ||
          !widget.scope.current ||
          ModalRoute.of(context)?.isCurrent != true ||
          _address.text.trim() != input) {
        return;
      }
      if (info['kind'] == 'directory' && textValue(info['path']).isNotEmpty) {
        await navigate(textValue(info['path']));
        return;
      }
      final target = referenceTarget(info);
      if (info['kind'] != 'file' ||
          target == null ||
          (target.host && info['hostReferences'] != true)) {
        throw StateError(
          words(
            context,
            '当前网关无法引用此文件',
            'This gateway cannot reference this file',
          ),
        );
      }
      await reference(target, 1);
    } catch (error) {
      if (mounted && request == generation) showFailure(context, error);
    } finally {
      if (mounted && request == generation) setState(() => loading = false);
    }
  }

  Future<void> load({bool more = false}) async {
    final request = ++generation;
    final address = _address.text;
    setState(() {
      loading = true;
      error = null;
      if (!more) {
        entries = [];
        nextOffset = null;
      }
      if (host) {
        projectPath = null;
        parentPath = null;
      }
    });
    try {
      final data = await widget.scope.read(SessionResource.files, {
        'path': path,
        if (host) 'scope': 'host',
        'hidden': hidden,
        'search': search,
        'offset': more ? nextOffset ?? 0 : 0,
        'sort': sort,
      });
      if (!mounted || generation != request) return;
      if (host && !data.containsKey('parentPath')) {
        if (path.isNotEmpty || more) {
          throw StateError('Host folders are not supported by this gateway');
        }
        setState(() => host = false);
      }
      if (sort != 'name-asc' && data['sort'] != sort) {
        setState(() {
          sort = 'name-asc';
          sortAvailable = false;
        });
        await load();
        return;
      }
      setState(() {
        sortAvailable = data['sort'] == sort;
        hostReferences = host && data['hostReferences'] == true;
        if (host) {
          path = textValue(data['path']);
          project = data['project'] as String?;
          parentPath = data['parentPath'] as String?;
          projectPath = data['projectPath'] as String?;
        }
        if (_address.text == address) {
          _address.text = path.isEmpty ? widget.scope.snapshot.cwd : path;
        }
        entries = [if (more) ...entries, ...jsonRows(data['entries'])];
        totalEntries = data['total'] as int? ?? entries.length;
        nextOffset = data['nextOffset'] as int?;
      });
    } catch (e) {
      if (mounted && generation == request) setState(() => error = e);
    } finally {
      if (mounted && generation == request) setState(() => loading = false);
    }
  }

  Future<File> download(
    String target,
    bool archive, {
    bool restart = false,
    bool hostScope = false,
  }) async {
    setState(() {
      downloading = true;
      received = total = 0;
    });
    try {
      final file = await downloadWorkspace(
        widget.scope.model.repository,
        widget.scope.snapshot,
        target,
        archive,
        restart: restart,
        hostScope: hostScope,
        active: () => mounted && downloading && widget.scope.current,
        progress: (a, b) {
          if (mounted) {
            setState(() {
              received = a;
              total = b;
            });
          }
        },
      );
      await widget.scope.verify();
      return file;
    } finally {
      if (mounted) setState(() => downloading = false);
    }
  }

  ({String path, bool host})? referenceTarget(Json row) {
    final target = textValue(row['path']);
    if (!host) return target.isEmpty ? null : (path: target, host: false);
    final projectFile = row['projectPath'];
    if (projectFile is String && projectFile.isNotEmpty) {
      return (path: projectFile, host: false);
    }
    if (hostReferences &&
        target.isNotEmpty &&
        row.containsKey('projectPath') &&
        projectFile == null) {
      return (path: target, host: true);
    }
    return null;
  }

  Future<void> reference(({String path, bool host}) target, int line) async {
    final model = widget.scope.model;
    if (referencing || !widget.scope.current) return;
    if (model.selected != widget.scope.session ||
        model.snapshot?.accountIdentity !=
            widget.scope.snapshot.accountIdentity) {
      showFailure(
        context,
        words(
          context,
          '请先打开此聊天再引用文件',
          'Open this chat before adding a reference',
        ),
      );
      return;
    }
    final request = generation;
    setState(() => referencing = true);
    try {
      final added = await model.addFileReference(
        target.path,
        line,
        host: target.host,
        active: () =>
            mounted &&
            request == generation &&
            widget.scope.current &&
            (!widget.pickingReference ||
                ModalRoute.of(context)?.isCurrent == true),
      );
      if (mounted && added) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              words(context, '已加入草稿，尚未发送', 'Added to draft, not sent'),
            ),
          ),
        );
        widget.onReferenceAdded?.call();
      }
    } catch (error) {
      if (mounted) showFailure(context, error);
    } finally {
      if (mounted) setState(() => referencing = false);
    }
  }

  Future<void> open(Json row) async {
    if (row['kind'] == 'directory') {
      await navigate(textValue(row['path']));
      return;
    }
    try {
      final target = textValue(row['path']);
      final hostScope = host;
      final name = textValue(row['name']);
      Future<void> display(Widget page) async {
        if (!mounted || !widget.scope.current || host != hostScope) return;
        if (widget.onPreview case final show?) {
          show('${hostScope ? 'host' : 'project'}:$target', name, page);
        } else {
          await Navigator.push<void>(
            context,
            MaterialPageRoute(builder: (_) => page),
          );
        }
      }

      Future<void> savePreview() async {
        await widget.scope.verify();
        final file = await download(target, false, hostScope: hostScope);
        if (!mounted || !widget.scope.current) return;
        await const MethodChannel('dev.waken.bridge_mobile/files')
            .invokeMethod<bool>('save', {'path': file.path});
      }

      if (target.toLowerCase().endsWith('.pdf')) {
        final info = await widget.scope.read(SessionResource.downloadInfo, {
          'path': target,
          if (hostScope) 'scope': 'host',
        });
        await display(
          WorkspacePreview(
            path: target,
            name: name,
            size: info['size'] as int? ?? 0,
            model: widget.scope.model,
            download: savePreview,
            child: WorkspacePdfPreview(
              size: info['size'] as int?,
              clickDownloadMiB: info['clickDownloadMiB'] as int?,
              load: (active) async {
                await widget.scope.verify();
                final file = await downloadWorkspace(
                  widget.scope.model.repository,
                  widget.scope.snapshot,
                  target,
                  false,
                  hostScope: hostScope,
                  preview: true,
                  restart: true,
                  active: () => mounted && active() && widget.scope.current,
                  progress: (_, _) {},
                );
                await widget.scope.verify();
                return file;
              },
            ),
          ),
        );
        return;
      }
      final data = await widget.scope.read(SessionResource.filePreview, {
        'path': target,
        if (hostScope) 'scope': 'host',
      });
      if (!mounted) return;
      final referencePath = referenceTarget({...row, ...data, 'path': target});
      if (data['kind'] == 'image') {
        final bytes = base64Decode(data['data'] as String);
        await display(
          WorkspacePreview(
            path: target,
            name: name,
            size: data['size'] as int? ?? bytes.length,
            model: widget.scope.model,
            download: savePreview,
            child: SingleChildScrollView(
              padding: MediaQuery.sizeOf(context).width <= 720
                  ? const EdgeInsets.all(12)
                  : const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Align(
                alignment: Alignment.topCenter,
                child: GestureDetector(
                  onTap: () => showDialog<void>(
                    context: context,
                    useSafeArea: false,
                    builder: (dialogContext) => ListenableBuilder(
                      listenable: widget.scope.model,
                      builder: (_, _) => BridgeImagePreview(
                        name: name,
                        image: MemoryImage(bytes),
                        allowed:
                            widget.scope.current &&
                            widget.scope.model.matchesAttachmentTarget(
                              widget.scope.snapshot,
                            ),
                        close: () => Navigator.pop(dialogContext),
                        onSave: savePreview,
                        onReuse:
                            widget.scope.model.draftEditable &&
                                widget.scope.snapshot.capabilities.attachments
                            ? () async {
                                await widget.scope.verify();
                                widget.scope.model.stageAttachment(
                                  LocalChatAttachment(
                                    name: name,
                                    bytes: bytes,
                                    image: true,
                                  ),
                                  target: widget.scope.snapshot,
                                );
                              }
                            : null,
                      ),
                    ),
                  ),
                  child: Image.memory(bytes, semanticLabel: name),
                ),
              ),
            ),
          ),
        );
      } else if (data['kind'] == 'text') {
        await display(
          SourcePreviewPage(
            title: target,
            text: textValue(data['text']),
            size: data['size'] as int?,
            scope: widget.scope,
            download: savePreview,
            line: row['line'] as int? ?? 1,
            onReference: referencePath == null
                ? null
                : (line) => reference(referencePath, line),
          ),
        );
      } else {
        showFailure(
          context,
          data['message'] ??
              words(
                context,
                '此文件不支持预览，可下载后打开',
                'Download this file to open it',
              ),
        );
      }
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  Future<void> actions(Json row) async {
    final target = textValue(row['path']);
    final hostScope = host;
    final referencePath = referenceTarget(row);
    final choice = await chooseValue(context, textValue(row['name']), {
      'download': words(context, '下载 / 续传后分享', 'Download / resume and share'),
      'save': words(
        context,
        '下载 / 续传后保存到文件',
        'Download / resume and save to Files',
      ),
      'restart': words(context, '重新下载', 'Restart download'),
      if (referencePath != null)
        'reference': words(context, '引用到草稿', 'Reference in draft'),
      'copyPath': words(context, '复制绝对路径', 'Copy absolute path'),
    });
    if (choice == null || !mounted || host != hostScope) return;
    if (choice == 'reference') {
      if (referencePath != null) await reference(referencePath, 1);
      return;
    }
    try {
      if (choice == 'copyPath') {
        final info = await widget.scope.read(SessionResource.fileInfo, {
          'path': target,
          if (hostScope) 'scope': 'host',
        });
        await Clipboard.setData(
          ClipboardData(text: textValue(info['absolutePath'])),
        );
        return;
      }
      final file = await download(
        target,
        row['kind'] == 'directory',
        restart: choice == 'restart',
        hostScope: hostScope,
      );
      if (!mounted) return;
      if (choice == 'save') {
        final saved = await const MethodChannel('dev.waken.bridge_mobile/files')
            .invokeMethod<bool>('save', {'path': file.path});
        if (mounted && saved == true) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(words(context, '文件已保存', 'File saved'))),
          );
        }
        return;
      }
      final box = context.findRenderObject() as RenderBox;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  Future<void> upload() async {
    final hostUpload = host && sortAvailable;
    final folder = hostUpload ? path : (host ? projectPath : path);
    if (folder == null || loading || transferring || error != null) return;
    final directory = path;
    final request = generation;
    bool current() =>
        mounted &&
        widget.scope.current &&
        generation == request &&
        path == directory;
    setState(() => choosingUpload = true);
    try {
      final file = await FilePicker.pickFile();
      if (file == null || !mounted || !current()) return;
      final explanation = words(
        context,
        '单个文件最多 20 MB。同名文件不会被覆盖。',
        'Up to 20 MB per file. Existing files will not be overwritten.',
      );
      final currentFolder = host
          ? directory
          : [
              widget.scope.snapshot.cwd,
              if (directory.isNotEmpty) directory,
            ].join('/');
      final name = await promptText(
        context,
        words(context, '保存文件名', 'File name'),
        initial: file.name,
        description:
            '${words(context, '保存到：', 'Save to: ')}'
            '$currentFolder\n$explanation',
      );
      if (name == null || !mounted || !current()) return;
      if (name.isEmpty ||
          name == '.' ||
          name == '..' ||
          name.codeUnits.any((unit) => unit < 32) ||
          name.contains(RegExp(r'[\\/:]')) ||
          (file.lengthSync() ?? 0) > 20 * 1024 * 1024) {
        throw StateError(
          words(
            context,
            '请选择不超过 20 MB 的文件，并填写不含路径的文件名',
            'Choose a file up to 20 MB and enter a file name without a path',
          ),
        );
      }
      final destination = folder.isEmpty
          ? name
          : '${folder.replaceFirst(RegExp(r'/+$'), '')}/$name';
      setState(() => uploading = true);
      final builder = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (!current()) return;
        if (builder.length + chunk.length > 20 * 1024 * 1024) {
          throw StateError('Each upload must be at most 20 MiB');
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      await widget.scope.verify();
      if (!current()) return;
      final reply = await widget.scope.model.repository.uploadWorkspace(
        widget.scope.snapshot,
        widget.scope.model.repository.newId(),
        destination,
        bytes,
        hostScope: hostUpload,
      );
      if (!mounted || !current()) return;
      if (reply.outcome.kind == OutcomeKind.unknown) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              words(
                context,
                '上传结果未确认，请刷新目录核对；不会自动重传。',
                'Upload unconfirmed. Refresh the folder to check; it will not retry automatically.',
              ),
            ),
          ),
        );
        return;
      }
      if (reply.outcome.kind != OutcomeKind.accepted) {
        throw StateError(reply.outcome.message);
      }
      await load();
    } catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) {
        setState(() {
          choosingUpload = false;
          uploading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    final fallbackToProject = host && error != null && project == null;
    final atParent = host
        ? parentPath
        : path.isEmpty
        ? null
        : path.contains('/')
        ? path.substring(0, path.lastIndexOf('/'))
        : '';
    void searchFolder() {
      if (transferring) return;
      search = _searchBox.text;
      load();
    }

    Widget button(
      String label,
      VoidCallback? onPressed,
      Widget child, {
      bool search = false,
    }) => Tooltip(
      message: label,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(28, 38),
          foregroundColor: colors.onSurface,
          backgroundColor: colors.surfaceContainerLow,
          side: BorderSide(color: colors.outlineVariant),
          padding: EdgeInsets.symmetric(
            horizontal: search ? 8 : 10,
            vertical: 5,
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
          textStyle: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(fontSize: 14, height: 17 / 14, letterSpacing: 0),
        ),
        child: child,
      ),
    );

    Widget field(
      TextEditingController controller,
      String label,
      VoidCallback submit, {
      bool address = false,
    }) => TextField(
      controller: controller,
      readOnly: transferring,
      maxLines: 1,
      style: TextStyle(
        fontSize: 16,
        height: 20 / 16,
        letterSpacing: 0,
        fontWeight: address ? FontWeight.w600 : null,
      ),
      autocorrect: false,
      textInputAction: address ? TextInputAction.go : TextInputAction.search,
      onSubmitted: (_) => submit(),
      decoration: InputDecoration(
        hintText: label,
        filled: true,
        fillColor: colors.surfaceContainerLow,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(9),
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
      ),
    );

    final go = button(
      words(context, '前往', 'Go'),
      transferring || loading ? null : openAddress,
      Text(words(context, '前往', 'Go')),
    );
    final refresh = button(
      words(context, '刷新目录', 'Refresh directory'),
      transferring || loading ? null : load,
      const Icon(Icons.refresh, size: 15),
    );
    final folder = referenceTarget({'path': path, 'projectPath': projectPath});
    final uploadButton = widget.pickingReference
        ? button(
            words(context, '引用当前文件夹', 'Reference this folder'),
            transferring || loading || error != null || folder == null
                ? null
                : () => reference(folder, 1),
            const Icon(Icons.create_new_folder_outlined, size: 18),
          )
        : button(
            words(context, '上传文件', 'Upload file'),
            transferring ||
                    loading ||
                    error != null ||
                    (host && !sortAvailable && projectPath == null)
                ? null
                : upload,
            Text(words(context, '上传', 'Upload')),
          );
    final largeFilters =
        MediaQuery.textScalerOf(context).scale(12) > 18 &&
        MediaQuery.sizeOf(context).width < 450;
    final hiddenToggle = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * (largeFilters ? .9 : .3),
      ),
      child: Semantics(
        checked: hidden,
        child: InkWell(
          onTap: transferring
              ? null
              : () {
                  setState(() => hidden = !hidden);
                  load();
                },
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              Container(
                margin: const EdgeInsets.only(left: 4, right: 2),
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: hidden ? colors.primary : colors.surface,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(
                    color: hidden ? colors.primary : colors.onSurfaceVariant,
                    width: 1.2,
                  ),
                ),
                child: hidden
                    ? Icon(Icons.check, size: 9, color: colors.onPrimary)
                    : null,
              ),
              Flexible(
                child: Text(
                  words(context, '隐藏文件', 'Hidden files'),
                  style: TextStyle(
                    fontSize: 12,
                    height: 14 / 12,
                    letterSpacing: 0,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final status = loading && entries.isEmpty
        ? words(context, '正在读取文件…', 'Loading files…')
        : totalEntries == 0
        ? words(context, '当前目录没有匹配的文件', 'No matching files in this directory')
        : '$totalEntries ${words(context, '项', 'items')} · '
              '${widget.scope.session.environment == 'local' ? words(context, '电脑上的文件', 'Files on this computer') : words(context, 'SSH 文件', 'Files on the SSH host')}';
    return CustomScrollView(
      key: PageStorageKey(('files', widget.scope.session, path)),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
            child: Column(
              spacing: 12,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final wrapActions =
                        constraints.maxWidth < 450 &&
                        MediaQuery.textScalerOf(context).scale(13) > 19;
                    return Column(
                      spacing: 6,
                      children: [
                        Row(
                          spacing: 6,
                          children: [
                            button(
                              words(context, '上一级目录', 'Parent directory'),
                              atParent == null || transferring
                                  ? null
                                  : () => navigate(atParent),
                              const Text('‹'),
                            ),
                            Expanded(
                              child: GestureDetector(
                                onSecondaryTap:
                                    widget.pickingReference ||
                                        transferring ||
                                        loading ||
                                        error != null
                                    ? null
                                    : () => actions({
                                        'path': path,
                                        'name': _address.text,
                                        'kind': 'directory',
                                        'projectPath': projectPath,
                                      }),
                                child: field(
                                  _address,
                                  widget.pickingReference && host
                                      ? words(
                                          context,
                                          '文件或文件夹的完整路径',
                                          'Full file or folder path',
                                        )
                                      : words(
                                          context,
                                          '完整目录路径',
                                          'Full directory path',
                                        ),
                                  openAddress,
                                  address: true,
                                ),
                              ),
                            ),
                            if (!wrapActions) ...[go, refresh, uploadButton],
                          ],
                        ),
                        if (wrapActions)
                          Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [go, refresh, uploadButton],
                            ),
                          ),
                      ],
                    );
                  },
                ),
                Row(
                  spacing: 6,
                  children: [
                    Expanded(
                      child: field(
                        _searchBox,
                        words(context, '搜索当前目录', 'Search this directory'),
                        searchFolder,
                      ),
                    ),
                    button(
                      words(context, '搜索', 'Search'),
                      transferring ? null : searchFolder,
                      Text(words(context, '搜索', 'Search')),
                      search: true,
                    ),
                    if (!largeFilters) hiddenToggle,
                  ],
                ),
                if (largeFilters)
                  Align(alignment: Alignment.centerLeft, child: hiddenToggle),
                Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        status,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 14 / 12,
                          letterSpacing: 0,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (sortAvailable) _sortPicker(context),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .35,
                      ),
                      child: TextButton(
                        onPressed:
                            transferring ||
                                (!fallbackToProject &&
                                    (host
                                        ? project == null || project == path
                                        : path.isEmpty))
                            ? null
                            : () {
                                if (fallbackToProject) {
                                  setState(() => host = false);
                                }
                                navigate(host ? project! : '');
                              },
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 24),
                          foregroundColor: colors.primary,
                          disabledForegroundColor: colors.onSurfaceVariant
                              .withValues(alpha: .55),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                fontSize: 12,
                                height: 14 / 12,
                                letterSpacing: 0,
                              ),
                        ),
                        child: Text(
                          words(context, '返回项目文件夹', 'Back to project folder'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (uploading)
          SliverToBoxAdapter(
            child: ListTile(
              title: const LinearProgressIndicator(),
              subtitle: Text(words(context, '正在上传文件…', 'Uploading file…')),
            ),
          ),
        if (downloading)
          SliverToBoxAdapter(
            child: ListTile(
              title: LinearProgressIndicator(
                value: total > 0 ? received / total : null,
              ),
              subtitle: Text('$received / $total'),
              trailing: IconButton(
                onPressed: () => setState(() => downloading = false),
                icon: const Icon(Icons.pause),
              ),
            ),
          ),
        if (loading) const SliverToBoxAdapter(child: LinearProgressIndicator()),
        if (error != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(businessError(context, error)),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          sliver: SliverList.builder(
            itemCount: entries.length + (nextOffset != null ? 1 : 0),
            itemBuilder: (context, index) {
              if (index == entries.length) {
                return TextButton(
                  onPressed: loading ? null : () => load(more: true),
                  child: Text(words(context, '加载更多', 'Load more')),
                );
              }
              final row = entries[index];
              final directory = row['kind'] == 'directory';
              final blocked = row['kind'] == 'blocked';
              final target = referenceTarget(row);
              final picker = widget.pickingReference;
              final thumbnail =
                  ChatAppearanceScope.of(context).show('showFileThumbnails') &&
                  row['kind'] == 'file' &&
                  RegExp(
                    r'\.(png|jpg|jpeg|gif|webp)$',
                    caseSensitive: false,
                  ).hasMatch(textValue(row['name']));
              return DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: colors.outlineVariant),
                  ),
                ),
                child: InkWell(
                  onTap: transferring || blocked
                      ? null
                      : !picker || directory
                      ? () => open(row)
                      : target == null
                      ? null
                      : () => reference(target, 1),
                  onLongPress: transferring || blocked || picker
                      ? null
                      : () => actions(row),
                  onSecondaryTap: transferring || blocked || picker
                      ? null
                      : () => actions(row),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 61),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        spacing: 8,
                        children: [
                          SizedBox(
                            width: 36,
                            child: thumbnail
                                ? _FileThumbnail(
                                    key: ValueKey((generation, row['path'])),
                                    scope: widget.scope,
                                    path: textValue(row['path']),
                                    hostScope: host,
                                  )
                                : WorkspaceFileIcon(
                                    name: textValue(row['name']),
                                    kind: textValue(row['kind']),
                                  ),
                          ),
                          Expanded(
                            child: Text(
                              textValue(row['name']),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14),
                            ),
                          ),
                          if (picker && !blocked)
                            IconButton(
                              tooltip: words(
                                context,
                                '引用到草稿',
                                'Reference in draft',
                              ),
                              onPressed: transferring || target == null
                                  ? null
                                  : () => reference(target, 1),
                              icon: const Icon(Icons.add_link, size: 20),
                            )
                          else
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 82),
                              child: Text(
                                directory
                                    ? words(context, '文件夹', 'Folder')
                                    : blocked
                                    ? words(
                                        context,
                                        '链接或特殊文件',
                                        'Link or special file',
                                      )
                                    : _fileSize(row['size']),
                                textAlign: TextAlign.end,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.onSurfaceVariant,
                                ),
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
      ],
    );
  }

  Widget _sortPicker(BuildContext context) => Container(
    constraints: BoxConstraints(
      maxWidth: MediaQuery.sizeOf(context).width * .28,
      minHeight: 20,
    ),
    padding: const EdgeInsets.symmetric(horizontal: 6),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      borderRadius: BorderRadius.circular(5),
    ),
    child: DropdownButton<String>(
      key: const Key('workspace-file-sort'),
      value: sort,
      isExpanded: true,
      isDense: true,
      iconSize: 12,
      icon: const Icon(Icons.unfold_more, size: 12),
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(fontSize: 12, height: 14 / 12, letterSpacing: 0),
      underline: const SizedBox.shrink(),
      onChanged: loading || transferring
          ? null
          : (value) {
              if (value == null || value == sort) return;
              setState(() => sort = value);
              load();
            },
      items: [
        for (final (value, zh, en) in const [
          ('name-asc', '名称升序', 'Name ascending'),
          ('name-desc', '名称降序', 'Name descending'),
          ('modified-desc', '修改时间降序', 'Modified newest first'),
          ('modified-asc', '修改时间升序', 'Modified oldest first'),
          ('size-desc', '大小降序', 'Size descending'),
          ('size-asc', '大小升序', 'Size ascending'),
        ])
          DropdownMenuItem(
            value: value,
            child: Text(
              words(context, zh, en),
              style: const TextStyle(fontSize: 12),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    ),
  );

  String _fileSize(Object? value) => switch (value) {
    num size when size >= 1024 * 1024 =>
      '${(size / (1024 * 1024)).toStringAsFixed(1)} MB',
    num size when size >= 1024 => '${(size / 1024).toStringAsFixed(1)} KB',
    num size => '$size B',
    _ => '',
  };
}

class _FileThumbnail extends StatefulWidget {
  const _FileThumbnail({
    super.key,
    required this.scope,
    required this.path,
    required this.hostScope,
  });
  final SessionBusiness scope;
  final String path;
  final bool hostScope;
  @override
  State<_FileThumbnail> createState() => _FileThumbnailState();
}

class _FileThumbnailState extends State<_FileThumbnail> {
  late final Future<Uint8List?> image = load();
  Future<Uint8List?> load() async {
    try {
      final value = await widget.scope.read(SessionResource.filePreview, {
        'path': widget.path,
        if (widget.hostScope) 'scope': 'host',
      });
      if (value['kind'] == 'image' && value['data'] is String) {
        return base64Decode(value['data']);
      }
    } catch (_) {
      /* Unavailable previews retain the file action. */
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 40,
    height: 40,
    child: FutureBuilder<Uint8List?>(
      future: image,
      builder: (context, state) => state.data == null
          ? const Icon(Icons.image_outlined)
          : Image.memory(
              state.data!,
              cacheWidth: 120,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.image_not_supported_outlined),
            ),
    ),
  );
}
