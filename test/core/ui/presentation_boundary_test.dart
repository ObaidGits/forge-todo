import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/forge_presentation_boundary.dart';

/// Property 8: Architectural boundary preservation (`UXR-CMP-001`, `UXR-QA-007`).
///
/// **Validates: Requirements 7.1** (`UXR-CMP-001`, `UXR-QA-007`)
///
/// The shared Forge Foundry presentation components consume immutable view
/// state and emit typed intents; they never access database tables, network
/// adapters, secure storage, or platform plugins directly, and they own no
/// controllers / externally-shared focus nodes / repositories. The Forge repo
/// proves architectural invariants with static source scans (the established
/// `forge_token_lint` convention), so this property is proven by enumerating
/// every shared-presentation source file and asserting each one stays inside
/// the boundary. The property is universally quantified over all discovered
/// component/motif files, so a single new component that reaches past the
/// boundary fails the property immediately.
void main() {
  final String repoRoot = Directory.current.path;

  // The shared presentation layers named by the design's "Presentation
  // boundary" section and task 3.9: the component library and the brand motifs.
  final List<String> scanRoots = <String>[
    '$repoRoot/lib/core/ui/components',
    '$repoRoot/lib/core/ui/motifs',
  ];

  ForgePresentationBoundaryScanner scanner() =>
      ForgePresentationBoundaryScanner(
        repoRoot: repoRoot,
        scanRoots: scanRoots,
      );

  test('scan covers every shared presentation component and motif source', () {
    final List<String> scanned = scanner().scannedPaths();

    // Guard against the scanner silently covering nothing (e.g. a wrong root):
    // the named components and motifs from design.md MUST all be present.
    const List<String> expected = <String>[
      'lib/core/ui/components/action_row.dart',
      'lib/core/ui/components/capability_banner.dart',
      'lib/core/ui/components/date_time_field.dart',
      'lib/core/ui/components/destructive_preview.dart',
      'lib/core/ui/components/filter_bar.dart',
      'lib/core/ui/components/presentation_contracts.dart',
      'lib/core/ui/components/progress_view.dart',
      'lib/core/ui/components/recurrence_editor.dart',
      'lib/core/ui/components/section.dart',
      'lib/core/ui/components/state_view.dart',
      'lib/core/ui/components/status_indicator.dart',
      'lib/core/ui/components/undo_notice.dart',
      'lib/core/ui/motifs/forge_ember.dart',
      'lib/core/ui/motifs/forge_horizon.dart',
      'lib/core/ui/motifs/forge_layered_clarity.dart',
      'lib/core/ui/motifs/forge_threadline.dart',
    ];
    for (final String path in expected) {
      expect(
        scanned,
        contains(path),
        reason:
            'Boundary scan must cover $path (design-named component/motif).',
      );
    }
    expect(
      scanned.length,
      greaterThanOrEqualTo(expected.length),
      reason: 'Boundary scan should cover at least the design-named sources.',
    );
  });

  test('every shared presentation component preserves the architectural boundary '
      '(no persistence/network/secure-storage/plugin/state/routing/app-layer '
      'imports and no controller/repository/DB/client handle fields)', () {
    final ForgePresentationBoundaryScanner s = scanner();
    final List<BoundaryViolation> violations = s.scan();

    // Enumerate the property per-file: for EVERY scanned component file, the
    // set of boundary violations for that file must be empty.
    final Map<String, List<BoundaryViolation>> byFile =
        <String, List<BoundaryViolation>>{};
    for (final BoundaryViolation v in violations) {
      (byFile[v.path] ??= <BoundaryViolation>[]).add(v);
    }

    expect(
      violations,
      isEmpty,
      reason:
          'Property 8 (Architectural boundary preservation) violated. Shared '
          'presentation components must consume immutable view state and emit '
          'typed intents only; they must not import persistence (Drift/'
          'sqlite3/crypto), network (http/Supabase), secure storage, platform '
          'plugins, state-management (Riverpod), routing (go_router), or app '
          'application/infrastructure/data/repository/feature layers, and must '
          'declare no controller/repository/DB/client/storage handle field '
          '(UXR-CMP-001, UXR-QA-007):\n'
          '${violations.map((BoundaryViolation v) => '  $v').join('\n')}',
    );
  });

  group('scanner correctly detects boundary breaches (guards the guard)', () {
    test('flags each forbidden import category', () {
      final Directory temp = Directory.systemTemp.createTempSync('pres_bnd');
      addTearDown(() => temp.deleteSync(recursive: true));
      File('${temp.path}/bad.dart').writeAsStringSync('''
import 'package:flutter/material.dart';            // allowed
import 'package:forge/core/ui/forge_tokens.dart';  // allowed (design tokens)
import 'package:forge/core/domain/local_date.dart';// allowed (domain value)
import 'dart:async';                                // allowed
import 'package:drift/drift.dart';                  // persistence
import 'package:http/http.dart';                    // network
import 'package:flutter_secure_storage/flutter_secure_storage.dart'; // secure
import 'package:path_provider/path_provider.dart';  // plugin
import 'package:flutter_riverpod/flutter_riverpod.dart'; // state mgmt
import 'package:go_router/go_router.dart';          // routing
import 'dart:io';                                   // platform io
import 'package:forge/features/tasks/task_repository.dart'; // app layer
''');

      final ForgePresentationBoundaryScanner lint =
          ForgePresentationBoundaryScanner(
            repoRoot: temp.path,
            scanRoots: <String>[temp.path],
          );
      final Set<BoundaryViolationKind> kinds = lint
          .scan()
          .map((BoundaryViolation v) => v.kind)
          .toSet();

      expect(
        kinds,
        containsAll(<BoundaryViolationKind>{
          BoundaryViolationKind.persistence,
          BoundaryViolationKind.network,
          BoundaryViolationKind.secureStorage,
          BoundaryViolationKind.plugin,
          BoundaryViolationKind.stateManagement,
          BoundaryViolationKind.routing,
          BoundaryViolationKind.platformIo,
          BoundaryViolationKind.appLayer,
        }),
      );
    });

    test('flags controller/repository/DB handle fields', () {
      final Directory temp = Directory.systemTemp.createTempSync('pres_hdl');
      addTearDown(() => temp.deleteSync(recursive: true));
      File('${temp.path}/handles.dart').writeAsStringSync('''
class BadWidget {
  final TextEditingController controller;
  final TaskRepository repository;
  final AppDatabase database;
  final String title; // allowed value field
}
''');
      final ForgePresentationBoundaryScanner lint =
          ForgePresentationBoundaryScanner(
            repoRoot: temp.path,
            scanRoots: <String>[temp.path],
          );
      final List<String> details = lint
          .scan()
          .map((BoundaryViolation v) => v.detail)
          .toList();
      expect(details, containsAll(<String>['TextEditingController']));
      expect(details.any((String d) => d.endsWith('Repository')), isTrue);
      expect(details.any((String d) => d.endsWith('Database')), isTrue);
    });

    test('does not flag allowed imports, comments, or method params', () {
      final Directory temp = Directory.systemTemp.createTempSync('pres_ok');
      addTearDown(() => temp.deleteSync(recursive: true));
      File('${temp.path}/good.dart').writeAsStringSync('''
// import 'package:drift/drift.dart'; -- commented out, must be ignored
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/domain/local_date.dart';

/// Mentions package:http in a doc comment which must be ignored.
class Ok {
  final String label; // value fields are fine
  KeyEventResult onKey(FocusNode node) => KeyEventResult.ignored; // param ok
}
''');
      final ForgePresentationBoundaryScanner lint =
          ForgePresentationBoundaryScanner(
            repoRoot: temp.path,
            scanRoots: <String>[temp.path],
          );
      expect(lint.scan(), isEmpty);
    });
  });
}
