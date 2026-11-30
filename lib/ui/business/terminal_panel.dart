import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../../data/bridge_repository.dart';
import '../../data/change_subscription.dart';
import 'common.dart';
import 'terminal_cursor.dart';

class TerminalPanel extends StatefulWidget {
  const TerminalPanel({
    super.key,
    required this.scope,
    this.active = true,
    this.onConnectionState,
  });
  final SessionBusiness scope;
  final bool active;
  final ValueChanged<String>? onConnectionState;
  @override
  State<TerminalPanel> createState() => _TerminalPanelState();
}

class _TerminalPanelState extends State<TerminalPanel>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  late final Terminal terminal;
  final input = TextEditingController();
  final terminalFocus = FocusNode(), draftFocus = FocusNode();
  final terminalViewKey = GlobalKey<TerminalViewState>();
  final terminalScroll = ScrollController();
  String id = '', status = '', shell = '', location = '';
  int cursor = 0, cols = 80, rows = 24;
  int queuedBytes = 0, completionVersion = 0;
  bool draftMode = false,
      submitting = false,
      hasState = false,
      draftSubmitting = false;
  Json? completion;
  TextEditingValue? completionInput;
  String completionStatus = '';
  bool running = false,
      available = false,
      commandMode = false,
      busy = false,
      reading = false,
      inputBlocked = false;
  bool outputDirty = false;
  Timer? resizeTimer;
  ChangeSubscription? outputWatch;
  String? watchedId;
  Future<void> inputTail = Future<void>.value();
  String get handleKey => jsonEncode([
    widget.scope.model.sessionKey(widget.scope.session),
    widget.scope.snapshot.accountIdentity,
  ]);
  Future<void> saveHandle() => widget.scope.model.saveTerminalHandle(
    handleKey,
    id.isEmpty
        ? null
        : {'id': id, 'commandMode': commandMode, 'inputBlocked': inputBlocked},
  );
  @override
  bool get wantKeepAlive => true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    input.addListener(clearCompletion);
    widget.scope.model.addListener(preferenceChanged);
    terminal = Terminal(
      maxLines: 2000,
      onOutput: (value) {
        if (!draftMode || submitting) sendInput(value);
      },
      onResize: (w, h, _, _) {
        cols = w;
        rows = h;
        resizeTimer?.cancel();
        if (widget.active) {
          resizeTimer = Timer(const Duration(milliseconds: 200), resize);
        }
      },
    );
    final handle = jsonObject(
      jsonObject(widget.scope.model.presentation['terminalHandles'])[handleKey],
    );
    id = textValue(handle['id']);
    commandMode = handle['commandMode'] == true;
    inputBlocked = handle['inputBlocked'] == true;
    inspect();
  }

  @override
  void didUpdateWidget(TerminalPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active) return;
    if (widget.active) {
      watchOutput();
    } else {
      stopOutput();
      resizeTimer?.cancel();
    }
  }

  @override
  void dispose() {
    stopOutput();
    resizeTimer?.cancel();
    widget.scope.model.removeListener(preferenceChanged);
    input.removeListener(clearCompletion);
    input.dispose();
    terminalFocus.dispose();
    draftFocus.dispose();
    terminalScroll.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void preferenceChanged() {
    if (mounted) {
      if (!widget.scope.current) stopOutput();
      setState(() {});
    }
  }

  double get fontSize =>
      ((widget.scope.model.presentation['terminalFontSize'] as num?)
                  ?.toDouble() ??
              14)
          .clamp(6, 24);

  bool get canInput =>
      running &&
      !busy &&
      !inputBlocked &&
      widget.active &&
      widget.scope.current;

  bool get composing =>
      input.value.composing.isValid && !input.value.composing.isCollapsed;

  void clearCompletion() {
    completionVersion++;
    if (completion == null && completionStatus.isEmpty) return;
    if (mounted) {
      setState(() {
        completion = null;
        completionInput = null;
        completionStatus = '';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    stopOutput();
    if (state == AppLifecycleState.resumed && widget.active && id.isNotEmpty) {
      if (running) {
        watchOutput();
      } else {
        unawaited(inspect());
      }
    }
  }

  Future<void> inspect() async {
    try {
      final info = await widget.scope.read(SessionResource.terminal, {
        'mode': 'pty',
      });
      if (mounted) {
        setState(() {
          available =
              const {'pty', 'command'}.contains(info['mode']) &&
              info['available'] != false;
          if (id.isEmpty) commandMode = info['mode'] == 'command';
          shell = textValue(info['shell']);
          location = [
            info['host'] == 'local'
                ? words(context, '此电脑', 'This computer')
                : textValue(info['host']),
            textValue(info['cwd']),
            shell,
          ].where((part) => part.isNotEmpty).join(' · ');
          status = textValue(info['message']);
        });
        if (id.isNotEmpty) {
          final existing = id;
          final recovered = await widget.scope.read(SessionResource.terminal, {
            'id': existing,
            'mode': commandMode ? 'command' : 'pty',
            'after': 0,
            'waitMs': 0,
          });
          if (mounted && id == existing) {
            apply(recovered);
            watchOutput();
          }
        } else if (available &&
            !commandMode &&
            widget.active &&
            widget.scope.current) {
          await start();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => status = businessError(context, e));
        widget.onConnectionState?.call('disconnected');
      }
    }
  }

  Future<void> start() async {
    if (busy ||
        running ||
        !available ||
        !mounted ||
        !widget.active ||
        !widget.scope.current ||
        (commandMode && input.text.trim().isEmpty)) {
      return;
    }
    setState(() => busy = true);
    try {
      // An unknown prior open is never implicitly replaced with another shell.
      if (id.isNotEmpty && (!commandMode || !hasState)) {
        final recovered = await widget.scope.read(SessionResource.terminal, {
          'id': id,
          'mode': commandMode ? 'command' : 'pty',
          'after': cursor,
          'waitMs': 0,
        });
        apply(recovered);
        return;
      }
      id = widget.scope.model.repository.newId();
      cursor = 0;
      hasState = false;
      final submitted = input.value;
      if (commandMode) {
        if (submitted.text.trim().isEmpty) return;
        terminal.write('\x1b[2J\x1b[H\$ ${submitted.text.trim()}\r\n');
      }
      await saveHandle();
      widget.scope.check();
      final data = await widget.scope.write(SessionCommand.terminal, {
        'action': commandMode ? 'start' : 'open',
        'id': id,
        if (commandMode) 'command': submitted.text.trim(),
        if (!commandMode) ...{'cols': cols, 'rows': rows},
      });
      if (mounted) {
        apply(data);
        if (commandMode && input.value == submitted) input.clear();
      }
    } catch (e) {
      if (mounted) {
        setState(() => status = businessError(context, e));
        widget.onConnectionState?.call('disconnected');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        watchOutput();
      }
    }
  }

  void apply(Json data) {
    if (!mounted) return;
    if (data['reset'] == true) terminal.write('\x1b[2J\x1b[H');
    terminal.write(textValue(data['output']));
    setState(() {
      hasState = true;
      cursor = (data['cursor'] as num?)?.toInt() ?? cursor;
      running = data['running'] == true;
      if (textValue(data['shell']).isNotEmpty) shell = textValue(data['shell']);
      if (!inputBlocked) {
        status = textValue(
          data['message'] ??
              (running
                  ? commandMode
                        ? words(context, '运行中', 'Running')
                        : words(
                            context,
                            '连续会话 · 关闭标签保留终端',
                            'Persistent session · Closing the tab keeps the terminal',
                          )
                  : words(context, '终端已退出', 'Terminal exited')),
        );
      }
    });
    widget.onConnectionState?.call(running ? 'connected' : 'exited');
    if (!running) stopOutput();
  }

  void stopOutput() {
    unawaited(outputWatch?.cancel());
    outputWatch = null;
    watchedId = null;
    outputDirty = false;
  }

  void watchOutput() {
    final scope = widget.scope, computer = scope.model.computer;
    if (!mounted ||
        !widget.active ||
        !running ||
        busy ||
        !scope.current ||
        computer == null) {
      stopOutput();
      return;
    }
    if (watchedId == id) return;
    stopOutput();
    final handle = id, session = scope.session;
    watchedId = handle;
    outputWatch = ChangeSubscription(
      () => scope.model.repository.watchUpdates(computer, {
        'kind': 'terminal',
        'provider': session.provider.name,
        'entry': session.entry,
        'host': session.environment,
        'id': session.id,
        'terminal': handle,
        'mode': commandMode ? 'command' : 'pty',
      }),
      () => unawaited(readOutput()),
      failed: (error) {
        if (mounted && watchedId == handle && scope.current) {
          setState(() => status = businessError(context, error));
        }
      },
    );
  }

  Future<void> readOutput() async {
    outputDirty = true;
    if (reading) return;
    reading = true;
    try {
      while (outputDirty &&
          mounted &&
          widget.active &&
          !busy &&
          watchedId == id &&
          running &&
          widget.scope.current) {
        outputDirty = false;
        final watch = outputWatch, terminalId = id;
        try {
          final data = await widget.scope.read(SessionResource.terminal, {
            'id': terminalId,
            'after': cursor,
            'mode': commandMode ? 'command' : 'pty',
          });
          if (mounted &&
              identical(watch, outputWatch) &&
              id == terminalId &&
              widget.scope.current) {
            apply(data);
          }
        } catch (e) {
          if (mounted && identical(watch, outputWatch)) {
            setState(() => status = businessError(context, e));
          }
        }
      }
    } finally {
      reading = false;
    }
  }

  bool sendInput(String text) {
    if (!canInput || commandMode || text.isEmpty) return false;
    final bytes = utf8.encode(text).length;
    if (queuedBytes + bytes > 262144) {
      setState(
        () => status = words(
          context,
          '终端输入队列已满；这部分输入未发送',
          'Terminal input queue is full; this input was not sent.',
        ),
      );
      return false;
    }
    // Preserve Unicode characters and the gateway's per-input character cap.
    final chunks = <String>[];
    var chunk = StringBuffer(), length = 0;
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      if (length + char.length > 3000) {
        chunks.add(chunk.toString());
        chunk = StringBuffer();
        length = 0;
      }
      chunk.write(char);
      length += char.length;
    }
    if (length > 0) chunks.add(chunk.toString());
    queuedBytes += bytes;
    final terminalId = id;
    for (final data in chunks) {
      final inputId = widget.scope.model.repository.newId();
      inputTail = inputTail.then((_) async {
        try {
          if (!mounted ||
              inputBlocked ||
              !widget.scope.current ||
              terminalId != id ||
              !running) {
            return;
          }
          await widget.scope.write(SessionCommand.terminal, {
            'action': 'input',
            'id': terminalId,
            'inputId': inputId,
            'data': data,
          });
        } catch (error) {
          if (mounted) {
            setState(() {
              inputBlocked = true;
              status = words(
                context,
                '输入结果未确认，请核对终端；不会自动重发',
                'Input is unconfirmed; check the terminal. It will not be replayed.',
              );
            });
            try {
              await saveHandle();
            } catch (storageError) {
              if (mounted) {
                setState(() => status = businessError(context, storageError));
              }
            }
          }
        } finally {
          queuedBytes -= utf8.encode(data).length;
        }
      });
    }
    return true;
  }

  Future<void> submitDraft() async {
    if (!canInput || !draftMode || composing || draftSubmitting) return;
    final before = input.value;
    final text = input.text.replaceAll(RegExp(r'\r?\n'), '\r');
    if (utf8.encode(text).length + 13 + queuedBytes > 262144) {
      setState(
        () => status = words(
          context,
          '终端输入过长或队列已满；草稿仍在，请稍后重试',
          'Terminal input is too long or the queue is full. Your draft is still here; try again later.',
        ),
      );
      return;
    }
    setState(() => draftSubmitting = true);
    submitting = true;
    try {
      if (text.isNotEmpty) terminal.paste(text);
      sendInput('\r');
    } finally {
      submitting = false;
    }
    await inputTail;
    if (!mounted) return;
    setState(() => draftSubmitting = false);
    if (!inputBlocked && input.value == before) input.clear();
  }

  void shortcut(String label, String value) {
    if (!canInput || composing) return;
    if (!draftMode || label == 'Enter' || label == 'Ctrl+C') {
      sendInput(value);
      return;
    }
    if (label == 'Tab') {
      complete();
    } else if (label == 'Esc') {
      input.clear();
    } else {
      final text = input.text;
      final start = input.selection.start.clamp(0, text.length);
      final end = input.selection.end.clamp(0, text.length);
      var position = start;
      if (label == '←') {
        position = start == end
            ? text
                  .substring(0, start)
                  .runes
                  .toList()
                  .take(math.max(0, text.substring(0, start).runes.length - 1))
                  .fold<int>(
                    0,
                    (n, rune) => n + String.fromCharCode(rune).length,
                  )
            : start;
      } else if (label == '→') {
        position = start == end && end < text.length
            ? end + String.fromCharCode(text.substring(end).runes.first).length
            : end;
      } else {
        final lineStart = start == 0
            ? 0
            : text.lastIndexOf('\n', start - 1) + 1;
        final column = text.substring(lineStart, start).runes.length;
        if (label == '↑' && lineStart > 0) {
          final previousEnd = lineStart - 1;
          final previousStart = previousEnd == 0
              ? 0
              : text.lastIndexOf('\n', previousEnd - 1) + 1;
          position =
              previousStart +
              String.fromCharCodes(
                text.substring(previousStart, previousEnd).runes.take(column),
              ).length;
        } else if (label == '↓') {
          final nextStart = text.indexOf('\n', start) + 1;
          if (nextStart > 0) {
            final nextEnd = text.indexOf('\n', nextStart);
            position =
                nextStart +
                String.fromCharCodes(
                  text
                      .substring(nextStart, nextEnd < 0 ? text.length : nextEnd)
                      .runes
                      .take(column),
                ).length;
          }
        }
      }
      input.selection = TextSelection.collapsed(offset: position);
    }
  }

  Future<void> resize() async {
    if (!widget.active ||
        !running ||
        commandMode ||
        inputBlocked ||
        !widget.scope.current) {
      return;
    }
    final terminalId = id;
    inputTail = inputTail.then((_) async {
      if (!mounted ||
          !widget.active ||
          !running ||
          !widget.scope.current ||
          terminalId != id) {
        return;
      }
      try {
        await widget.scope.write(SessionCommand.terminal, {
          'action': 'resize',
          'id': terminalId,
          'cols': cols,
          'rows': rows,
        });
      } catch (e) {
        if (mounted) setState(() => status = businessError(context, e));
      }
    });
  }

  Future<void> stopCommand() async {
    if (id.isEmpty ||
        busy ||
        !commandMode ||
        !running ||
        !widget.scope.current) {
      return;
    }
    setState(() => busy = true);
    stopOutput();
    try {
      await inputTail;
      final result = await widget.scope.write(SessionCommand.terminal, {
        'action': 'stop',
        'id': id,
        'after': cursor,
      });
      if (mounted) apply(result);
    } catch (error) {
      if (mounted) setState(() => status = businessError(context, error));
    } finally {
      if (mounted) {
        setState(() => busy = false);
        watchOutput();
      }
    }
  }

  Future<void> complete() async {
    if (!canInput || !draftMode || composing) return;
    if (input.text.isEmpty) {
      clearCompletion();
      sendInput('\t');
      return;
    }
    final before = input.value, terminalId = id;
    if (!before.selection.isCollapsed) return;
    clearCompletion();
    final version = completionVersion;
    bool current() =>
        mounted &&
        canInput &&
        draftMode &&
        id == terminalId &&
        input.value == before &&
        version == completionVersion;
    setState(
      () => completionStatus = words(context, '正在补全…', 'Finding path matches…'),
    );
    try {
      await inputTail;
      if (!current()) return;
      final data = await widget.scope.write(SessionCommand.terminal, {
        'action': 'complete',
        'id': terminalId,
        'text': before.text,
        'selectionStart': before.selection.baseOffset.clamp(
          0,
          before.text.length,
        ),
      });
      if (!current()) return;
      final candidates = jsonRows(data['candidates']);
      setState(() {
        completion = data;
        completionInput = before;
        completionStatus = words(
          context,
          candidates.isEmpty ? '没有匹配的路径' : '选择路径补全',
          candidates.isEmpty
              ? 'No matching paths'
              : 'Choose a path to complete',
        );
      });
      if (data['truncated'] != true) {
        if (candidates.length == 1) {
          applyCompletion(candidates.single);
        } else if (textValue(data['commonPrefixInsertText']).isNotEmpty) {
          applyCompletion({'insertText': data['commonPrefixInsertText']});
        }
      }
    } catch (error) {
      if (current()) {
        setState(() => completionStatus = businessError(context, error));
      }
    }
  }

  void applyCompletion(Json candidate) {
    final data = completion, before = completionInput;
    if (data == null ||
        before == null ||
        !canInput ||
        !draftMode ||
        input.value != before) {
      return;
    }
    final start = (data['replaceStart'] as num?)?.toInt();
    final end = (data['replaceEnd'] as num?)?.toInt();
    final replacement = candidate['insertText'];
    if (start == null ||
        end == null ||
        start < 0 ||
        end < start ||
        end > before.text.length ||
        replacement is! String) {
      return;
    }
    input.value = TextEditingValue(
      text: before.text.replaceRange(start, end, replacement),
      selection: TextSelection.collapsed(offset: start + replacement.length),
    );
    clearCompletion();
  }

  Future<void> restart() async {
    if (busy || running || inputBlocked || !widget.scope.current) return;
    setState(() => busy = true);
    stopOutput();
    try {
      await inputTail;
      if (id.isNotEmpty) {
        // Only an acknowledged close permits a replacement shell.
        await widget.scope.write(SessionCommand.terminal, {
          'action': 'close',
          'id': id,
        });
      }
      await widget.scope.model.saveTerminalHandle(handleKey, null);
      if (!mounted) return;
      setState(() {
        id = '';
        cursor = 0;
        hasState = false;
        busy = false;
      });
      terminal.write('\x1b[2J\x1b[H');
      clearCompletion();
      await start();
    } catch (error) {
      if (mounted) setState(() => status = businessError(context, error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> reviewInput() async {
    if (!await confirmAction(
      context,
      words(context, '已核对终端结果？', 'Reviewed terminal results?'),
      words(
        context,
        '请先在电脑上核对未确认的终端操作。解除本机阻塞不会重发输入或命令。',
        'Check unconfirmed terminal operations on the computer first. Clearing the local block does not resend input or commands.',
      ),
    )) {
      return;
    }
    try {
      await inputTail;
      await widget.scope.verify();
      final repository = widget.scope.model.repository;
      final pending = await repository.pending(
        widget.scope.session,
        widget.scope.snapshot.accountIdentity,
      );
      for (final operation in pending.where(
        (p) => p.action.startsWith('terminal/'),
      )) {
        await repository.markReviewed(
          widget.scope.session,
          widget.scope.snapshot.accountIdentity,
          operation.id,
        );
      }
      if (!mounted) return;
      setState(() => inputBlocked = false);
      await saveHandle();
      await inspect();
    } catch (e) {
      if (mounted) setState(() => status = businessError(context, e));
    }
  }

  Future<void> forgetTerminal() async {
    if (busy || id.isEmpty) return;
    if (!await confirmAction(
      context,
      words(context, '清除已核对的终端记录？', 'Clear reviewed terminal record?'),
      words(
        context,
        '请先在电脑端确认终端已结束。此操作只清除手机记录，不会停止电脑上的程序，也不会重发命令。',
        'First confirm on the computer that the terminal has ended. This clears the phone record without stopping remote programs or resending commands.',
      ),
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => busy = true);
    try {
      await inputTail;
      await widget.scope.verify();
      final repository = widget.scope.model.repository;
      for (final operation in await repository.pending(
        widget.scope.session,
        widget.scope.snapshot.accountIdentity,
      )) {
        if (operation.action.startsWith('terminal/')) {
          await repository.markReviewed(
            widget.scope.session,
            widget.scope.snapshot.accountIdentity,
            operation.id,
          );
        }
      }
      stopOutput();
      await widget.scope.model.saveTerminalHandle(handleKey, null);
      if (mounted) {
        setState(() {
          id = '';
          cursor = 0;
          running = false;
          inputBlocked = false;
          status = '';
        });
      }
    } catch (e) {
      if (mounted) setState(() => status = businessError(context, e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  static const background = Color(0xff11151b),
      panel = Color(0xff1b212b),
      border = Color(0xff384353),
      muted = Color(0xffa3afbf),
      foreground = Color(0xffe2e8f0);
  static const terminalTheme = TerminalTheme(
    cursor: Colors.white,
    selection: Color(0x4dffffff),
    foreground: foreground,
    background: background,
    black: Color(0xff2e3436),
    red: Color(0xffcc0000),
    green: Color(0xff4e9a06),
    yellow: Color(0xffc4a000),
    blue: Color(0xff3465a4),
    magenta: Color(0xff75507b),
    cyan: Color(0xff06989a),
    white: Color(0xffd3d7cf),
    brightBlack: Color(0xff555753),
    brightRed: Color(0xffef2929),
    brightGreen: Color(0xff8ae234),
    brightYellow: Color(0xfffce94f),
    brightBlue: Color(0xff729fcf),
    brightMagenta: Color(0xffad7fa8),
    brightCyan: Color(0xff34e2e2),
    brightWhite: Color(0xffeeeeec),
    searchHitBackground: Color(0xffffff2b),
    searchHitBackgroundCurrent: Color(0xff31ff26),
    searchHitForeground: Colors.black,
  );

  Widget button(
    String label,
    VoidCallback? action, {
    String? tooltip,
    Key? key,
    double? width,
    double font = 12,
    double height = 36,
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 8),
    Color? color,
    Color? fill,
  }) {
    Widget result = TextButton(
      key: key,
      onPressed: action,
      style: TextButton.styleFrom(
        foregroundColor: color ?? const Color(0xffcdd7e5),
        disabledForegroundColor: (color ?? const Color(0xffcdd7e5)).withValues(
          alpha: .45,
        ),
        backgroundColor: fill ?? panel,
        padding: padding,
        minimumSize: Size(width ?? 0, height),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        side: const BorderSide(color: border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        textStyle: TextStyle(
          fontSize: font,
          fontWeight: FontWeight.w400,
          fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
          fontFamilyFallback: const ['sans-serif'],
        ),
      ),
      child: Text(label),
    );
    if (tooltip != null) result = Tooltip(message: tooltip, child: result);
    return result;
  }

  void clearScreen() {
    final buffer = terminal.buffer;
    final line = buffer.lines[buffer.absoluteCursorY];
    final cells = List<int>.from(line.data);
    final x = buffer.cursorX;
    buffer.clear();
    buffer.lines[0].data.setRange(
      0,
      math.min(buffer.lines[0].data.length, cells.length),
      cells,
    );
    buffer.lines[0].isWrapped = false;
    buffer.setCursorX(x);
    buffer.setCursorY(0);
    // Trigger a local repaint without sending a command to the remote shell.
    terminal.write('');
    if (draftMode) {
      draftFocus.requestFocus();
    } else {
      terminalFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final size = fontSize;
    return ColoredBox(
      key: const Key('terminal-surface'),
      color: background,
      child: DefaultTextStyle(
        style: const TextStyle(
          color: foreground,
          fontFamily: 'monospace',
          fontFamilyFallback: ['sans-serif'],
          fontSize: 12,
        ),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final compact = bounds.maxWidth <= 480;
            final horizontal = compact ? 8.0 : 12.0;
            final mode = words(
              context,
              draftMode ? '编写后发送模式' : '终端直接输入模式',
              draftMode
                  ? 'Compose then send mode'
                  : 'Direct terminal input mode',
            );
            final measure = TextPainter(
              text: TextSpan(
                text: mode,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontFamilyFallback: const ['sans-serif'],
                  fontSize: compact ? 11 : 12,
                ),
              ),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout();
            final labelWidth = measure.width + (compact ? 12 : 24) + 2;
            measure.dispose();
            final fontWidth =
                60 + 6 + 34 * MediaQuery.textScalerOf(context).scale(1);
            final clearWidth = 48 * MediaQuery.textScalerOf(context).scale(1);
            final spacing = compact ? 6.0 : 8.0;
            final fits =
                labelWidth + fontWidth + clearWidth + spacing * 2 <=
                bounds.maxWidth - horizontal * 2;
            final fontControl = Semantics(
              label: words(context, '所有终端字号', 'All terminals · font size'),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  button(
                    '−',
                    size <= 6
                        ? null
                        : () => widget.scope.model.setPresentation(
                            'terminalFontSize',
                            size - 1,
                          ),
                    key: const Key('terminal-font-decrease'),
                    width: 30,
                    font: 16,
                    tooltip: words(
                      context,
                      '减小所有终端字号',
                      'Decrease font size in all terminals',
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                  ),
                  SizedBox(
                    width: 34 * MediaQuery.textScalerOf(context).scale(1),
                    child: Text(
                      '${size.toInt()}px',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  button(
                    '+',
                    size >= 24
                        ? null
                        : () => widget.scope.model.setPresentation(
                            'terminalFontSize',
                            size + 1,
                          ),
                    key: const Key('terminal-font-increase'),
                    width: 30,
                    font: 16,
                    tooltip: words(
                      context,
                      '增大所有终端字号',
                      'Increase font size in all terminals',
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                  ),
                ],
              ),
            );
            final modeButton = button(
              mode,
              () {
                terminalFocus.unfocus();
                draftFocus.unfocus();
                clearCompletion();
                setState(() => draftMode = !draftMode);
              },
              key: const Key('terminal-input-mode'),
              font: compact ? 11 : 12,
              padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 12),
              tooltip: words(
                context,
                draftMode ? '切换为终端直接输入模式' : '切换为编写后发送模式',
                draftMode
                    ? 'Switch to direct terminal input'
                    : 'Switch to compose then send',
              ),
            );
            final clear = button(
              words(context, '清屏', 'Clear'),
              clearScreen,
              font: compact ? 11 : 12,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            );
            return Column(
              children: [
                Container(
                  key: const Key('terminal-header'),
                  decoration: const BoxDecoration(
                    color: panel,
                    border: Border(
                      bottom: BorderSide(color: Color(0xff303947)),
                    ),
                  ),
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontal,
                    vertical: compact ? 6 : 8,
                  ),
                  child: commandMode
                      ? Wrap(
                          spacing: spacing,
                          runSpacing: spacing,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(words(context, '终端', 'Terminal')),
                            fontControl,
                            clear,
                            button(
                              words(context, '停止', 'Stop'),
                              running && !busy ? stopCommand : null,
                            ),
                          ],
                        )
                      : fits
                      ? Row(
                          children: [
                            modeButton,
                            const Spacer(),
                            fontControl,
                            SizedBox(width: spacing),
                            clear,
                          ],
                        )
                      : Wrap(
                          spacing: spacing,
                          runSpacing: spacing,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [modeButton, fontControl, clear],
                        ),
                ),
                if (commandMode)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        location,
                        style: const TextStyle(
                          color: Color(0xff8db5df),
                          height: 1.5,
                        ),
                      ),
                    ),
                  ),
                if (!commandMode &&
                    RegExp(
                      r'(^|[\\/])cmd(?:\.exe)?$',
                      caseSensitive: false,
                    ).hasMatch(shell))
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    child: Text(
                      words(
                        context,
                        r'跨盘切换示例：cd /d D:\（进入 D 盘根目录）。',
                        r'Example for switching drives: cd /d D:\ (enter the root of drive D).',
                      ),
                      style: const TextStyle(color: muted, fontSize: 11),
                    ),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                    child: TerminalCursorOverlay(
                      key: const Key('terminal-screen'),
                      viewKey: terminalViewKey,
                      terminal: terminal,
                      focus: terminalFocus,
                      scroll: terminalScroll,
                      enabled: !commandMode,
                      color: terminalTheme.cursor,
                      child: TerminalView(
                        terminal,
                        key: terminalViewKey,
                        scrollController: terminalScroll,
                        focusNode: terminalFocus,
                        theme: terminalTheme,
                        backgroundOpacity: 0,
                        readOnly: !canInput || commandMode || draftMode,
                        keyboardType: TextInputType.multiline,
                        keyboardAppearance: Brightness.dark,
                        textStyle: TerminalStyle(
                          fontFamily: 'monospace',
                          fontSize: size,
                          height: 1.2,
                        ),
                        textScaler: TextScaler.noScaling,
                        padding: EdgeInsets.zero,
                        alwaysShowCursor: !commandMode,
                      ),
                    ),
                  ),
                ),
                if (!commandMode)
                  Container(
                    key: const Key('terminal-keys'),
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: Color(0xff303947))),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        spacing: 6,
                        children: [
                          for (final key in {
                            'Ctrl+C': '\x03',
                            'Tab': '\t',
                            'Enter': '\r',
                            'Esc': '\x1b',
                            '↑': '\x1b[A',
                            '↓': '\x1b[B',
                            '←': '\x1b[D',
                            '→': '\x1b[C',
                          }.entries)
                            button(
                              key.key,
                              canInput
                                  ? () => shortcut(key.key, key.value)
                                  : null,
                              key: ValueKey('terminal-key-${key.key}'),
                              width: 38,
                            ),
                        ],
                      ),
                    ),
                  ),
                if (commandMode || draftMode)
                  Padding(
                    key: const Key('terminal-draft'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (commandMode)
                            const Padding(
                              padding: EdgeInsets.only(right: 8, top: 8),
                              child: Text(
                                r'$',
                                style: TextStyle(
                                  color: Color(0xff7ee0b6),
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          Expanded(
                            child: Focus(
                              onKeyEvent: (_, event) {
                                if (event is KeyDownEvent &&
                                    event.logicalKey ==
                                        LogicalKeyboardKey.tab &&
                                    !commandMode) {
                                  complete();
                                  return KeyEventResult.handled;
                                }
                                return KeyEventResult.ignored;
                              },
                              child: TextField(
                                key: const Key('terminal-draft-field'),
                                controller: input,
                                focusNode: draftFocus,
                                minLines: bounds.maxHeight < 230
                                    ? 1
                                    : (commandMode ? 1 : 2),
                                maxLines: 3,
                                autocorrect: false,
                                enableSuggestions: false,
                                keyboardAppearance: Brightness.dark,
                                keyboardType: TextInputType.multiline,
                                textInputAction: TextInputAction.newline,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontFamilyFallback: const ['sans-serif'],
                                  fontSize: math.max(16, size),
                                  color: foreground,
                                  height: 1.45,
                                ),
                                cursorColor: foreground,
                                decoration: InputDecoration(
                                  hintText: words(
                                    context,
                                    commandMode ? '输入命令…' : '输入命令或回复，换行键可换行',
                                    commandMode ? 'Enter a command…' : 'Enter a command or reply; Enter inserts a newline',
                                  ),
                                  hintStyle: const TextStyle(
                                    color: muted,
                                    fontWeight: FontWeight.w400,
                                  ),
                                  isDense: true,
                                  filled: true,
                                  fillColor: panel,
                                  contentPadding: const EdgeInsets.all(8),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(6),
                                    borderSide: const BorderSide(color: border),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(6),
                                    borderSide: const BorderSide(color: border),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(6),
                                    borderSide: const BorderSide(
                                      color: Color(0xff8db5df),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: bounds.maxWidth * .28,
                            ),
                            child: button(
                              words(
                                context,
                                commandMode ? '运行 ↵' : '发送到终端',
                                commandMode ? 'Run ↵' : 'Send to terminal',
                              ),
                              commandMode
                                  ? (!running && !busy && available
                                        ? start
                                        : null)
                                  : canInput
                                  ? (draftSubmitting ? null : submitDraft)
                                  : null,
                              key: const Key('terminal-submit'),
                              color: const Color(0xffa7eed0),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (completionStatus.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 120),
                    child: SingleChildScrollView(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              completionStatus,
                              style: const TextStyle(
                                color: muted,
                                fontSize: 11,
                              ),
                            ),
                            for (final candidate in jsonRows(
                              completion?['candidates'],
                            ))
                              button(
                                textValue(candidate['label']),
                                () => applyCompletion(candidate),
                                fill: const Color(0xff263140),
                              ),
                            if (completion?['truncated'] == true)
                              Text(
                                words(
                                  context,
                                  '仅显示部分匹配项',
                                  'Showing some matches',
                                ),
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Padding(
                  key: const Key('terminal-footer'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Text(
                          status,
                          style: const TextStyle(
                            color: muted,
                            fontSize: 10,
                            height: 1.5,
                          ),
                        ),
                      ),
                      if (!commandMode)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: bounds.maxWidth * .3,
                          ),
                          child: Text(
                            shell,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: muted,
                              fontSize: 10,
                              height: 1.5,
                            ),
                          ),
                        ),
                      if (!commandMode && !running && !inputBlocked)
                        button(
                          words(context, '重新打开', 'Reopen'),
                          busy ? null : restart,
                          height: 28,
                          font: 11,
                        ),
                    ],
                  ),
                ),
                if (inputBlocked)
                  Wrap(
                    spacing: 8,
                    children: [
                      button(
                        words(
                          context,
                          '核对未确认操作',
                          'Review unconfirmed operations',
                        ),
                        busy ? null : reviewInput,
                      ),
                      if (id.isNotEmpty)
                        button(
                          words(context, '清除已核对记录', 'Clear reviewed record'),
                          busy ? null : forgetTerminal,
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
