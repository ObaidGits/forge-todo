import 'dart:io';

/// The category of an architectural-boundary violation that
/// [ForgePresentationBoundaryScanner] forbids in shared presentation
/// components (`UXR-CMP-001`, `UXR-QA-007`).
///
/// Property 8 (Architectural boundary preservation): presentation components
/// consume immutable view state and emit intents; they never access database
/// tables, network adapters, secure storage, or platform plugins directly, and
/// they own no controllers/focus nodes/repositories.
enum BoundaryViolationKind {
  /// A local persistence / database / crypto-at-rest dependency (Drift,
  /// sqlite3, pointycastle, crypto, shared_preferences, …).
  persistence,

  /// A network / sync transport dependency (http, dio, Supabase/GoTrue, …).
  network,

  /// A secure-storage / device-auth dependency (flutter_secure_storage,
  /// local_auth, …).
  secureStorage,

  /// A platform-plugin / native-channel dependency (path_provider, tray,
  /// window_manager, notifications, url_launcher, share intent, …).
  plugin,

  /// A `dart:` capability that reaches the platform / file system / isolates
  /// (dart:io, dart:ffi, dart:isolate, dart:mirrors).
  platformIo,

  /// A state-management / controller dependency (Riverpod) — controllers live
  /// outside reusable components.
  stateManagement,

  /// A routing/navigation dependency (go_router) — navigation is a controller
  /// concern; components emit opaque route intents instead.
  routing,

  /// An application / infrastructure / data / repository / feature layer of the
  /// app (a lower architectural layer the presentation boundary forbids).
  appLayer,

  /// A concrete controller / repository / DB / client / storage *handle* type
  /// accepted as a component field or constructor parameter.
  handleType,
}

/// A single architectural-boundary finding.
class BoundaryViolation {
  const BoundaryViolation({
    required this.path,
    required this.line,
    required this.kind,
    required this.detail,
    required this.source,
  });

  /// Repository-relative POSIX path of the offending component file.
  final String path;

  /// 1-based line number of the offending directive / declaration.
  final int line;

  /// The category of the boundary breach.
  final BoundaryViolationKind kind;

  /// The offending import URI or handle type name.
  final String detail;

  /// The trimmed source line, for reporting.
  final String source;

  @override
  String toString() => '$path:$line [${kind.name}] $detail — $source';
}

/// A forbidden-import rule: a matcher over an import/export URI and the
/// [kind]/[reason] it represents.
class _ImportRule {
  const _ImportRule(this.matches, this.kind, this.reason);
  final bool Function(String uri) matches;
  final BoundaryViolationKind kind;
  final String reason;
}

/// A static source-scanning guard proving **Property 8: Architectural boundary
/// preservation** (`UXR-CMP-001`, `UXR-QA-007`).
///
/// The Forge repository has no dedicated property-based-testing library; for
/// architectural invariants it uses static source scans (see
/// `test/helpers/forge_token_lint.dart`). This scanner follows that convention:
/// it enumerates every `*.dart` file under the shared-presentation [scanRoots]
/// and asserts, for each file, that it does not import a forbidden lower layer
/// (persistence, network, secure storage, platform plugins, state-management,
/// routing, or app application/infrastructure/data/repository/feature layers),
/// and that it declares no controller/repository/DB/client/storage *handle*
/// type as a component field or constructor parameter.
///
/// The property is universally quantified over all discovered component files,
/// so a single new component that reaches past the boundary fails immediately.
class ForgePresentationBoundaryScanner {
  ForgePresentationBoundaryScanner({
    required this.repoRoot,
    required this.scanRoots,
    this.excludeFilePaths = const <String>{},
  });

  /// Absolute repository root; violation paths are reported relative to it.
  final String repoRoot;

  /// Absolute directories to scan recursively for `*.dart` files.
  final List<String> scanRoots;

  /// Repository-relative POSIX paths excluded from scanning.
  final Set<String> excludeFilePaths;

  /// Forbidden import/export URI rules. A deny-list is used (rather than an
  /// allow-list) because the exact forbidden layers are enumerated by the
  /// design and pubspec; everything else (Flutter framework, `dart:` UI/async,
  /// design tokens, pure domain value types) is legitimate presentation input.
  static final List<_ImportRule> _importRules = <_ImportRule>[
    // --- Persistence / database / crypto-at-rest -------------------------
    _ImportRule(
      (String u) => _pkg(u, <String>[
        'drift',
        'sqlite3',
        'sqlite3_flutter_libs',
        'sqflite',
        'pointycastle',
        'crypto',
        'shared_preferences',
        'hive',
        'isar',
        'objectbox',
      ]),
      BoundaryViolationKind.persistence,
      'presentation components never touch persistence/database/crypto-at-rest',
    ),
    // --- Network / sync transport ----------------------------------------
    _ImportRule(
      (String u) => _pkg(u, <String>[
        'http',
        'dio',
        'supabase',
        'supabase_flutter',
        'gotrue',
        'postgrest',
        'realtime_client',
        'storage_client',
        'functions_client',
        'web_socket_channel',
        'grpc',
      ]),
      BoundaryViolationKind.network,
      'presentation components never touch network/sync adapters',
    ),
    // --- Secure storage / device auth ------------------------------------
    _ImportRule(
      (String u) => _pkg(u, <String>['flutter_secure_storage', 'local_auth']),
      BoundaryViolationKind.secureStorage,
      'presentation components never touch secure storage / device auth',
    ),
    // --- Platform plugins / native channels ------------------------------
    _ImportRule(
      (String u) => _pkg(u, <String>[
        'path_provider',
        'flutter_local_notifications',
        'home_widget',
        'hotkey_manager',
        'launch_at_startup',
        'receive_sharing_intent',
        'tray_manager',
        'url_launcher',
        'window_manager',
        'app_links',
        'timezone',
        'package_info_plus',
        'device_info_plus',
      ]),
      BoundaryViolationKind.plugin,
      'presentation components never touch platform plugins',
    ),
    // --- State management (controllers live outside components) ----------
    _ImportRule(
      (String u) => _pkg(u, <String>[
        'flutter_riverpod',
        'riverpod',
        'hooks_riverpod',
        'provider',
        'flutter_bloc',
        'bloc',
        'get_it',
      ]),
      BoundaryViolationKind.stateManagement,
      'controllers/state-management live outside reusable components',
    ),
    // --- Routing / navigation --------------------------------------------
    _ImportRule(
      (String u) => _pkg(u, <String>['go_router']),
      BoundaryViolationKind.routing,
      'navigation is a controller concern; components emit route intents',
    ),
    // --- Platform-reaching dart: capabilities ----------------------------
    _ImportRule(
      (String u) =>
          u == 'dart:io' ||
          u == 'dart:ffi' ||
          u == 'dart:isolate' ||
          u == 'dart:mirrors',
      BoundaryViolationKind.platformIo,
      'presentation components never reach the platform / file system / isolates',
    ),
    // --- App application / infrastructure / data / repository / features -
    _ImportRule(
      _isForbiddenForgeLayer,
      BoundaryViolationKind.appLayer,
      'presentation components never import application/infrastructure/data/'
      'repository/feature layers',
    ),
  ];

  /// Handle *type* names forbidden as a component field / constructor
  /// parameter. Each is matched as a whole word inside a declared field type.
  static final RegExp _handleType = RegExp(
    r'\b('
    r'TextEditingController|FocusNode|ScrollController|'
    r'\w*Repository|\w*Dao|\w*Database|DatabaseConnection|QueryExecutor|'
    r'HttpClient|Dio|SupabaseClient|GoTrueClient|'
    r'FlutterSecureStorage|SecureStorage|'
    r'WidgetRef|ProviderContainer|'
    r'\w*Transport|\w*Gateway'
    r')\b',
  );

  /// Matches a `final <Type> name;` field declaration, capturing the type.
  static final RegExp _fieldDecl = RegExp(
    r'^\s*final\s+([A-Za-z_][\w<>,\.\s\?]*?)\s+[_a-z]\w*\s*;',
  );

  /// Matches an import/export directive, capturing the URI.
  static final RegExp _directive = RegExp(
    '''^\\s*(?:import|export)\\s+['"]([^'"]+)['"]''',
  );

  /// Scans [scanRoots] and returns every boundary violation, sorted by path
  /// then line.
  List<BoundaryViolation> scan() {
    final List<BoundaryViolation> violations = <BoundaryViolation>[];
    for (final File file in scannedFiles()) {
      violations.addAll(_scanFile(file, _relative(file.path)));
    }
    violations.sort((BoundaryViolation a, BoundaryViolation b) {
      final int byPath = a.path.compareTo(b.path);
      return byPath != 0 ? byPath : a.line.compareTo(b.line);
    });
    return violations;
  }

  /// The set of component files that will be scanned (repository-relative
  /// POSIX paths), so tests can assert the scan actually covered files.
  List<String> scannedPaths() =>
      scannedFiles().map((File f) => _relative(f.path)).toList()..sort();

  /// Every `*.dart` file under [scanRoots], excluding generated files and
  /// [excludeFilePaths].
  List<File> scannedFiles() {
    final List<File> files = <File>[];
    for (final String root in scanRoots) {
      final Directory dir = Directory(root);
      if (!dir.existsSync()) {
        continue;
      }
      for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) {
          continue;
        }
        if (entity.path.endsWith('.g.dart') ||
            entity.path.endsWith('.freezed.dart')) {
          continue;
        }
        final String relative = _relative(entity.path);
        if (excludeFilePaths.contains(relative)) {
          continue;
        }
        files.add(entity);
      }
    }
    files.sort((File a, File b) => a.path.compareTo(b.path));
    return files;
  }

  List<BoundaryViolation> _scanFile(File file, String relative) {
    final List<BoundaryViolation> found = <BoundaryViolation>[];
    final List<String> lines = file.readAsLinesSync();
    bool inBlockComment = false;
    for (int i = 0; i < lines.length; i++) {
      final String raw = lines[i];
      final _StripResult stripped = _strip(raw, inBlockComment: inBlockComment);
      inBlockComment = stripped.inBlockComment;
      final String code = stripped.code;
      if (code.trim().isEmpty) {
        continue;
      }
      final int lineNumber = i + 1;
      final String source = raw.trim();

      // 1) Forbidden import/export directives. The URI is read from the raw
      // line (the stripper blanks string contents), but only when the
      // comment-stripped code still begins with the directive keyword — so a
      // commented-out import is never counted.
      final String codeStart = code.trimLeft();
      final bool isLiveDirective =
          codeStart.startsWith('import') || codeStart.startsWith('export');
      final RegExpMatch? directive = isLiveDirective
          ? _directive.firstMatch(source)
          : null;
      if (directive != null) {
        final String uri = directive.group(1)!;
        for (final _ImportRule rule in _importRules) {
          if (rule.matches(uri)) {
            found.add(
              BoundaryViolation(
                path: relative,
                line: lineNumber,
                kind: rule.kind,
                detail: uri,
                source: source,
              ),
            );
            break; // one category per directive is enough to fail it
          }
        }
        continue;
      }

      // 2) Forbidden handle types as component fields / constructor params.
      final RegExpMatch? field = _fieldDecl.firstMatch(code);
      if (field != null) {
        final String type = field.group(1)!.trim();
        final RegExpMatch? handle = _handleType.firstMatch(type);
        if (handle != null) {
          found.add(
            BoundaryViolation(
              path: relative,
              line: lineNumber,
              kind: BoundaryViolationKind.handleType,
              detail: handle.group(1)!,
              source: source,
            ),
          );
        }
      }
    }
    return found;
  }

  static bool _pkg(String uri, List<String> packages) {
    for (final String p in packages) {
      if (uri == 'package:$p' || uri.startsWith('package:$p/')) {
        return true;
      }
    }
    return false;
  }

  /// Forge internal imports that cross the presentation boundary downward:
  /// the feature layer, or any application/infrastructure/data/repository
  /// segment, or the app shell/router layer. Pure domain value types
  /// (`package:forge/core/domain/...`) and the design tokens/components under
  /// `package:forge/core/ui/...` remain legitimate presentation inputs.
  static bool _isForbiddenForgeLayer(String uri) {
    if (!uri.startsWith('package:forge/') && !_isForgeRelative(uri)) {
      return false;
    }
    final String path = uri.startsWith('package:forge/')
        ? uri.substring('package:forge/'.length)
        : uri;
    const List<String> forbiddenSegments = <String>[
      'features/',
      'application/',
      'infrastructure/',
      'repositories/',
      'repository/',
      'data/',
      'datasources/',
      'app/',
    ];
    // Guard: `package:forge/core/data*` naming would false-match `data/`; we
    // require the segment to be a real path segment (preceded by `/` or start).
    for (final String seg in forbiddenSegments) {
      if (path == seg.replaceAll('/', '') ||
          path.startsWith(seg) ||
          path.contains('/$seg')) {
        return true;
      }
    }
    return false;
  }

  static bool _isForgeRelative(String uri) {
    // Relative imports that climb toward feature/infra layers, e.g.
    // `../../features/...` or `../infrastructure/...`.
    if (uri.startsWith('package:') || uri.startsWith('dart:')) {
      return false;
    }
    return uri.contains('features/') ||
        uri.contains('infrastructure/') ||
        uri.contains('repositories/') ||
        uri.contains('repository/') ||
        uri.contains('application/');
  }

  String _relative(String absolute) {
    String rel = absolute;
    if (rel.startsWith(repoRoot)) {
      rel = rel.substring(repoRoot.length);
    }
    rel = rel.replaceAll(r'\', '/');
    while (rel.startsWith('/')) {
      rel = rel.substring(1);
    }
    return rel;
  }

  /// Removes line/block comments and string-literal contents so directive and
  /// field matchers only see executable code (mirrors the token-lint stripper).
  static _StripResult _strip(String line, {required bool inBlockComment}) {
    final StringBuffer out = StringBuffer();
    bool blockComment = inBlockComment;
    String? stringQuote;
    for (int i = 0; i < line.length; i++) {
      final String ch = line[i];
      final String next = i + 1 < line.length ? line[i + 1] : '';
      if (blockComment) {
        if (ch == '*' && next == '/') {
          blockComment = false;
          i++;
        }
        continue;
      }
      if (stringQuote != null) {
        if (ch == r'\') {
          i++;
          continue;
        }
        if (ch == stringQuote) {
          stringQuote = null;
          out.write(ch);
        }
        continue;
      }
      if (ch == '/' && next == '/') {
        break;
      }
      if (ch == '/' && next == '*') {
        blockComment = true;
        i++;
        continue;
      }
      if (ch == "'" || ch == '"') {
        stringQuote = ch;
        out.write(ch);
        continue;
      }
      out.write(ch);
    }
    return _StripResult(code: out.toString(), inBlockComment: blockComment);
  }
}

class _StripResult {
  const _StripResult({required this.code, required this.inBlockComment});
  final String code;
  final bool inBlockComment;
}
