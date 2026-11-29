import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/bridge_repository.dart';
import 'common.dart';

class ArchivedAttachmentTile extends StatefulWidget {
  const ArchivedAttachmentTile({
    super.key,
    required this.file,
    required this.message,
    required this.isCurrent,
    required this.read,
  });

  final Attachment file;
  final ChatMessage message;
  final bool Function() isCurrent;
  final Future<DownloadChunk> Function(String version, int offset) read;

  @override
  State<ArchivedAttachmentTile> createState() => _ArchivedAttachmentTileState();
}

class _ArchivedAttachmentTileState extends State<ArchivedAttachmentTile> {
  late final String version = textValue(
    jsonRows(jsonObject(widget.message.metadata)['attachments'])
        .where(
          (row) =>
              row['uploadId'] == widget.file.id ||
              row['id'] == widget.file.id ||
              row['desktopId'] == widget.file.id ||
              row['offlineVersion'] == widget.file.id,
        )
        .firstOrNull?['offlineVersion'],
  );
  late final bool saved = RegExp(r'^[a-f0-9]{64}$').hasMatch(version);
  late final preview = widget.file.image && saved ? _loadPreview() : null;
  bool sharing = false;

  Future<bool> _copyChunks(
    Future<void> Function(Uint8List) append, {
    int? limit,
  }) async {
    var cursor = 0, total = -1;
    while (mounted && widget.isCurrent() && (total < 0 || cursor < total)) {
      final chunk = await widget.read(version, cursor);
      if (!mounted || !widget.isCurrent()) return false;
      if (chunk.offset != cursor ||
          chunk.data.isEmpty ||
          chunk.total <= cursor ||
          total >= 0 && total != chunk.total ||
          cursor + chunk.data.length > chunk.total) {
        throw StateError('Incomplete archive attachment');
      }
      if (limit != null && chunk.total > limit) return false;
      total = chunk.total;
      await append(chunk.data);
      cursor += chunk.data.length;
    }
    return mounted && widget.isCurrent() && total > 0 && cursor == total;
  }

  Future<Uint8List?> _loadPreview() async {
    final bytes = BytesBuilder(copy: false);
    try {
      return await _copyChunks(
            (block) async => bytes.add(block),
            limit: 20 * 1024 * 1024,
          )
          ? bytes.takeBytes()
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _share() async {
    if (sharing || !widget.isCurrent()) return;
    setState(() => sharing = true);
    Directory? directory;
    try {
      directory = await (await getTemporaryDirectory()).createTemp(
        'offline-attachment-',
      );
      final safeName = widget.file.name
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
          .trim();
      final name = const {'', '.', '..'}.contains(safeName)
          ? 'attachment'
          : safeName;
      final file = File('${directory.path}/$name');
      final output = await file.open(mode: FileMode.write);
      bool complete;
      try {
        complete = await _copyChunks((block) async {
          await output.writeFrom(block);
        });
      } finally {
        await output.close();
      }
      if (!complete || !mounted || !widget.isCurrent()) return;
      final box = context.findRenderObject()! as RenderBox;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (failure) {
      if (mounted && widget.isCurrent()) showFailure(context, failure);
    } finally {
      try {
        await directory?.delete(recursive: true);
      } catch (_) {}
      if (mounted) setState(() => sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (preview != null)
        FutureBuilder<Uint8List?>(
          future: preview,
          builder: (context, result) =>
              result.data == null || !widget.isCurrent()
              ? const SizedBox.shrink()
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: Image.memory(
                    result.data!,
                    cacheWidth: 1200,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
        ),
      TextButton.icon(
        onPressed: saved && !sharing && widget.isCurrent() ? _share : null,
        icon: const Icon(Icons.attach_file, size: 16),
        label: Text(
          widget.file.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );
}
