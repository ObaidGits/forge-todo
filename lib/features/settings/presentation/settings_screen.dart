import 'package:flutter/material.dart';
import 'package:forge/app/capture/global_capture_shortcut_settings.dart';
import 'package:forge/app/desktop/presentation/desktop_preferences_section.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_keyboard_capability.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/settings/presentation/appearance_settings_tiles.dart';
import 'package:forge/features/settings/presentation/developer_options_section.dart';
import 'package:forge/features/settings/presentation/keyboard_shortcuts_setting_tile.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The Settings hub migrated to the Forge Foundry composed anatomy
/// (`UXR-SCR-008`, `UXR-SCR-009`, `UXR-STA-006`).
///
/// Settings is the calm, keyboard-operable index into the app's management
/// surfaces (R-GEN-002 host surface), and the one place the two device-local
/// appearance preferences are controlled: **Theme** (Light / Dark / System,
/// `G1`) and **Visual intensity** (Calm / Forge, `G2`), both in the
/// **Experience** category. The redesign presents it as **searchable
/// categories** (design "Settings routes" contract): a heading, a search field
/// that filters the visible rows, and the entries grouped into the four
/// configuration domains the contract names — **Experience**, **Privacy &
/// security**, **Your data**, and **Capabilities** — plus an About footer. Each
/// category is a shared [Section] (labelled region + semantic header); when a
/// search matches nothing the shared [StateView] renders an honest no-match
/// state rather than a blank list (`UXR-SCR-009`).
///
/// Following the compact **list → detail** contract, every row opens a focused
/// dedicated route; destructive and sensitive flows (App lock/PIN, Backup &
/// recovery replace/purge/wipe, Account & sync sign-out/delete) stay in their
/// own focused surfaces (owned by the security/backup/sync features and
/// migration tasks 10.4/10.5) rather than firing inline, so a destructive
/// action never sits one tap away in the index.
///
/// Locked/maintenance gating (`UXR-STA-006`) is enforced by the shell gate that
/// wraps every route; this hub never bypasses it and preserves the app-lock/PIN
/// affordance exactly as before via the injected [appLockTile]. The security
/// and sync features own their own tiles and are injected here as composition
/// slots so this screen never imports another feature's presentation
/// (design.md §4/§17). Every row carries an accessible name and meets the
/// minimum touch-target size (NFR-A11Y-001), and all values come from the typed
/// Foundry tokens (`UXR-TKN-001`).
final class SettingsScreen extends StatefulWidget {
  const SettingsScreen({this.appLockTile, this.accountSyncTile, super.key});

  /// The optional app-lock (PIN) tile, injected by the composition root so the
  /// Settings hub surfaces the security feature's PIN affordance without a
  /// cross-feature presentation import (R-SEC-006); null in isolation.
  final Widget? appLockTile;

  /// The optional Account & sync tile, injected by the composition root so the
  /// Settings hub surfaces the sync feature's affordance without a cross-feature
  /// presentation import (R-SYNC-001); null in isolation (and in the default
  /// local-first build where sync is disabled).
  final Widget? accountSyncTile;

  /// The user-facing app version shown in the About row.
  static const String appVersion = '0.1.0';

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value.trim().toLowerCase());
  }

  void _clearQuery() {
    _search.clear();
    _onQueryChanged('');
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final List<_SettingsCategory> categories = _categories(
      l10n,
      keyboardAvailable: ForgeKeyboardCapability.of(context),
    );

    // Filter each category's items against the query; a category is shown only
    // when at least one of its items matches (or the query is empty).
    final List<_SettingsCategory> visible = <_SettingsCategory>[
      for (final _SettingsCategory category in categories)
        if (category.matching(_query) case final List<_SettingsItem> items
            when items.isNotEmpty)
          category.withItems(items),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SettingsHeader(
          controller: _search,
          onChanged: _onQueryChanged,
          onClear: _query.isEmpty ? null : _clearQuery,
        ),
        const Divider(height: 1),
        Expanded(
          child: visible.isEmpty
              ? StateView(
                  autofocus: false,
                  state: StateViewState(
                    kind: StateViewKind.empty,
                    title: l10n.settingsNoMatchTitle,
                    explanation: l10n.settingsNoMatchBody(_search.text.trim()),
                    secondaryActionLabel: l10n.settingsSearchClear,
                  ),
                  intents: _ClearSearchIntents(_clearQuery),
                )
              : FocusTraversalGroup(
                  child: ListView.separated(
                    restorationId: 'content-settings',
                    padding: const EdgeInsets.symmetric(
                      horizontal: ForgeSpacing.md,
                      vertical: ForgeSpacing.sm,
                    ),
                    itemCount: visible.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: ForgeSpacing.md),
                    itemBuilder: (BuildContext context, int index) {
                      final _SettingsCategory category = visible[index];
                      return Section(
                        state: SectionViewState(title: category.title),
                        intents: const _InertSectionIntents(),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            for (final _SettingsItem item in category.items)
                              item.builder(context),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  /// Builds the four configuration categories the design contract names, plus
  /// the About footer. Each item carries the already-localized search terms it
  /// matches so the search field can filter rows without the items needing to
  /// know about the query.
  List<_SettingsCategory> _categories(
    AppLocalizations l10n, {
    required bool keyboardAvailable,
  }) {
    final bool desktop = isDesktopPlatform;
    return <_SettingsCategory>[
      // Experience — how Forge looks and responds to the user.
      _SettingsCategory(
        title: l10n.settingsCategoryExperience,
        items: <_SettingsItem>[
          // Theme: Light / Dark / System (`G1`). Device-local, never synced.
          _SettingsItem(
            terms: <String>[
              l10n.settingsTheme,
              l10n.settingsThemeSubtitle,
              'theme',
              'dark',
              'light',
              'appearance',
              'system',
            ],
            builder: (_) => const ThemeModeSettingTile(),
          ),
          // Visual intensity: Calm / Forge (`G2`). Device-local, never synced.
          _SettingsItem(
            terms: <String>[
              l10n.settingsIntensity,
              l10n.settingsIntensitySubtitle,
              'intensity',
              'calm',
              'glow',
              'ember',
              'motion',
              'animation',
              'appearance',
            ],
            builder: (_) => const VisualIntensitySettingTile(),
          ),
          // Reassigning a chord is only actionable with a keyboard to press it
          // on; the tile's own capture dialog waits for a key combination that a
          // touch-only device can never produce.
          if (keyboardAvailable)
            _SettingsItem(
              terms: <String>[
                l10n.captureShortcutSettingsTitle,
                'shortcut',
                'keyboard',
                'quick capture',
              ],
              builder: (_) => const GlobalCaptureShortcutSettingTile(),
            ),
          // The shortcut REFERENCE, unlike reassignment, is shown on every
          // device. It moved here from the app bar, where it held a permanent
          // top-bar slot on every screen and was hidden on touch — which left the
          // shortcuts documented nowhere for phone users, even though a keyboard
          // can be attached at any time and the keys stay bound regardless.
          _SettingsItem(
            terms: <String>[
              l10n.actionShowShortcuts,
              l10n.settingsShortcutsSubtitle,
              'shortcuts',
              'keyboard',
              'keys',
              'hotkey',
              'cheatsheet',
            ],
            builder: (_) => const KeyboardShortcutsSettingTile(),
          ),
          _SettingsItem(
            terms: <String>[l10n.settingsSearch, l10n.settingsSearchSubtitle],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.search,
              title: l10n.settingsSearch,
              subtitle: l10n.settingsSearchSubtitle,
              onTap: () => context.go('/search'),
            ),
          ),
          if (desktop)
            _SettingsItem(
              terms: <String>[
                l10n.settingsSectionDesktop,
                'desktop',
                'widget',
                'tray',
                'close',
                'startup',
                'opacity',
              ],
              builder: (_) => const DesktopPreferencesSection(),
            ),
          // Widgets now have their own destination. This entry is the signpost
          // to it: a searchable tile, not the feature itself. The previous
          // in-Settings section could describe the widgets but never show whether
          // they were actually working, which is the only question a user has.
          _SettingsItem(
            terms: <String>[
              l10n.widgetsTitle,
              'widget',
              'widgets',
              'home screen',
              'homescreen',
              'desktop',
              'sticky',
            ],
            builder: (_) => ListTile(
              key: const Key('settings-widgets-tile'),
              leading: const Icon(Icons.widgets_outlined),
              title: Text(l10n.widgetsTitle),
              subtitle: Text(l10n.widgetsIntroBody),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('/widgets'),
            ),
          ),
          // Developer options. Deliberately in the same searchable list as every
          // other preference rather than behind a hidden gesture: someone asked
          // to help debug a problem has to be able to FIND it, and the switch
          // only changes what is displayed.
          _SettingsItem(
            terms: <String>[
              kDeveloperOptionsSectionTitle,
              'developer',
              'diagnostics',
              'debug',
              'logs',
              'technical',
              'error code',
            ],
            builder: (_) => const DeveloperOptionsSection(),
          ),
        ],
      ),
      // Privacy & security — the app lock and the local-first data promise.
      _SettingsCategory(
        title: l10n.settingsCategoryPrivacy,
        items: <_SettingsItem>[
          if (widget.appLockTile != null)
            _SettingsItem(
              terms: <String>[
                l10n.settingsAppLock,
                'pin',
                'lock',
                'passcode',
                'privacy',
                'security',
              ],
              builder: (_) => widget.appLockTile!,
            ),
          _SettingsItem(
            terms: <String>[
              l10n.settingsLocalOnly,
              'privacy',
              'local',
              'device',
              'offline',
            ],
            builder: (BuildContext context) => _SettingsInfoRow(
              icon: Icons.shield_outlined,
              message: l10n.settingsLocalOnly,
            ),
          ),
        ],
      ),
      // Your data — the surfaces that manage stored records and their backups.
      _SettingsCategory(
        title: l10n.settingsSectionData,
        items: <_SettingsItem>[
          _SettingsItem(
            terms: <String>[
              l10n.settingsLifeAreas,
              l10n.settingsLifeAreasSubtitle,
              'areas',
              'organize',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.category_outlined,
              title: l10n.settingsLifeAreas,
              subtitle: l10n.settingsLifeAreasSubtitle,
              onTap: () => context.go('/settings/areas'),
            ),
          ),
          // Create sits above restore: a user arriving here for the first time
          // needs to make a backup before there is anything to restore, and the
          // Recovery Center is empty until they do.
          _SettingsItem(
            terms: <String>[
              l10n.backupExportSettingsTitle,
              l10n.backupExportSettingsSubtitle,
              'backup',
              'export',
              'save',
              'copy',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.save_outlined,
              title: l10n.backupExportSettingsTitle,
              subtitle: l10n.backupExportSettingsSubtitle,
              onTap: () => context.push('/backup-export'),
            ),
          ),
          _SettingsItem(
            terms: <String>[
              l10n.settingsBackup,
              l10n.settingsBackupSubtitle,
              'backup',
              'restore',
              'recovery',
              'export',
              'import',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.settings_backup_restore,
              title: l10n.settingsBackup,
              subtitle: l10n.settingsBackupSubtitle,
              onTap: () => context.push('/recovery'),
            ),
          ),
          // Deletion sits LAST in this category, after create and restore. A user
          // scanning the list reaches the recoverable actions first, and the
          // irreversible one is not adjacent to the button they came for.
          _SettingsItem(
            terms: <String>[
              l10n.settingsResetTitle,
              l10n.settingsResetSubtitle,
              'delete',
              'reset',
              'erase',
              'wipe',
              'remove',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.delete_forever_outlined,
              title: l10n.settingsResetTitle,
              subtitle: l10n.settingsResetSubtitle,
              onTap: () => context.push('/reset'),
            ),
          ),
          if (widget.accountSyncTile != null)
            _SettingsItem(
              terms: <String>['account', 'sync', 'google', 'cloud', 'sign in'],
              builder: (_) => widget.accountSyncTile!,
            ),
        ],
      ),
      // Capabilities — the optional feature surfaces reached from Settings.
      _SettingsCategory(
        title: l10n.settingsCategoryCapabilities,
        items: <_SettingsItem>[
          _SettingsItem(
            terms: <String>[
              l10n.settingsNotifications,
              l10n.settingsNotificationsSubtitle,
              'reminders',
              'notifications',
              'quiet hours',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.notifications_outlined,
              title: l10n.settingsNotifications,
              subtitle: l10n.settingsNotificationsSubtitle,
              onTap: () => context.push('/settings/notifications'),
            ),
          ),
          _SettingsItem(
            terms: <String>[
              l10n.settingsFitness,
              l10n.settingsFitnessSubtitle,
              'fitness',
              'workout',
              'weight',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.fitness_center_outlined,
              title: l10n.settingsFitness,
              subtitle: l10n.settingsFitnessSubtitle,
              onTap: () => context.push('/fitness'),
            ),
          ),
          _SettingsItem(
            terms: <String>[
              l10n.settingsInsights,
              l10n.settingsInsightsSubtitle,
              'insights',
              'trends',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.insights_outlined,
              title: l10n.settingsInsights,
              subtitle: l10n.settingsInsightsSubtitle,
              onTap: () => context.push('/insights'),
            ),
          ),
          _SettingsItem(
            terms: <String>[
              l10n.settingsDashboard,
              l10n.settingsDashboardSubtitle,
              'dashboard',
              'progress',
              'metrics',
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.dashboard_outlined,
              title: l10n.settingsDashboard,
              subtitle: l10n.settingsDashboardSubtitle,
              onTap: () => context.push('/dashboard'),
            ),
          ),
        ],
      ),
      // About footer.
      _SettingsCategory(
        title: l10n.settingsAbout,
        items: <_SettingsItem>[
          _SettingsItem(
            terms: <String>[
              l10n.appName,
              'about',
              'version',
              SettingsScreen.appVersion,
            ],
            builder: (BuildContext context) => _SettingsTile(
              icon: Icons.info_outline,
              title: l10n.appName,
              subtitle: l10n.settingsAboutVersion(SettingsScreen.appVersion),
            ),
          ),
        ],
      ),
    ];
  }
}

/// The composed heading: a focus-on-open semantic title and the category
/// search field (`UXR-SCR-008` searchable categories, `UXR-A11Y-003`).
final class _SettingsHeader extends StatelessWidget {
  const _SettingsHeader({
    required this.controller,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.sm,
        ForgeSpacing.md,
        ForgeSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Opening the route moves focus to its heading before its content
          // (`UXR-A11Y-003`, `UXR-SCR-001` (a)).
          ForgeHeadingFocus(
            debugLabel: 'settings-heading',
            child: Text(l10n.settingsTitle, style: theme.textTheme.titleLarge),
          ),
          const SizedBox(height: ForgeSpacing.sm),
          TextField(
            controller: controller,
            onChanged: onChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              labelText: l10n.settingsSearchLabel,
              hintText: l10n.settingsSearchLabel,
              prefixIcon: const Icon(Icons.search),
              suffixIcon: onClear == null
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: l10n.settingsSearchClear,
                      onPressed: onClear,
                    ),
              border: const OutlineInputBorder(),
            ),
          ),
        ],
      ),
    );
  }
}

/// A single settings row descriptor: the localized terms it matches plus the
/// builder that renders it.
@immutable
final class _SettingsItem {
  const _SettingsItem({required this.terms, required this.builder});

  /// Already-localized strings/keywords the search field matches against.
  final List<String> terms;

  /// Builds the row widget (a tile, an injected slot, or an info row).
  final WidgetBuilder builder;

  /// Whether this item matches the (lowercased, trimmed) [query].
  bool matches(String query) {
    if (query.isEmpty) {
      return true;
    }
    for (final String term in terms) {
      if (term.toLowerCase().contains(query)) {
        return true;
      }
    }
    return false;
  }
}

/// A named settings category grouping its rows.
@immutable
final class _SettingsCategory {
  const _SettingsCategory({required this.title, required this.items});

  final String title;
  final List<_SettingsItem> items;

  /// The subset of [items] matching [query] (all when the query is empty).
  List<_SettingsItem> matching(String query) => <_SettingsItem>[
    for (final _SettingsItem item in items)
      if (item.matches(query)) item,
  ];

  _SettingsCategory withItems(List<_SettingsItem> filtered) =>
      _SettingsCategory(title: title, items: filtered);
}

/// A tappable settings row: an icon, a title, an optional subtitle, and a
/// trailing chevron when it opens a detail route (list → detail contract).
final class _SettingsTile extends StatelessWidget {
  const _SettingsTile({
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        trailing: onTap == null ? null : const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}

/// A non-interactive informational row (icon + text + shape, never color
/// alone) used for the local-first data promise (`UXR-CMP-004`).
final class _SettingsInfoRow extends StatelessWidget {
  const _SettingsInfoRow({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ForgeSpacing.md,
        vertical: ForgeSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ExcludeSemantics(child: Icon(icon, color: colors.onSurfaceVariant)),
          const SizedBox(width: ForgeSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A [StateViewIntents] whose secondary action clears the settings search.
final class _ClearSearchIntents implements StateViewIntents {
  const _ClearSearchIntents(this.onClear);

  final VoidCallback onClear;

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() => onClear();
}

/// An inert [SectionIntents] for the static, non-collapsible category headers.
final class _InertSectionIntents implements SectionIntents {
  const _InertSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}
