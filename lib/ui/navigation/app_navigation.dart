import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../design/bridge_theme.dart';

enum AppTab { computers, chats, settings }

/// Presentation state only. Selecting a tab must never mutate a connection.
class AppNavigationController extends ChangeNotifier {
  AppNavigationController({AppTab initial = AppTab.computers}) : _tab = initial;
  AppTab _tab;
  AppTab get tab => _tab;
  void select(AppTab value) {
    if (value == _tab) return;
    _tab = value;
    notifyListeners();
  }
}

class BridgeTabBar extends StatelessWidget {
  const BridgeTabBar({
    super.key,
    required this.navigation,
    required this.strings,
  });
  final AppNavigationController navigation;
  final Strings strings;
  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final compact = size.width > size.height && size.height < 500;
    return SafeArea(
      top: false,
      minimum: EdgeInsets.fromLTRB(20, compact ? 2 : 8, 20, compact ? 4 : 10),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: BridgeGlass(
            style: BridgeGlassStyle.regular,
            radius: 32,
            padding: EdgeInsets.all(compact ? 4 : 5),
            child: Row(
              children: [
                for (final entry in [
                  (
                    AppTab.computers,
                    CupertinoIcons.desktopcomputer,
                    'Computers',
                  ),
                  (AppTab.chats, CupertinoIcons.chat_bubble_2, 'Chats'),
                  (AppTab.settings, CupertinoIcons.gear, 'Settings'),
                ])
                  Expanded(
                    child: _Tab(
                      tab: entry.$1,
                      icon: entry.$2,
                      label: strings.t(entry.$3),
                      compact: compact,
                      selected: navigation.tab == entry.$1,
                      onTap: () {
                        FocusManager.instance.primaryFocus?.unfocus();
                        navigation.select(entry.$1);
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.tab,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.compact,
  });
  final AppTab tab;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final caption = Text(
      label,
      maxLines: compact ? 1 : null,
      overflow: compact ? TextOverflow.ellipsis : null,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 11,
        height: 1.15,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        color: selected ? colors.primary : colors.onSurfaceVariant,
      ),
    );
    return Tooltip(
      message: label,
      child: Semantics(
        selected: selected,
        button: true,
        label: label,
        child: GestureDetector(
          key: ValueKey('tab-${tab.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ExcludeSemantics(
            child: AnimatedContainer(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              constraints: BoxConstraints(minHeight: compact ? 44 : 56),
              padding: EdgeInsets.symmetric(
                horizontal: 4,
                vertical: compact ? 4 : 7,
              ),
              decoration: BoxDecoration(
                color: selected
                    ? colors.primary.withValues(alpha: .08)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(27),
                // Reserve the same inset when selection moves to a shorter
                // label, including multiline labels at accessibility sizes.
                border: Border.all(
                  color: selected
                      ? Colors.white.withValues(alpha: .16)
                      : Colors.transparent,
                  width: .6,
                ),
                gradient: selected
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Colors.white.withValues(alpha: .12),
                          Colors.white.withValues(alpha: .03),
                        ],
                      )
                    : null,
              ),
              child: Flex(
                direction: compact ? Axis.horizontal : Axis.vertical,
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: compact
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Icon(
                    icon,
                    size: compact ? 20 : 24,
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                  ),
                  SizedBox(height: compact ? 0 : 3, width: compact ? 6 : 0),
                  compact ? Flexible(child: caption) : caption,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
