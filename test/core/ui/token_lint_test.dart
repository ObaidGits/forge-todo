import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/forge_token_lint.dart';

/// Token-discipline guard (`UXR-TKN-001`).
///
/// Enforces that feature **presentation** code introduces no raw color /
/// spacing / radius / duration / elevation / shadow literals, consuming the
/// typed Forge Foundry tokens instead. Because the redesign migrates surfaces
/// tranche by tranche, a fixed [_baseline] grandfathers the raw literals that
/// exist today; each entry is burned down by its owning migration task, and
/// this guard fails the moment a *new* raw literal appears (in any file) or a
/// grandfathered file gains more literals than recorded.
void main() {
  // Repository-relative presentation files with known pre-existing raw literals
  // and the count of literals each still contains. Migration tasks (Tranches
  // A/B/C) reduce these to zero; when a file reaches zero it MUST be removed
  // from the baseline (enforced by the stale-entry check below).
  const Map<String, int> baseline = <String, int>{
    'lib/features/focus/presentation/focus_providers.dart': 1,
    'lib/features/tasks/presentation/task_list_screen.dart': 1,
  };

  test('feature presentation code introduces no new raw design literals', () {
    final String repoRoot = _repoRoot();
    final ForgeTokenLint lint = ForgeTokenLint(
      repoRoot: repoRoot,
      scanRoots: <String>['$repoRoot/lib/features'],
    );

    // The token registry lives in lib/core/ui and is the ONLY place literals
    // are allowed; design literals are a presentation concern, so the guard is
    // scoped to feature presentation code (domain/application/infrastructure
    // carry legitimate business durations/values, not design tokens).
    final List<TokenLiteralViolation> presentation = lint
        .scan()
        .where((TokenLiteralViolation v) => v.path.contains('/presentation/'))
        .toList();

    final Map<String, int> countsByPath = <String, int>{};
    for (final TokenLiteralViolation v in presentation) {
      countsByPath[v.path] = (countsByPath[v.path] ?? 0) + 1;
    }

    // 1) New raw literals: any violation in a file not in the baseline, or a
    //    baselined file that now exceeds its recorded count.
    final List<TokenLiteralViolation> newViolations = presentation.where((
      TokenLiteralViolation v,
    ) {
      final int? allowed = baseline[v.path];
      if (allowed == null) {
        return true; // clean/migrated file must stay clean
      }
      return countsByPath[v.path]! > allowed; // file gained new literals
    }).toList();

    expect(
      newViolations,
      isEmpty,
      reason:
          'New raw design literal(s) found in feature presentation code. '
          'Use the typed Forge Foundry tokens (ForgeSpacing/ForgeRadii/'
          'ForgeElevation/ForgeDurations/ForgeMotionToken/ForgeSemanticColors) '
          'instead of raw literals (UXR-TKN-001):\n'
          '${newViolations.join('\n')}',
    );

    // 2) Stale baseline entries: a file that no longer has any literal MUST be
    //    removed from the baseline so the ratchet keeps tightening.
    final Iterable<String> stale = baseline.keys.where(
      (String path) => (countsByPath[path] ?? 0) == 0,
    );
    expect(
      stale,
      isEmpty,
      reason:
          'These files no longer contain raw literals; remove them from the '
          'token-lint baseline in token_lint_test.dart:\n${stale.join('\n')}',
    );
  });

  test('scanner strips comments and strings before matching', () {
    // Guards the guard: literals mentioned in comments or string contents are
    // NOT flagged, but real code literals are.
    final Directory temp = Directory.systemTemp.createTempSync('token_lint');
    addTearDown(() => temp.deleteSync(recursive: true));
    final Directory pres = Directory('${temp.path}/presentation')
      ..createSync(recursive: true);

    File('${pres.path}/comment_and_string.dart').writeAsStringSync('''
// Color(0xFF0000FF) mentioned in a comment must be ignored.
const String doc = 'BorderRadius.circular(8) inside a string is ignored';
/* elevation: 4 in a block comment is ignored */
const double ok = 1;
''');
    File('${pres.path}/real_literal.dart').writeAsStringSync('''
import 'package:flutter/material.dart';
const Color bad = Color(0xFFABCDEF);
''');

    final ForgeTokenLint lint = ForgeTokenLint(
      repoRoot: temp.path,
      scanRoots: <String>[temp.path],
    );
    final List<TokenLiteralViolation> found = lint.scan();

    expect(found, hasLength(1));
    expect(found.single.kind, TokenLiteralKind.color);
    expect(found.single.path, contains('real_literal.dart'));
  });

  test('scanner detects every forbidden literal category', () {
    final Directory temp = Directory.systemTemp.createTempSync(
      'token_lint_cat',
    );
    addTearDown(() => temp.deleteSync(recursive: true));
    File('${temp.path}/all.dart').writeAsStringSync('''
import 'package:flutter/material.dart';
final c = Colors.red;
final s = const SizedBox(height: 12);
final r = BorderRadius.circular(8);
final d = const Duration(milliseconds: 200);
const e = Card(elevation: 3);
final sh = const BoxShadow();
''');
    final ForgeTokenLint lint = ForgeTokenLint(
      repoRoot: temp.path,
      scanRoots: <String>[temp.path],
    );
    final Set<TokenLiteralKind> kinds = lint
        .scan()
        .map((TokenLiteralViolation v) => v.kind)
        .toSet();
    expect(kinds, <TokenLiteralKind>{
      TokenLiteralKind.color,
      TokenLiteralKind.spacing,
      TokenLiteralKind.radius,
      TokenLiteralKind.duration,
      TokenLiteralKind.elevation,
      TokenLiteralKind.shadow,
    });
  });
}

String _repoRoot() {
  // The test runs with the package root as the current directory.
  return Directory.current.path;
}
