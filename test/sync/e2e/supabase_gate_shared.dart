/// Rules every Supabase end-to-end gate shares, independent of which backend
/// it points at (tasks 3.17 and 3.18; bugfix clauses 1.10, 1.15, 2.10, 2.15,
/// 3.8, 3.10).
///
/// The local gate (`local_supabase_gate.dart`) and the hosted gate
/// (`hosted_supabase_gate.dart`) differ in exactly three ways: where their
/// configuration comes from, how an operator-side cleanup is reached, and what a
/// missing environment means. Everything else — how a selector is read, what
/// makes a key too privileged for a client to hold, which synthetic identities
/// may be minted, and what must never appear in observable output — is one rule
/// for both, and lives here so the two gates cannot drift apart.
library;

import 'dart:convert';

/// True when [raw] selects a gate.
///
/// Deliberately strict: anything that is not an explicit affirmative leaves the
/// gate unselected, so a stray value can never turn the hermetic suite into a
/// network run.
bool gateSelectorEnabled(String? raw) {
  final String value = (raw ?? '').trim().toLowerCase();
  return value == '1' || value == 'true' || value == 'yes';
}

/// True when [key] grants service-role authority.
///
/// Covers both key formats a Supabase project can issue: the legacy JWT, whose
/// middle segment names the PostgREST `role`, and the newer prefixed secret key.
/// A client must hold neither (NFR-SEC-002).
bool isServiceRoleKey(String key) {
  final String value = key.trim();
  if (value.startsWith('sb_secret_')) {
    return true;
  }
  final List<String> segments = value.split('.');
  if (segments.length != 3) {
    return false;
  }
  try {
    final String normalized = base64Url.normalize(segments[1]);
    final String claims = utf8.decode(base64Url.decode(normalized));
    final Object? decoded = jsonDecode(claims);
    if (decoded is Map<String, Object?>) {
      return decoded['role'] == 'service_role';
    }
    return false;
  } on FormatException {
    return false;
  }
}

/// The password every synthetic gate account uses.
///
/// Not a credential: it authenticates only throwaway accounts a gate creates
/// and then deletes, in a reserved domain that can never receive mail.
const String kSyntheticGatePassword = 'forge-gate-synthetic-password';

/// A synthetic address for one throwaway account, in [domain].
///
/// [domain] must be a reserved `.invalid` domain (RFC 2606): cleanup keys off
/// the domain, so a real one would put real addresses in range of a delete.
String syntheticGateEmail(String domain, String role) {
  if (!domain.endsWith('.invalid')) {
    throw ArgumentError.value(
      domain,
      'domain',
      'A synthetic gate domain must be reserved (.invalid).',
    );
  }
  return 'gate-$role-${DateTime.now().microsecondsSinceEpoch}@$domain';
}

/// Scans everything a gate run makes observable for values that must never
/// leave the device (NFR-SEC-002, NFR-SEC-003, bugfix clause 2.15).
///
/// The scanner is deliberately literal: it holds the exact secrets and exact
/// synthetic content the run produced and looks for them in the exact strings
/// the run emitted (progress reports, run reports, redacted failure evidence,
/// and the emitted evidence artifact). A regex over "things that look like a
/// token" would pass while leaking the token this run actually used.
final class SensitiveValueScanner {
  SensitiveValueScanner();

  final Map<String, String> _forbidden = <String, String>{};
  final List<String> _observed = <String>[];

  /// Registers [value] as forbidden, described by [label] so a failure names the
  /// class of leak rather than reprinting the secret.
  void forbid(String label, String value) {
    if (value.trim().length < 8) {
      // Too short to be a meaningful needle: it would match by coincidence and
      // make the scan meaningless rather than strict.
      return;
    }
    _forbidden[label] = value;
  }

  /// Records one emitted string as observable output to be scanned.
  void observe(String emitted) => _observed.add(emitted);

  int get observedCount => _observed.length;

  /// Every registered leak label, for the evidence artifact.
  List<String> get forbiddenLabels =>
      _forbidden.keys.toList(growable: false)..sort();

  /// The leaks found, as `label -> emitted-string index`. Empty is the pass.
  ///
  /// Also reports the two structural leaks that need no registration: a JWT
  /// anywhere in the output, and an absolute local filesystem path.
  List<String> findLeaks() {
    final List<String> leaks = <String>[];
    for (int index = 0; index < _observed.length; index += 1) {
      final String emitted = _observed[index];
      for (final MapEntry<String, String> entry in _forbidden.entries) {
        if (emitted.contains(entry.value)) {
          leaks.add('${entry.key} appeared in emitted output #$index');
        }
      }
      if (emitted.contains('eyJ')) {
        leaks.add('a JWT-shaped value appeared in emitted output #$index');
      }
      for (final String prefix in const <String>['/home/', '/Users/']) {
        if (emitted.contains(prefix)) {
          leaks.add(
            'an external filesystem path ($prefix) appeared in emitted '
            'output #$index',
          );
        }
      }
    }
    return leaks;
  }
}
