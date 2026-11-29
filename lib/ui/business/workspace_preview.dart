import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';

class WorkspacePreview extends StatefulWidget {
  const WorkspacePreview({
    super.key,
    required this.path,
    required this.name,
    required this.size,
    required this.child,
    this.model,
    this.download,
    this.copy,
    this.fontSize,
    this.changeFont,
    this.zoom = false,
    this.modes,
  });
  final String path, name;
  final int size;
  final Widget child;
  final BridgeViewModel? model;
  final Future<void> Function()? download;
  final String? copy;
  final double? fontSize;
  final ValueChanged<int>? changeFont;
  final bool zoom;
  final Widget? modes;
  @override
  State<WorkspacePreview> createState() => _WorkspacePreviewState();
}

class _WorkspacePreviewState extends State<WorkspacePreview> {
  final overlay = OverlayPortalController();
  final contentKey = GlobalKey();
  LocalHistoryEntry? history;
  bool full = false, downloading = false, copied = false;
  bool disposing = false;
  int copyGeneration = 0;

  void close() => history?.remove();
  void expand() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => full = true);
    history = LocalHistoryEntry(
      onRemove: () {
        history = null;
        if (mounted && !disposing) {
          overlay.hide();
          setState(() => full = false);
        }
      },
    );
    ModalRoute.of(context)?.addLocalHistoryEntry(history!);
    overlay.show();
  }

  @override
  void dispose() {
    disposing = true;
    history?.remove();
    super.dispose();
  }

  Future<void> copy() async {
    final generation = ++copyGeneration;
    await Clipboard.setData(ClipboardData(text: widget.copy ?? ''));
    if (!mounted) return;
    setState(() => copied = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted && copyGeneration == generation) setState(() => copied = false);
  }

  Future<void> download() async {
    if (downloading) return;
    setState(() => downloading = true);
    try {
      await widget.download?.call();
    } catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) setState(() => downloading = false);
    }
  }

  Widget page() {
    final colors = Theme.of(context).colorScheme;
    final family = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final width = MediaQuery.sizeOf(context).width;
    final shortEnglish =
        width <= 360 && Localizations.localeOf(context).languageCode == 'en';
    final size = widget.size < 1024
        ? '${widget.size} B'
        : widget.size < 1048576
        ? '${(widget.size / 1024).toStringAsFixed(1)} KB'
        : '${(widget.size / 1048576).toStringAsFixed(1)} MB';
    Widget button(
      String label,
      String text,
      VoidCallback? action, {
      bool small = false,
      bool normal = false,
    }) => Tooltip(
      message: label,
      child: OutlinedButton(
        onPressed: action,
        style: OutlinedButton.styleFrom(
          minimumSize: Size(small ? 32 : 0, small ? 32 : 36),
          padding: EdgeInsets.symmetric(
            horizontal: small ? 7 : 9,
            vertical: small ? 3 : 6,
          ),
          foregroundColor: normal ? colors.onSurface : colors.primary,
          backgroundColor: colors.surfaceContainerLow,
          side: BorderSide(color: colors.outlineVariant),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: TextStyle(
            fontFamily: family,
            fontSize: 12,
            height: 14 / 12,
            letterSpacing: 0,
          ),
        ),
        child: Text(text),
      ),
    );
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Text(
          widget.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 15,
            height: 18 / 15,
            fontWeight: FontWeight.w700,
            letterSpacing: 0,
          ),
        ),
        Text(
          '$size · ${widget.path}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            height: 13 / 11,
            color: colors.onSurfaceVariant,
            letterSpacing: 0,
          ),
        ),
      ],
    );
    final actions = Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.end,
      children: [
        if (!full && widget.download != null)
          button(
            words(context, '下载文件', 'Download file'),
            shortEnglish ? '↓' : words(context, '下载', 'Download'),
            downloading ? null : download,
          ),
        if (widget.fontSize case final font?)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: [
              button(
                words(context, '减小所有文件字号', 'Decrease text size for all files'),
                '−',
                font <= 6
                    ? null
                    : () => widget.changeFont?.call(font.toInt() - 1),
                small: true,
              ),
              SizedBox(
                width: 34,
                child: Text(
                  widget.zoom
                      ? '${(font / 14 * 100).round()}%'
                      : '${font.toInt()}px',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    height: 13 / 11,
                    letterSpacing: 0,
                  ),
                ),
              ),
              button(
                words(context, '增大所有文件字号', 'Increase text size for all files'),
                '+',
                font >= 24
                    ? null
                    : () => widget.changeFont?.call(font.toInt() + 1),
                small: true,
              ),
            ],
          ),
        button(
          words(
            context,
            full ? '退出全屏' : '全屏预览',
            full ? 'Exit full screen' : 'Full screen preview',
          ),
          shortEnglish
              ? (full ? '×' : '⛶')
              : words(
                  context,
                  full ? '退出全屏' : '全屏',
                  full ? 'Exit full screen' : 'Full screen',
                ),
          full ? close : expand,
        ),
        if (!full && widget.copy != null)
          button(
            words(context, '复制代码', 'Copy code'),
            words(context, copied ? '已复制' : '复制', copied ? 'Copied' : 'Copy'),
            copy,
            normal: true,
          ),
      ],
    );
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: EdgeInsets.fromLTRB(
              width <= 720 ? 12 : 20,
              12,
              width <= 720 ? 12 : 20,
              13,
            ),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.outlineVariant)),
            ),
            child: LayoutBuilder(
              builder: (context, bounds) => Row(
                spacing: 8,
                children: [
                  Expanded(child: title),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (bounds.maxWidth - 40).clamp(
                        0.0,
                        double.infinity,
                      ),
                    ),
                    child: actions,
                  ),
                ],
              ),
            ),
          ),
          if (widget.modes != null) widget.modes!,
          Expanded(
            child: KeyedSubtree(key: contentKey, child: widget.child),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: overlay,
    overlayLocation: OverlayChildLocation.rootOverlay,
    overlayChildBuilder: (_) => Positioned.fill(
      child: SafeArea(
        minimum: const EdgeInsets.symmetric(vertical: 8),
        child: page(),
      ),
    ),
    child: full ? const SizedBox.expand() : page(),
  );
}
