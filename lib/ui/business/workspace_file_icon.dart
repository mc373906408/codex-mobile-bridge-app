import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The fixed Bridge workbench's extension groups and vector paths.
class WorkspaceFileIcon extends StatelessWidget {
  const WorkspaceFileIcon({super.key, required this.name, required this.kind});
  final String name, kind;

  @override
  Widget build(BuildContext context) {
    final extension = name.contains('.')
        ? name.split('.').last.toLowerCase()
        : '';
    final type = kind == 'directory'
        ? 'folder'
        : kind == 'blocked'
        ? 'blocked'
        : switch (extension) {
            'py' || 'pyw' => 'python',
            'cmd' || 'bat' || 'sh' || 'bash' || 'zsh' || 'ps1' => 'terminal',
            'js' || 'jsx' => 'script',
            'ts' || 'tsx' => 'typescript',
            'json' || 'yaml' || 'yml' || 'toml' || 'ini' || 'env' => 'config',
            'md' || 'txt' => 'document',
            'pdf' => 'pdf',
            'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'svg' => 'image',
            'zip' || 'gz' || 'tar' || '7z' || 'rar' => 'archive',
            'html' || 'css' => 'web',
            'swift' || 'java' || 'go' || 'rs' || 'c' || 'cpp' => 'code',
            _ => 'file',
          };
    final hex = switch (type) {
      'folder' => 'c78b22',
      'python' => '3379b5',
      'script' => 'a57512',
      'typescript' => '2977ba',
      'terminal' => '596981',
      'config' => '8b65bc',
      'document' => '60839a',
      'pdf' => 'c75353',
      'image' => '9972c4',
      'archive' => 'b6863e',
      'web' => 'c16e40',
      'code' => '378978',
      _ => '657489',
    };
    final terminal = type == 'terminal';
    final stroke = terminal ? '#ffffff' : '#$hex';
    final shapes = type == 'folder'
        ? '<path d="M3 11a3 3 0 0 1 3-3h8l4 4h12a3 3 0 0 1 3 3v17H3Z" fill="#$hex" fill-opacity=".5"/>'
              '<path d="M3 16h30v15a3 3 0 0 1-3 3H6a3 3 0 0 1-3-3Z" fill="#efbb54" stroke="#$hex" stroke-width="1.2" stroke-linejoin="round"/>'
        : terminal
        ? '<path d="M5 4h26a3 3 0 0 1 3 3v26a3 3 0 0 1-3 3H5a3 3 0 0 1-3-3V7a3 3 0 0 1 3-3Z" fill="#$hex"/>'
              '<path d="m9 11 5 5-5 5m10 0h7" fill="none" stroke="$stroke" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>'
        : '<path d="M7 2h15l9 9v24a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V5a3 3 0 0 1 3-3Z" fill="#$hex" fill-opacity=".1" stroke="#$hex" stroke-opacity=".45" stroke-width="1.3" stroke-linejoin="round"/>'
              '<path d="M22 2v9h9${type == 'image'
                  ? ' M8 23l5-6 5 5 4-4 5 5M11 12h.01'
                  : type == 'blocked'
                  ? ' M11 27 25 13m-10 0h10v10'
                  : ''}" fill="none" stroke="$stroke" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>';
    final label = (extension.isEmpty ? 'FILE' : extension).toUpperCase();
    Widget icon = SizedBox(
      width: 36,
      height: 40,
      child: Center(
        child: SizedBox(
          width: 32,
          height: 36,
          child: Stack(
            children: [
              SvgPicture.string(
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 36 40">$shapes</svg>',
              ),
              if (type != 'folder' && type != 'blocked')
                Positioned(
                  left: 0,
                  right: 0,
                  top: (terminal ? 31 : 33) * .9 - 7,
                  child: Text(
                    label.substring(0, label.length.clamp(0, 4)),
                    textAlign: TextAlign.center,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      fontSize: 7.2,
                      height: 1,
                      fontWeight: FontWeight.w700,
                      letterSpacing: .18,
                      color: terminal
                          ? Colors.white
                          : Color(int.parse('ff$hex', radix: 16)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (Theme.of(context).brightness == Brightness.dark) {
      icon = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          1.25,
          0,
          0,
          0,
          0,
          0,
          1.25,
          0,
          0,
          0,
          0,
          0,
          1.25,
          0,
          0,
          0,
          0,
          0,
          1,
          0,
        ]),
        child: icon,
      );
    }
    return ExcludeSemantics(child: icon);
  }
}
