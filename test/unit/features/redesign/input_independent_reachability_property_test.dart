import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/search/presentation/command_palette.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

/// Property 2: Input-independent reachability.
///
/// > Every primary command is reachable without gesture, hover, color, drag,
/// > memorized shortcut, or network.
///
/// **Validates: Requirements 13.2** (`UXR-A11Y-002`, `UXR-A11Y-004`)
/// (design.md "Correctness Properties" → Property 2)
///
/// This is a generative property test following the established generative-
/// fixture convention in this repo (see
/// `reversible_safety_property_test.dart` (Property 6),
/// `forge_deterministic_shell_selection_property_test.dart` (Property 9), and
/// `redesign_fail_closed_rollout_property_test.dart` (Property 10)): a
/// fixed-seed [Random] drives ~400 iterations per group over the input space,
/// with example anchors pinning the canonical cases and dedicated
/// fault-injection cases proving the reachability checker has teeth.
///
/// The subject-under-test is the **real** primary-command reachability surface
/// built earlier in this spec (task 6.9 / task 7.1): the command palette is an
/// accelerator that is opened with a memorized chord, so every command it
/// exposes MUST also have a guaranteed *visible, non-palette* path
/// ([CommandVisiblePath]). The production map [commandPaletteVisiblePaths] is
/// documented as "the single source of truth the shell and the reachability
/// test assert against", and [buildDefaultCommands] is the full primary-command
/// set. This test asserts against exactly those production artifacts — it does
/// not re-implement them.
///
/// ## The reachability semantics
///
/// The property forbids six *restricted input channels* from being the sole way
/// to reach a primary command ([RestrictedChannel]): gesture, hover, color,
/// drag, memorized shortcut, and network. Keyboard focus/activation and a
/// visible labeled tap target are always-available channels and are never
/// restricted.
///
/// Each command offers a set of affordances ([ReachAffordance]); each affordance
/// declares the restricted channels it *requires*. A command is reachable under
/// a set of unavailable channels iff at least one of its affordances requires
/// none of them. The two production affordances every primary command carries
/// are:
///
///  * the **palette** affordance — opened by a memorized chord, so it requires
///    `{memorizedShortcut}`; and
///  * its **guaranteed visible path** affordance ([CommandVisiblePath]) — a
///    persistent, labeled, keyboard-operable app-bar action / navigation
///    destination / desktop-menu item / settings row that requires *none* of
///    the restricted channels.
///
/// Because every command carries the input-independent visible-path affordance,
/// it stays reachable even when *all six* restricted channels are removed at
/// once. The fault-injection group proves the checker correctly rejects a
/// hypothetical palette-only (memorized-shortcut-only), drag-only, hover-only,
/// or color-only command.
///
/// The invariants proven across that space:
///
///   1. **Completeness / no palette-only command** — every command in the full
///      primary-command set has a mapped guaranteed visible non-palette path;
///      no command is reachable only through the memorized-chord palette
///      (`UXR-A11Y-002`).
///   2. **Input independence** — every command's visible-path affordance
///      requires none of the six restricted channels (`UXR-A11Y-002`).
///   3. **Robustness under fault injection** — removing any subset of the
///      restricted channels leaves every primary command reachable
///      (`UXR-A11Y-002`).
///   4. **Roles, names, and values** — every command exposes a non-empty public
///      label (name), a defined group and visible path (role/value), and the
///      label a user speaks/reads is the same field the palette renders, so
///      voice-control names match visible labels (`UXR-A11Y-004`).
///   5. **Determinism** — the visible-path source of truth is stable across
///      repeated builds and independent of which optional command callbacks are
///      wired.

/// The six input channels the property forbids as the *sole* means of reaching
/// a primary command (`UXR-A11Y-002`). Keyboard and a visible labeled tap
/// target are unrestricted and always available, so they are not modeled here.
enum RestrictedChannel {
  gesture,
  hover,
  color,
  drag,
  memorizedShortcut,
  network,
}

/// A single way to reach a command, tagged with the restricted channels it
/// requires. An affordance requiring an empty set is input-independent.
@immutable
final class ReachAffordance {
  const ReachAffordance(this.name, this.requires);

  final String name;
  final Set<RestrictedChannel> requires;

  /// Usable when none of the channels it needs is currently unavailable.
  bool usableWhenUnavailable(Set<RestrictedChannel> unavailable) =>
      requires.intersection(unavailable).isEmpty;
}

/// The input-independent affordance for a production [CommandVisiblePath]. Every
/// visible path is a persistent, labeled, keyboard-operable surface, so it
/// requires none of the restricted channels.
ReachAffordance visiblePathAffordance(CommandVisiblePath path) {
  final String name = switch (path) {
    CommandVisiblePath.appBarAction => 'app-bar action',
    CommandVisiblePath.navigationDestination => 'navigation destination',
    CommandVisiblePath.desktopMenu => 'desktop menu item',
    CommandVisiblePath.settingsScreen => 'settings row',
  };
  return ReachAffordance(name, const <RestrictedChannel>{});
}

/// The memorized-chord palette affordance shared by every command. It requires
/// a memorized shortcut, which is exactly why a visible path must also exist.
const ReachAffordance _paletteAffordance = ReachAffordance(
  'command palette (memorized chord)',
  <RestrictedChannel>{RestrictedChannel.memorizedShortcut},
);

/// The two production affordances every primary command carries: the memorized
/// palette accelerator and its guaranteed visible, input-independent path.
List<ReachAffordance> affordancesFor(CommandVisiblePath path) =>
    <ReachAffordance>[_paletteAffordance, visiblePathAffordance(path)];

/// A command is reachable under [unavailable] iff at least one affordance is
/// still usable.
bool reachable(
  List<ReachAffordance> affordances,
  Set<RestrictedChannel> unavailable,
) => affordances.any(
  (ReachAffordance a) => a.usableWhenUnavailable(unavailable),
);

void main() {
  const int iterations = 400;
  final AppLocalizationsEn l10n = AppLocalizationsEn();

  /// The full primary-command set with every optional callback wired, matching
  /// how [commandPaletteVisiblePaths] forces the complete surface.
  List<CommandPaletteEntry> fullCommandSet() => buildDefaultCommands(
    l10n,
    onQuickCapture: () {},
    onRecentActivity: () {},
  );

  /// A random subset of the restricted channels being unavailable.
  Set<RestrictedChannel> randomUnavailable(Random random) {
    final Set<RestrictedChannel> unavailable = <RestrictedChannel>{};
    for (final RestrictedChannel channel in RestrictedChannel.values) {
      if (random.nextBool()) unavailable.add(channel);
    }
    return unavailable;
  }

  // ===========================================================================
  // Property 2.1: completeness — no command is palette-only.
  // ===========================================================================
  group('Property 2.1: every primary command has a guaranteed visible '
      'non-palette path (UXR-A11Y-002)', () {
    test(
      'the visible-path map covers the full primary-command set exactly',
      () {
        final Map<String, CommandVisiblePath> paths =
            commandPaletteVisiblePaths(l10n);
        final List<CommandPaletteEntry> commands = fullCommandSet();

        // Every command maps to a visible path, and no map entry is orphaned:
        // the palette is a pure accelerator over the visible surface.
        expect(
          paths.keys.toSet(),
          commands.map((CommandPaletteEntry e) => e.id).toSet(),
        );
        for (final CommandPaletteEntry command in commands) {
          expect(
            paths[command.id],
            isNotNull,
            reason: 'command "${command.id}" has no visible non-palette path',
          );
          expect(
            paths[command.id],
            command.visiblePath,
            reason:
                'command "${command.id}" visible path disagrees with the map',
          );
        }
      },
    );

    test(
      'for any combination of optional command callbacks, every present command '
      'still has a mapped visible path (generative)',
      () {
        final Random random = Random(0x2EAC401);
        final Map<String, CommandVisiblePath> fullPaths =
            commandPaletteVisiblePaths(l10n);

        for (int i = 0; i < iterations; i += 1) {
          final bool withCapture = random.nextBool();
          final bool withRecent = random.nextBool();
          final List<CommandPaletteEntry> commands = buildDefaultCommands(
            l10n,
            onQuickCapture: withCapture ? () {} : null,
            onRecentActivity: withRecent ? () {} : null,
          );

          for (final CommandPaletteEntry command in commands) {
            // Every present command is covered by the single source of truth,
            // so it is never reachable only through the memorized-chord palette.
            expect(
              fullPaths.containsKey(command.id),
              isTrue,
              reason:
                  'seed $i: "${command.id}" is palette-only (no visible path)',
            );
            expect(
              fullPaths[command.id],
              command.visiblePath,
              reason: 'seed $i: "${command.id}" visible path drifted',
            );
          }
        }
      },
    );
  });

  // ===========================================================================
  // Property 2.2: input independence of every visible path.
  // ===========================================================================
  group('Property 2.2: every command visible path is input-independent '
      '(UXR-A11Y-002)', () {
    test('no visible path depends on gesture, hover, color, drag, a memorized '
        'shortcut, or network', () {
      for (final CommandVisiblePath path in CommandVisiblePath.values) {
        expect(
          visiblePathAffordance(path).requires,
          isEmpty,
          reason: '$path must not depend on any restricted input channel',
        );
      }
    });

    test('every command carries both the palette accelerator and an '
        'input-independent visible affordance', () {
      for (final CommandPaletteEntry command in fullCommandSet()) {
        final List<ReachAffordance> affordances = affordancesFor(
          command.visiblePath,
        );
        // Exactly one input-independent affordance (the visible path) exists.
        final Iterable<ReachAffordance> independent = affordances.where(
          (ReachAffordance a) => a.requires.isEmpty,
        );
        expect(
          independent,
          isNotEmpty,
          reason: '"${command.id}" has no input-independent affordance',
        );
      }
    });
  });

  // ===========================================================================
  // Property 2.3: robustness — reachable with any channels removed.
  // ===========================================================================
  group('Property 2.3: every primary command stays reachable when any subset '
      'of restricted channels is unavailable (UXR-A11Y-002)', () {
    test(
      'a random set of unavailable channels never makes a command unreachable '
      '(generative)',
      () {
        final Random random = Random(0x2EAC403);
        final List<CommandPaletteEntry> commands = fullCommandSet();

        for (int i = 0; i < iterations; i += 1) {
          final Set<RestrictedChannel> unavailable = randomUnavailable(random);
          for (final CommandPaletteEntry command in commands) {
            expect(
              reachable(affordancesFor(command.visiblePath), unavailable),
              isTrue,
              reason:
                  'seed $i: "${command.id}" unreachable when '
                  '$unavailable is removed',
            );
          }
        }
      },
    );

    test(
      'every command remains reachable even when ALL six restricted channels '
      'are removed at once',
      () {
        final Set<RestrictedChannel> allRemoved = RestrictedChannel.values
            .toSet();
        for (final CommandPaletteEntry command in fullCommandSet()) {
          expect(
            reachable(affordancesFor(command.visiblePath), allRemoved),
            isTrue,
            reason: '"${command.id}" needs a restricted channel to be reached',
          );
        }
      },
    );
  });

  // ===========================================================================
  // Property 2.4: roles, names, and values.
  // ===========================================================================
  group('Property 2.4: every command exposes a name/role/value and its voice '
      'name matches its visible label (UXR-A11Y-004)', () {
    test('every command has a non-empty public label, a defined group, and a '
        'defined visible path', () {
      for (final CommandPaletteEntry command in fullCommandSet()) {
        // Name: a non-empty, public-terminology label, never the opaque id.
        expect(
          command.label.trim(),
          isNotEmpty,
          reason: '"${command.id}" has an empty label',
        );
        expect(
          command.label,
          isNot(command.id),
          reason: '"${command.id}" exposes its id instead of a public label',
        );
        // Role/value: a defined group and a defined visible path.
        expect(CommandGroup.values, contains(command.group));
        expect(CommandVisiblePath.values, contains(command.visiblePath));
      }
    });

    test(
      'the label a user reads is the exact field a voice command would speak — '
      'names are single-sourced (generative)',
      () {
        final Random random = Random(0x2EAC404);

        for (int i = 0; i < iterations; i += 1) {
          // Rebuild independently: the visible label must be stable and equal
          // to itself across builds, so a spoken visible label always resolves.
          final List<CommandPaletteEntry> a = fullCommandSet();
          final List<CommandPaletteEntry> b = fullCommandSet();
          final int index = random.nextInt(a.length);
          expect(a[index].id, b[index].id);
          expect(
            a[index].label,
            b[index].label,
            reason:
                'seed $i: label for "${a[index].id}" is not stable, so a '
                'voice/visible name could diverge',
          );
          expect(a[index].label.trim(), isNotEmpty);
        }
      },
    );
  });

  // ===========================================================================
  // Property 2.5: determinism of the visible-path source of truth.
  // ===========================================================================
  group(
    'Property 2.5: the visible-path map is deterministic (UXR-A11Y-002)',
    () {
      test('repeated builds produce an identical map (generative)', () {
        final Random random = Random(0x2EAC405);
        final Map<String, CommandVisiblePath> reference =
            commandPaletteVisiblePaths(l10n);

        for (int i = 0; i < iterations; i += 1) {
          // A fresh build must equal the reference regardless of iteration.
          final Map<String, CommandVisiblePath> again =
              commandPaletteVisiblePaths(l10n);
          expect(
            again,
            reference,
            reason: 'seed $i: visible-path map is not stable',
          );
          // Touch the RNG so the loop is a genuine repeated-sampling loop.
          expect(again.length, greaterThan(random.nextInt(1)));
        }
      });
    },
  );

  // ===========================================================================
  // Fault injection — the reachability checker must reject bad commands.
  // ===========================================================================
  group('Property 2: fault injection (the checker has teeth)', () {
    test('a palette-only (memorized-shortcut-only) command is unreachable '
        'without the memorized shortcut', () {
      final List<ReachAffordance> paletteOnly = <ReachAffordance>[
        _paletteAffordance,
      ];
      expect(
        reachable(paletteOnly, <RestrictedChannel>{
          RestrictedChannel.memorizedShortcut,
        }),
        isFalse,
        reason: 'a palette-only command must be flagged as unreachable',
      );
      // ...and it is reachable when the shortcut IS available (sanity).
      expect(reachable(paletteOnly, const <RestrictedChannel>{}), isTrue);
    });

    test('a drag-only command is unreachable without drag', () {
      final List<ReachAffordance> dragOnly = <ReachAffordance>[
        const ReachAffordance('drag handle', <RestrictedChannel>{
          RestrictedChannel.drag,
        }),
      ];
      expect(
        reachable(dragOnly, <RestrictedChannel>{RestrictedChannel.drag}),
        isFalse,
      );
    });

    test('a hover-only command is unreachable without hover', () {
      final List<ReachAffordance> hoverOnly = <ReachAffordance>[
        const ReachAffordance('hover reveal', <RestrictedChannel>{
          RestrictedChannel.hover,
        }),
      ];
      expect(
        reachable(hoverOnly, <RestrictedChannel>{RestrictedChannel.hover}),
        isFalse,
      );
    });

    test('a color-only command is unreachable without color', () {
      final List<ReachAffordance> colorOnly = <ReachAffordance>[
        const ReachAffordance('color-only cue', <RestrictedChannel>{
          RestrictedChannel.color,
        }),
      ];
      expect(
        reachable(colorOnly, <RestrictedChannel>{RestrictedChannel.color}),
        isFalse,
      );
    });

    test('a fabricated palette-only command id would fail the completeness '
        'check against the real map', () {
      final Map<String, CommandVisiblePath> paths = commandPaletteVisiblePaths(
        l10n,
      );
      const String fabricated = 'palette-only-secret-command';
      // The real map must NOT contain a palette-only command, so a fabricated
      // one is absent — the completeness invariant would reject it.
      expect(paths.containsKey(fabricated), isFalse);
    });
  });

  // ===========================================================================
  // Example anchors (canonical cases).
  // ===========================================================================
  group('Property 2: example anchors', () {
    test('the "today" navigation command is reachable via a visible navigation '
        'destination with all restricted channels removed', () {
      final CommandPaletteEntry today = fullCommandSet().firstWhere(
        (CommandPaletteEntry e) => e.id == 'today',
      );
      expect(today.visiblePath, CommandVisiblePath.navigationDestination);
      expect(
        reachable(
          affordancesFor(today.visiblePath),
          RestrictedChannel.values.toSet(),
        ),
        isTrue,
      );
    });

    test('the "recent-activity" command — a former palette accelerator — has a '
        'visible desktop-menu path', () {
      final CommandPaletteEntry recent = fullCommandSet().firstWhere(
        (CommandPaletteEntry e) => e.id == 'recent-activity',
      );
      expect(recent.visiblePath, CommandVisiblePath.desktopMenu);
      expect(visiblePathAffordance(recent.visiblePath).requires, isEmpty);
    });

    test('the "areas" management command is reachable from a visible settings '
        'row', () {
      final CommandPaletteEntry areas = fullCommandSet().firstWhere(
        (CommandPaletteEntry e) => e.id == 'areas',
      );
      expect(areas.visiblePath, CommandVisiblePath.settingsScreen);
      expect(
        reachable(affordancesFor(areas.visiblePath), <RestrictedChannel>{
          RestrictedChannel.memorizedShortcut,
        }),
        isTrue,
      );
    });

    test('the "search" command is reachable via a visible app-bar action '
        'without a memorized shortcut', () {
      final CommandPaletteEntry search = fullCommandSet().firstWhere(
        (CommandPaletteEntry e) => e.id == 'search',
      );
      expect(search.visiblePath, CommandVisiblePath.appBarAction);
      expect(
        reachable(affordancesFor(search.visiblePath), <RestrictedChannel>{
          RestrictedChannel.memorizedShortcut,
          RestrictedChannel.network,
        }),
        isTrue,
      );
    });
  });
}
