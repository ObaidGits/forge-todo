import 'dart:io';

/// The category of a raw design literal that the token lint forbids in feature
/// presentation code (`UXR-TKN-001`).
enum TokenLiteralKind { color, spacing, radius, duration, elevation, shadow }

/// A single raw-literal finding produced by [ForgeTokenLint].
class TokenLiteralViolation {
  const TokenLiteralViolation({
    required this.path,
    required this.line,
    required this.kind,
    required this.source,
  });

  /// Repository-relative POSIX path of the offending file.
  final String path;

  /// 1-based line number.
  final int line;

  /// The kind of forbidden literal.
  final TokenLiteralKind kind;

  /// The trimmed source line (comments/strings intact; used for reporting and
  /// as part of a line-number-independent baseline signature).
  final String source;

  /// A stable, line-number-independent identity for baseline matching.
  String get signature => '$path :: ${kind.name} :: $source';

  @override
  String toString() => '$path:$line [${kind.name}] $source';
}

/// A static-scan token-discipline guard (`UXR-TKN-001`).
///
/// The Forge repository builds the redesign tranche by tranche, so a full
/// analyzer plugin would be disproportionate and would fail on not-yet-migrated
/// surfaces. Instead this test-based scanner enforces the rule where it is
/// enforceable today: it flags raw color / spacing / radius / duration /
/// elevation / shadow literals in feature **presentation** code, and ratchets
/// against an explicit [baseline] of known pre-existing literals that the
/// tranche migration tasks burn down. Any *new* raw literal (outside the
/// baseline) fails immediately, and a baseline entry that no longer matches any
/// literal is reported as stale so it must be removed as code migrates.
///
/// The scanner strips line/block comments and string contents before matching
/// so literals mentioned in docs or strings never produce false positives.
class ForgeTokenLint {
  ForgeTokenLint({
    required this.repoRoot,
    required this.scanRoots,
    this.excludeFilePaths = const <String>{},
  });

  /// Absolute repository root; violation paths are reported relative to it.
  final String repoRoot;

  /// Absolute directories to scan recursively for `*.dart` files.
  final List<String> scanRoots;

  /// Repository-relative POSIX paths excluded from scanning (e.g. generated
  /// files or the token-definition sources themselves).
  final Set<String> excludeFilePaths;

  static final RegExp _color = RegExp(
    r'Color\(\s*0x|Color\.fromARGB\(|Color\.fromRGBO\(|\bColors\.[A-Za-z]',
  );
  static final RegExp _shadow = RegExp(r'\bBoxShadow\(|\bboxShadow\s*:');
  static final RegExp _radius = RegExp(
    r'(BorderRadius\.circular|Radius\.circular|BorderRadius\.all\(\s*Radius\.circular|BorderRadius\.vertical|BorderRadius\.horizontal)\s*\(\s*[0-9]',
  );
  static final RegExp _elevation = RegExp(r'\belevation\s*:\s*[0-9]');
  static final RegExp _duration = RegExp(
    r'Duration\(\s*(milliseconds|seconds|minutes|hours|microseconds|days)\s*:\s*[0-9]',
  );
  static final RegExp _spacing = RegExp(
    r'EdgeInsets\.(all|symmetric|only|fromLTRB)\([^)]*[0-9]'
    r'|SizedBox\(\s*(width|height)\s*:\s*[0-9]',
  );

  /// Scans [scanRoots] and returns every raw-literal violation, sorted by path
  /// then line.
  List<TokenLiteralViolation> scan() {
    final List<TokenLiteralViolation> violations = <TokenLiteralViolation>[];
    for (final String root in scanRoots) {
      final Directory dir = Directory(root);
      if (!dir.existsSync()) {
        continue;
      }
      for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) {
          continue;
        }
        if (entity.path.endsWith('.g.dart')) {
          continue;
        }
        final String relative = _relative(entity.path);
        if (excludeFilePaths.contains(relative)) {
          continue;
        }
        violations.addAll(_scanFile(entity, relative));
      }
    }
    violations.sort((TokenLiteralViolation a, TokenLiteralViolation b) {
      final int byPath = a.path.compareTo(b.path);
      return byPath != 0 ? byPath : a.line.compareTo(b.line);
    });
    return violations;
  }

  List<TokenLiteralViolation> _scanFile(File file, String relative) {
    final List<TokenLiteralViolation> found = <TokenLiteralViolation>[];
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
      final String source = raw.trim();
      final int lineNumber = i + 1;
      if (_color.hasMatch(code)) {
        found.add(_v(relative, lineNumber, TokenLiteralKind.color, source));
      }
      if (_shadow.hasMatch(code)) {
        found.add(_v(relative, lineNumber, TokenLiteralKind.shadow, source));
      }
      if (_radius.hasMatch(code)) {
        found.add(_v(relative, lineNumber, TokenLiteralKind.radius, source));
      }
      if (_elevation.hasMatch(code)) {
        found.add(_v(relative, lineNumber, TokenLiteralKind.elevation, source));
      }
      if (_duration.hasMatch(code)) {
        found.add(_v(relative, lineNumber, TokenLiteralKind.duration, source));
      }
      if (_spacing.hasMatch(code)) {
        found.add(_v(relative, lineNumber, TokenLiteralKind.spacing, source));
      }
    }
    return found;
  }

  TokenLiteralViolation _v(
    String path,
    int line,
    TokenLiteralKind kind,
    String source,
  ) =>
      TokenLiteralViolation(path: path, line: line, kind: kind, source: source);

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

  /// Removes line/block comments and string-literal contents from [line] so the
  /// literal matchers only see executable code. String *contents* are blanked
  /// but the quotes remain, preserving column structure enough for matching.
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
          i++; // skip escaped char inside string
          continue;
        }
        if (ch == stringQuote) {
          stringQuote = null;
          out.write(ch);
        }
        continue; // blank string contents
      }
      if (ch == '/' && next == '/') {
        break; // line comment: ignore the rest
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
