import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_strings.dart';
import '../../core/runtime/api_studio_feature.dart';
import '../../core/runtime/api_studio_runtime.dart';
import '../../services/di_service.dart';
import '../../theme/api_inspector_theme.dart';
import '../../theme/api_inspector_theme_data.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/dimensions.dart';
import 'file_explorer_screen.dart';
import 'inspector_list_screen.dart';
import 'performance_inspector_screen.dart';

/// Unified API Studio container screen.
///
/// Hosts the existing [InspectorListScreen] (API Logs), [PerformanceInspectorScreen]
/// and [FileExplorerScreen] behind a single floating bottom navigation bar,
/// so that host applications only need a single entry point —
/// `ApiStudio.showNavigation(context)` — instead of pushing each feature
/// screen separately.
///
/// API Logs is always shown. Performance and Files are add-ons that only get
/// a tab when enabled via `ApiStudio.initialize(features: ...)`; with no
/// add-ons the bottom bar is hidden entirely.
///
/// Tabs are built the first time they are opened and then kept alive via
/// [IndexedStack], so opening API Studio never pays for tabs you don't use.
class ApiStudioNavigationScreen extends StatefulWidget {
  final int initialIndex;

  const ApiStudioNavigationScreen({super.key, this.initialIndex = 0});

  static Route<void> route({int initialIndex = 0}) {
    return PageRouteBuilder<void>(
      pageBuilder: (_, __, ___) =>
          ApiStudioNavigationScreen(initialIndex: initialIndex),
      transitionsBuilder: (_, animation, __, child) =>
          FadeTransition(opacity: animation, child: child),
      transitionDuration: const Duration(milliseconds: 250),
    );
  }

  @override
  State<ApiStudioNavigationScreen> createState() =>
      _ApiStudioNavigationScreenState();
}

class _ApiStudioNavigationScreenState extends State<ApiStudioNavigationScreen> {
  late final List<_NavTab> _tabs = [
    _kLogsTab,
    if (ApiStudioRuntime.features.contains(ApiStudioFeature.performance))
      _kPerformanceTab,
    if (ApiStudioRuntime.features.contains(ApiStudioFeature.fileExplorer) &&
        !ApiStudioRuntime.isEndUser)
      _kFilesTab,
  ];

  late int _selectedIndex = _initialTab();
  late final List<bool> _built =
      List.generate(_tabs.length, (i) => i == _selectedIndex);

  /// Maps the public 0/1/2 index to a visible tab, falling back to Logs.
  int _initialTab() {
    const legacy = [_TabId.logs, _TabId.performance, _TabId.files];
    final requested = widget.initialIndex;
    if (requested < 0 || requested >= legacy.length) return 0;
    final index = _tabs.indexWhere((t) => t.id == legacy[requested]);
    return index < 0 ? 0 : index;
  }

  void _onTabSelected(int index) {
    if (index == _selectedIndex) return;
    setState(() {
      _selectedIndex = index;
      _built[index] = true;
    });
  }

  Future<void> _openDashboard() async {
    final opened = await launchUrl(
      Uri.parse(AppStrings.dashboardUrl),
      mode: LaunchMode.externalApplication,
    ).catchError((_) => false);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(AppStrings.dashboardOpenFailed)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ApiStudioRuntime.enabled || !DiService.isInitialized) {
      return const Scaffold(
        body: Center(child: Text(AppStrings.apiStudioDisabled)),
      );
    }
    final theme = ApiInspectorTheme.of(context);

    return Scaffold(
      backgroundColor: theme.backgroundColor,
      body: IndexedStack(
        index: _selectedIndex,
        children: [
          for (var i = 0; i < _tabs.length; i++)
            _built[i]
                ? RepaintBoundary(child: _tabs[i].build())
                : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: RepaintBoundary(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!ApiStudioRuntime.isEndUser)
              _DashboardStrip(theme: theme, onTap: _openDashboard),
            if (_tabs.length > 1) ...[
              const SizedBox(height: Dimensions.sm),
              _FloatingBottomNav(
                theme: theme,
                tabs: _tabs,
                selectedIndex: _selectedIndex,
                onTabSelected: _onTabSelected,
              ),
            ] else
              const SafeArea(top: false, child: SizedBox(height: 4)),
          ],
        ),
      ),
    );
  }
}

class _DashboardStrip extends StatelessWidget {
  final ApiInspectorThemeData theme;
  final VoidCallback onTap;

  const _DashboardStrip({required this.theme, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Dimensions.xl),
      child: Material(
        color: theme.primaryColor.withValues(alpha: theme.isDark ? 0.16 : 0.1),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Dimensions.radiusLg),
          side: BorderSide(
            color: theme.primaryColor.withValues(alpha: 0.3),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('apiStudioDashboardStrip'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Dimensions.md,
              vertical: Dimensions.sm,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.cloud_outlined,
                  size: Dimensions.iconLg,
                  color: theme.primaryColor,
                ),
                const SizedBox(width: Dimensions.md),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        AppStrings.dashboardTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.titleMedium.copyWith(
                          color: theme.textPrimaryColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        AppStrings.dashboardSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodySmall.copyWith(
                          color: theme.textSecondaryColor,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Dimensions.sm),
                Icon(
                  Icons.open_in_new_rounded,
                  size: Dimensions.iconSm,
                  color: theme.primaryColor,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _TabId { logs, performance, files }

class _NavTab {
  final _TabId id;
  final IconData icon;
  final String label;
  final Widget Function() build;

  const _NavTab({
    required this.id,
    required this.icon,
    required this.label,
    required this.build,
  });
}

Widget _logs() => const InspectorListScreen();
Widget _performance() => const PerformanceInspectorScreen();
Widget _files() => const FileExplorerScreen();

const _kLogsTab = _NavTab(
    id: _TabId.logs,
    icon: Icons.radar_rounded,
    label: AppStrings.navLogs,
    build: _logs);
const _kPerformanceTab = _NavTab(
    id: _TabId.performance,
    icon: Icons.speed_rounded,
    label: AppStrings.navPerformance,
    build: _performance);
const _kFilesTab = _NavTab(
    id: _TabId.files,
    icon: Icons.folder_rounded,
    label: AppStrings.navFiles,
    build: _files);

/// A floating, rounded bottom navigation bar.
///
/// Only the selection indicator/icon/label animate on tab change (subtle,
/// fast, GPU-cheap) — the bar container itself never moves, and the active
/// feature screen swaps instantly via [IndexedStack] with no expensive
/// content transition.
class _FloatingBottomNav extends StatelessWidget {
  final ApiInspectorThemeData theme;
  final List<_NavTab> tabs;
  final int selectedIndex;
  final ValueChanged<int> onTabSelected;

  const _FloatingBottomNav({
    required this.theme,
    required this.tabs,
    required this.selectedIndex,
    required this.onTabSelected,
  });

  double _indicatorAlignmentX(int index, int count) {
    if (count <= 1) return 0;
    return -1 + (2 * index) / (count - 1);
  }

  @override
  Widget build(BuildContext context) {
    final shadowColor = theme.primaryColor.withValues(alpha: 0.5);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Dimensions.xl),
        child: Material(
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Dimensions.radiusFull),
          ),
          color: Colors.transparent,
          child: Container(
            height: Dimensions.tabBarHeight,
            decoration: BoxDecoration(
              color: theme.cardColor,
              borderRadius: BorderRadius.circular(Dimensions.radiusFull),
              border: Border.all(color: theme.borderColor, width: 1),
              boxShadow: [
                BoxShadow(
                  color: shadowColor,
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final itemWidth = constraints.maxWidth / tabs.length;
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    AnimatedAlign(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment(
                        _indicatorAlignmentX(selectedIndex, tabs.length),
                        0,
                      ),
                      child: Container(
                        width: itemWidth,
                        height: double.infinity,
                        padding: const EdgeInsets.all(4),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: theme.primaryColor.withValues(alpha: 0.2),
                            borderRadius:
                                BorderRadius.circular(Dimensions.radiusFull),
                          ),
                        ),
                      ),
                    ),
                    Row(
                      children: List.generate(tabs.length, (index) {
                        final tab = tabs[index];
                        final selected = index == selectedIndex;
                        final color = selected
                            ? theme.primaryColor
                            : theme.textSecondaryColor;
                        return Expanded(
                          child: InkWell(
                            borderRadius:
                                BorderRadius.circular(Dimensions.radiusFull),
                            onTap: () => onTabSelected(index),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AnimatedScale(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOutCubic,
                                  scale: selected ? 1.0 : 0.9,
                                  child: Icon(
                                    tab.icon,
                                    size: Dimensions.iconMd,
                                    color: color,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOutCubic,
                                  style: AppTextStyles.labelSmall.copyWith(
                                    color: color,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    fontSize: selected ? 11.5 : 10,
                                  ),
                                  child: Text(tab.label),
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
