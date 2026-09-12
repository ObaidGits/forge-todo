import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/app/composition_root.dart';
import 'package:forge/app/routing/app_router.dart';
import 'package:forge/config/app_config.dart';
import 'package:forge/core/ui/forge_keyboard_capability.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

final class ForgeApp extends StatefulWidget {
  const ForgeApp({
    required this.config,
    this.router,
    this.initialLocation,
    this.onWidgetLink,
    super.key,
  });

  final AppConfig config;
  final GoRouter? router;

  /// Initial route used only when [ForgeApp] owns the router (i.e. [router] is
  /// null). The composition root passes `/onboarding` on a genuine first launch
  /// so the retained first-run flow is presented (`UXR-SCR-010`). When a router
  /// is supplied externally this is ignored (that router carries its own).
  final String? initialLocation;

  /// Resolves an inbound widget deep link to a route (and starts its command).
  /// Only used when [ForgeApp] owns the router. Without it a widget tap would
  /// fall through to the invalid-link page, which is what shipped.
  final WidgetLinkRoute? onWidgetLink;

  @override
  State<ForgeApp> createState() => _ForgeAppState();
}

final class _ForgeAppState extends State<ForgeApp> {
  late GoRouter _router;
  late bool _ownsRouter;

  @override
  void initState() {
    super.initState();
    _setRouter(widget.router);
  }

  @override
  void didUpdateWidget(covariant ForgeApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.router != widget.router) {
      if (_ownsRouter) {
        _router.dispose();
      }
      _setRouter(widget.router);
    }
  }

  void _setRouter(GoRouter? router) {
    _ownsRouter = router == null;
    _router =
        router ??
        createForgeRouter(
          initialLocation: widget.initialLocation ?? '/today',
          onWidgetLink: widget.onWidgetLink,
        );
  }

  @override
  void dispose() {
    if (_ownsRouter) {
      _router.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ForgeCompositionRoot(
      config: widget.config,
      // `themeMode` is bound to the device-local theme preference (`G1`), which
      // defaults to dark. Changing it in Settings > Experience re-themes the
      // whole routed app on the next frame.
      child: Consumer(
        builder: (BuildContext context, WidgetRef ref, _) => MaterialApp.router(
          debugShowCheckedModeBanner:
              widget.config.environment != ForgeEnvironment.production,
          restorationScopeId: 'forgeApp',
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          onGenerateTitle: (BuildContext context) =>
              AppLocalizations.of(context).appName,
          theme: ForgeTheme.light(),
          darkTheme: ForgeTheme.dark(),
          highContrastTheme: ForgeTheme.light(highContrast: true),
          highContrastDarkTheme: ForgeTheme.dark(highContrast: true),
          themeMode: ref.watch(forgeThemeModeProvider),
          routerConfig: _router,
          // Publishes physical-keyboard availability to every routed surface, so
          // keyboard-only affordances (the command palette, the shortcuts
          // cheatsheet, chord hints) are advertised only where they can be used.
          // The shortcuts themselves stay bound on every platform.
          builder: (BuildContext context, Widget? child) =>
              ForgeKeyboardCapabilityScope(
                child: child ?? const SizedBox.shrink(),
              ),
        ),
      ),
    );
  }
}
