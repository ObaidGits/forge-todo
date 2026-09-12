/// The protected selector, configuration, sanctioned cleanup path, and
/// **Blocked** evidence result for the isolated hosted Supabase gate (task 3.18;
/// bugfix clauses 1.10, 1.15, 1.16, 2.10, 2.15, 2.16, 3.8, 3.10).
///
/// ## Why this is not the local gate with a different URL
///
/// The local gate (`local_supabase_gate.dart`) reaches its backend's database
/// directly through `docker exec` for the two operations a client has no RPC for
/// by design. An isolated hosted project has no container to exec into, and
/// pointing a database superuser connection at a hosted project from a test
/// process would put privileged material in the process that is least able to
/// protect it. So the hosted gate differs in exactly three ways:
///
///  1. **Configuration is protected runtime configuration only.** Nothing is
///     committed, nothing is defaulted, and nothing is printed. The project
///     origin is itself a secret URL for redaction purposes: it is registered
///     with the scanner and never emitted.
///  2. **Cleanup goes through a sanctioned protected endpoint.** A selected run
///     with no usable admin path **fails** before it creates a single synthetic
///     account, because leaking synthetic accounts into a hosted project is
///     worse than not running at all.
///
///     Deploying that endpoint needs project-level authority an operator may not
///     have, so there is one explicitly-selected alternative
///     ([HostedCleanupMode.directPostgres]) that performs the same two
///     operations over a database connection **this process holds**, modelled on
///     the local gate's operator-SQL path. It is never the default, it still
///     requires the disposable-project attestation, and a run that uses it
///     records that NFR-SEC-002's process-privilege leg was **not satisfied**,
///     with the reason — see [HostedProcessPrivilege]. It is not treated as a
///     pass merely because a `postgresql://` string is not a recognisable
///     `service_role` key.
///  3. **A missing environment is an explicit Blocked evidence result**, written
///     as a machine-readable artifact task 3.20's report consumes, rather than a
///     silent skip that later reads as "nothing was wrong".
///
/// ## What "isolated" means here
///
/// The gate refuses to run against a loopback origin (that is the local gate's
/// job and would not be hosted evidence), refuses plaintext HTTP, refuses a key
/// or admin token that carries service-role authority, and requires an explicit
/// operator attestation that the project is disposable. None of those checks can
/// prove a project is not production — an attestation is the operator's promise,
/// not evidence — but each one removes a way to point this gate somewhere it
/// must never be pointed.
///
/// Executing the gate is task 5.1. This module and
/// `supabase_hosted_full_entity_e2e_test.dart` are mandatory in-repo and do not
/// block task 4.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'supabase_gate_shared.dart';

/// Set to `1`/`true` to select the hosted-backend gate.
const String kHostedGateSelectorVariable = 'FORGE_HOSTED_SUPABASE_GATE';

/// The isolated hosted project's API origin. A secret URL: never emitted.
const String kHostedGateUrlVariable = 'FORGE_HOSTED_SUPABASE_URL';

/// The hosted publishable (anon) key. Never a `service_role` secret.
const String kHostedGateAnonKeyVariable = 'FORGE_HOSTED_SUPABASE_ANON_KEY';

/// The operator's explicit attestation that the project is isolated and
/// disposable, and holds no real user data.
const String kHostedGateIsolatedVariable = 'FORGE_HOSTED_SUPABASE_ISOLATED';

/// The sanctioned protected admin endpoint used for cleanup and the retention
/// epoch bump. Privileged authority lives behind it, server-side.
const String kHostedGateAdminEndpointVariable =
    'FORGE_HOSTED_SUPABASE_ADMIN_ENDPOINT';

/// The bearer credential for [kHostedGateAdminEndpointVariable]. Endpoint-scoped
/// and never a service-role secret.
const String kHostedGateAdminTokenVariable =
    'FORGE_HOSTED_SUPABASE_ADMIN_TOKEN';

/// Selects which sanctioned cleanup path a selected run uses.
///
/// Absent means [HostedCleanupMode.adminEndpoint]: the strictest option is the
/// only one a run can fall into without an operator saying so.
const String kHostedGateCleanupModeVariable =
    'FORGE_HOSTED_SUPABASE_CLEANUP_MODE';

/// The direct database connection string used by
/// [HostedCleanupMode.directPostgres]. A credential, and a secret URL.
const String kHostedGateDatabaseUrlVariable = 'FORGE_HOSTED_SUPABASE_DB_URL';

/// The local container that only supplies the `psql` client binary for
/// [HostedCleanupMode.directPostgres]. It is never the database being reached.
const String kHostedGatePsqlContainerVariable =
    'FORGE_HOSTED_SUPABASE_PSQL_CONTAINER';

/// Every variable a selected hosted run requires through the sanctioned admin
/// endpoint, which is the default cleanup path.
const List<String> kHostedGateRequiredVariables = <String>[
  kHostedGateUrlVariable,
  kHostedGateAnonKeyVariable,
  kHostedGateIsolatedVariable,
  kHostedGateAdminEndpointVariable,
  kHostedGateAdminTokenVariable,
];

/// Every variable a selected hosted run requires when the operator has
/// explicitly selected the direct Postgres cleanup path.
const List<String> kHostedGateDirectPostgresRequiredVariables = <String>[
  kHostedGateUrlVariable,
  kHostedGateAnonKeyVariable,
  kHostedGateIsolatedVariable,
  kHostedGateDatabaseUrlVariable,
  kHostedGatePsqlContainerVariable,
];

/// The variables a selected run requires for [mode].
List<String> hostedGateRequiredVariablesFor(HostedCleanupMode mode) =>
    switch (mode) {
      HostedCleanupMode.adminEndpoint => kHostedGateRequiredVariables,
      HostedCleanupMode.directPostgres =>
        kHostedGateDirectPostgresRequiredVariables,
    };

/// The reserved synthetic e-mail domain every hosted synthetic account uses.
///
/// Cleanup keys off this domain, so it must never be a real one: `.invalid` is
/// reserved by RFC 2606 and can never resolve or receive mail.
const String kHostedSyntheticEmailDomain = 'forge-hosted-gate.invalid';

/// Where the hosted evidence result is written, executed or **Blocked**.
///
/// `build/` is gitignored, so an unexecuted run can never leave something that
/// looks like a hosted pass.
const String kHostedGateEvidencePath =
    'build/sync-evidence/hosted-supabase-full-entity.v1.json';

/// The sanctioned admin operations. The endpoint implements exactly these.
enum HostedAdminOperation {
  /// Liveness plus authorization check. Mutates nothing.
  health('health'),

  /// Deletes every account in [kHostedSyntheticEmailDomain] and everything it
  /// owns. Idempotent; returns `deletedAccounts`.
  purgeSyntheticAccounts('purge_synthetic_accounts'),

  /// Advances one remote profile's snapshot epoch exactly as a retention purge
  /// would. Returns `snapshotEpoch`.
  bumpSnapshotEpoch('bump_snapshot_epoch');

  const HostedAdminOperation(this.wire);

  final String wire;
}

/// Which sanctioned cleanup path a selected hosted run uses.
///
/// The two are not equivalent, and the difference is a security property rather
/// than a convenience:
///
///  * [adminEndpoint] keeps every privileged operation server-side, so the test
///    process holds nothing but an endpoint-scoped bearer. This is what
///    NFR-SEC-002's process-privilege leg asserts, and it is the default.
///  * [directPostgres] performs the same two operations over a database
///    connection **held by the test process**. It exists because deploying the
///    admin endpoint into a project needs authority (a personal access token)
///    that an operator may legitimately not have, and running the gate with a
///    truthfully-recorded privilege caveat is better evidence than not running
///    it. It must be chosen explicitly, it still requires the disposable-project
///    attestation, and a run that uses it records that the process-privilege leg
///    of NFR-SEC-002 was **not satisfied**, with the reason. It never reports
///    that leg as passing.
enum HostedCleanupMode {
  adminEndpoint('admin_endpoint'),
  directPostgres('direct_postgres');

  const HostedCleanupMode(this.wire);

  final String wire;

  /// Parses [raw]; an empty value means [adminEndpoint], and anything else
  /// unrecognised is null so a typo can never silently pick a weaker path.
  static HostedCleanupMode? parse(String? raw) {
    final String value = (raw ?? '').trim().toLowerCase();
    if (value.isEmpty) {
      return HostedCleanupMode.adminEndpoint;
    }
    for (final HostedCleanupMode mode in HostedCleanupMode.values) {
      if (value == mode.wire) {
        return mode;
      }
    }
    return null;
  }
}

/// What privileged material the test process actually held for one run, and
/// whether NFR-SEC-002's process-privilege leg was therefore satisfied.
///
/// This exists because the honest answer is not always "yes". A database
/// connection string is not a `service_role` key, so [isServiceRoleKey] returns
/// false for one — but it returns false because it does not recognise the
/// format, not because the credential is unprivileged. Reading that as a pass
/// would be a false pass, so the credential the process holds is detected
/// explicitly here and the unsatisfied leg is recorded with its reason instead.
final class HostedProcessPrivilege {
  const HostedProcessPrivilege({
    required this.cleanupMode,
    required this.heldDatabaseCredential,
    required this.heldServiceRoleAdminToken,
    required this.notSatisfiedReason,
  });

  final HostedCleanupMode cleanupMode;

  /// True when the test process held a direct database credential. A database
  /// credential carries schema-wide authority, which is strictly more than an
  /// endpoint-scoped bearer, whatever its format.
  final bool heldDatabaseCredential;

  /// True when the process held a credential recognisable as service-role.
  final bool heldServiceRoleAdminToken;

  /// Why NFR-SEC-002's process-privilege leg was not satisfied, or null when it
  /// was.
  final String? notSatisfiedReason;

  bool get nfrSec002ProcessPrivilegeSatisfied => notSatisfiedReason == null;

  Map<String, Object?> toJson() => <String, Object?>{
    'cleanupMode': cleanupMode.wire,
    'processHeldDatabaseCredential': heldDatabaseCredential,
    'processHeldServiceRoleAdminToken': heldServiceRoleAdminToken,
    'nfrSec002ProcessPrivilegeSatisfied': nfrSec002ProcessPrivilegeSatisfied,
    'nfrSec002ProcessPrivilegeNotSatisfiedReason': notSatisfiedReason,
  };
}

/// The exact wording a run uses when it held a database credential.
const String kHostedDatabaseCredentialCaveat =
    'the NFR-SEC-002 process-privilege assertion was NOT satisfied for this '
    'run: the operator selected the direct Postgres cleanup path, so the test '
    'process held a database credential carrying schema-wide authority instead '
    'of an endpoint-scoped bearer, and the privileged cleanup work ran inside '
    'the test process rather than behind a sanctioned server-side endpoint. '
    'Every other assertion of this gate is unchanged.';

/// Describes, truthfully, what privileged material [config] puts in the process.
HostedProcessPrivilege describeHostedProcessPrivilege(
  HostedSupabaseGateConfig config,
) {
  final bool heldDatabase = config.processHoldsDatabaseCredential;
  final String? adminToken = config.adminToken;
  final bool heldServiceRole =
      adminToken != null && isServiceRoleKey(adminToken);
  return HostedProcessPrivilege(
    cleanupMode: config.cleanupMode,
    heldDatabaseCredential: heldDatabase,
    heldServiceRoleAdminToken: heldServiceRole,
    notSatisfiedReason: heldServiceRole
        ? 'the test process held a credential carrying service-role authority'
        : heldDatabase
        ? kHostedDatabaseCredentialCaveat
        : null,
  );
}

/// Why a selected hosted gate cannot run. Each case is a failure, not a skip.
enum HostedGateBlocker {
  missingUrl,
  malformedUrl,
  insecureUrl,
  loopbackUrl,
  missingAnonKey,
  serviceRoleAnonKey,
  missingIsolationAttestation,
  missingAdminEndpoint,
  malformedAdminEndpoint,
  insecureAdminEndpoint,
  missingAdminToken,
  serviceRoleAdminToken,
  unknownCleanupMode,
  missingDatabaseUrl,
  malformedDatabaseUrl,
  insecureDatabaseUrl,
  loopbackDatabaseUrl,
  missingPsqlContainer,
  unreachableBackend,
  cleanupUnavailable,
}

/// Why a hosted evidence result is **Blocked** rather than executed.
enum HostedGateBlockedReason {
  /// The protected selector was not chosen on this host.
  selectorAbsent('selector_absent'),

  /// The selector was chosen but the protected configuration is incomplete or
  /// refused. The run also fails.
  configurationRefused('configuration_refused'),

  /// Configuration resolved, but the project or its sanctioned admin path could
  /// not be reached. The run also fails.
  environmentUnreachable('environment_unreachable');

  const HostedGateBlockedReason(this.wire);

  final String wire;
}

/// The resolved hosted gate configuration. Holds secrets; never prints them.
final class HostedSupabaseGateConfig {
  const HostedSupabaseGateConfig({
    required this.baseUrl,
    required this.anonKey,
    required this.cleanupMode,
    this.adminEndpoint,
    this.adminToken,
    this.databaseUrl,
    this.databaseHost,
    this.psqlContainer,
  });

  /// The isolated project's API origin. Secret for redaction purposes.
  final Uri baseUrl;
  final String anonKey;

  /// Which sanctioned cleanup path the operator selected.
  final HostedCleanupMode cleanupMode;

  /// Set for [HostedCleanupMode.adminEndpoint] only.
  final Uri? adminEndpoint;

  /// Set for [HostedCleanupMode.adminEndpoint] only.
  final String? adminToken;

  /// Set for [HostedCleanupMode.directPostgres] only. Held raw rather than
  /// re-serialised from a [Uri], because a percent-encoded password must reach
  /// the client byte-for-byte. A credential: never emitted.
  final String? databaseUrl;

  /// The host [databaseUrl] reaches. Secret for redaction purposes.
  final String? databaseHost;

  /// The local container that supplies the `psql` binary for the direct path.
  /// Not the database: it only lends a client.
  final String? psqlContainer;

  String get host => baseUrl.host;

  int get port => baseUrl.hasPort ? baseUrl.port : 443;

  /// True when this process holds a database credential, which is strictly more
  /// authority than an endpoint-scoped bearer regardless of its format.
  bool get processHoldsDatabaseCredential => databaseUrl != null;

  /// The only backend description that may be emitted.
  String get redactedBackendLabel =>
      'isolated hosted Supabase project (origin redacted)';
}

/// A resolution failure with the exact operator action that fixes it.
///
/// Every message names variables, never values: a message is emitted into the
/// **Blocked** evidence artifact, so it has to be safe to publish.
final class HostedSupabaseGateFailure implements Exception {
  const HostedSupabaseGateFailure(this.blocker, this.message);

  final HostedGateBlocker blocker;
  final String message;

  @override
  String toString() => 'HostedSupabaseGateFailure(${blocker.name}): $message';
}

/// Reads the protected selector out of [environment] (the process environment by
/// default).
bool hostedGateSelected([Map<String, String>? environment]) =>
    gateSelectorEnabled(
      (environment ?? Platform.environment)[kHostedGateSelectorVariable],
    );

/// Resolves the hosted configuration, or throws [HostedSupabaseGateFailure].
///
/// Pure over [environment] so every rule is unit-testable with no hosted project
/// (`hosted_supabase_gate_test.dart`).
HostedSupabaseGateConfig resolveHostedGateConfig([
  Map<String, String>? environment,
]) {
  final Map<String, String> env = environment ?? Platform.environment;
  final Uri baseUrl = _requireRemoteHttpsOrigin(
    raw: (env[kHostedGateUrlVariable] ?? '').trim(),
    variable: kHostedGateUrlVariable,
    missing: HostedGateBlocker.missingUrl,
    malformed: HostedGateBlocker.malformedUrl,
    insecure: HostedGateBlocker.insecureUrl,
    loopback: HostedGateBlocker.loopbackUrl,
    description:
        'the API origin of the ISOLATED hosted project, e.g. '
        'https://<project-ref>.supabase.co',
  );
  final String anonKey = (env[kHostedGateAnonKeyVariable] ?? '').trim();
  if (anonKey.isEmpty) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.missingAnonKey,
      'The hosted gate is selected ($kHostedGateSelectorVariable) but '
      '$kHostedGateAnonKeyVariable is not set. Supply the project publishable/'
      'anon key through protected runtime configuration; never commit it and '
      'never use a service_role key.',
    );
  }
  if (isServiceRoleKey(anonKey)) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.serviceRoleAnonKey,
      '$kHostedGateAnonKeyVariable carries service-role authority. A client '
      'must never hold one (NFR-SEC-002): use the publishable/anon key.',
    );
  }
  if (!gateSelectorEnabled(env[kHostedGateIsolatedVariable])) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.missingIsolationAttestation,
      'Set $kHostedGateIsolatedVariable=1 to attest that the configured '
      'project is a disposable test project holding no real user data. The '
      'gate creates and deletes synthetic accounts, so it must never run '
      'against a project that serves anybody.',
    );
  }
  final HostedCleanupMode? mode = HostedCleanupMode.parse(
    env[kHostedGateCleanupModeVariable],
  );
  if (mode == null) {
    throw HostedSupabaseGateFailure(
      HostedGateBlocker.unknownCleanupMode,
      '$kHostedGateCleanupModeVariable names no known cleanup path. Use '
      '${HostedCleanupMode.adminEndpoint.wire} (the default, which keeps every '
      'privileged operation server-side) or '
      '${HostedCleanupMode.directPostgres.wire} (which puts a database '
      'credential in this process and therefore records the NFR-SEC-002 '
      'process-privilege leg as NOT satisfied).',
    );
  }
  if (mode == HostedCleanupMode.directPostgres) {
    return _resolveDirectPostgresConfig(env, baseUrl, anonKey);
  }
  final Uri adminEndpoint = _requireRemoteHttpsOrigin(
    raw: (env[kHostedGateAdminEndpointVariable] ?? '').trim(),
    variable: kHostedGateAdminEndpointVariable,
    missing: HostedGateBlocker.missingAdminEndpoint,
    malformed: HostedGateBlocker.malformedAdminEndpoint,
    insecure: HostedGateBlocker.insecureAdminEndpoint,
    // A sanctioned admin path may legitimately be tunnelled to a local
    // forwarder, so loopback is not refused here; TLS still is.
    loopback: null,
    description:
        'the sanctioned protected admin endpoint that performs the two '
        'operations a client has no RPC for (purging synthetic accounts and '
        'bumping a snapshot epoch). See '
        'docs/support/hosted-supabase-sync-gate.md for its contract. Without '
        'it a selected run FAILS rather than leaking synthetic accounts into a '
        'hosted project.',
  );
  final String adminToken = (env[kHostedGateAdminTokenVariable] ?? '').trim();
  if (adminToken.isEmpty) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.missingAdminToken,
      'The hosted gate is selected but $kHostedGateAdminTokenVariable is not '
      'set, so the sanctioned cleanup path cannot be authorized.',
    );
  }
  if (isServiceRoleKey(adminToken)) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.serviceRoleAdminToken,
      '$kHostedGateAdminTokenVariable carries service-role authority. The '
      'privileged authority belongs behind the admin endpoint, server-side; '
      'this process must hold only an endpoint-scoped bearer credential.',
    );
  }
  return HostedSupabaseGateConfig(
    baseUrl: baseUrl,
    anonKey: anonKey,
    cleanupMode: HostedCleanupMode.adminEndpoint,
    adminEndpoint: adminEndpoint,
    adminToken: adminToken,
  );
}

/// Resolves the explicitly-selected direct Postgres cleanup path.
///
/// The rules are the local gate's operator-SQL rules plus the two the hosted
/// setting adds: the connection must not point at the local stack (that would be
/// the local gate wearing a hosted label), and it must demand TLS, because the
/// exchange crosses a real network carrying account rows.
HostedSupabaseGateConfig _resolveDirectPostgresConfig(
  Map<String, String> env,
  Uri baseUrl,
  String anonKey,
) {
  final String raw = (env[kHostedGateDatabaseUrlVariable] ?? '').trim();
  if (raw.isEmpty) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.missingDatabaseUrl,
      'The direct Postgres cleanup path is selected '
      '($kHostedGateCleanupModeVariable) but $kHostedGateDatabaseUrlVariable '
      'is not set. Supply the connection string through protected runtime '
      'configuration; never commit it.',
    );
  }
  final Uri? parsed = Uri.tryParse(raw);
  if (parsed == null ||
      (parsed.scheme != 'postgres' && parsed.scheme != 'postgresql') ||
      parsed.host.isEmpty) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.malformedDatabaseUrl,
      '$kHostedGateDatabaseUrlVariable must be an absolute postgresql:// URI. '
      'A password containing a reserved character breaks URI parsing, so '
      'percent-encode it (a literal @ becomes %40) rather than pasting it '
      'verbatim.',
    );
  }
  if (_isLoopbackHost(parsed.host)) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.loopbackDatabaseUrl,
      '$kHostedGateDatabaseUrlVariable points at a loopback host, which is the '
      'LOCAL stack (docs/support/local-supabase-sync-gate.md). A loopback '
      'result is not hosted-backend evidence and must never be recorded as '
      'one. Note that the container named by '
      '$kHostedGatePsqlContainerVariable only lends its psql client; the '
      'database this connects to must be the hosted project.',
    );
  }
  if (!raw.contains('sslmode=require') &&
      !raw.contains('sslmode=verify-full')) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.insecureDatabaseUrl,
      '$kHostedGateDatabaseUrlVariable must demand TLS explicitly '
      '(sslmode=require or sslmode=verify-full). This connection crosses a '
      'real network carrying account rows, so TLS is not optional '
      '(R-SYNC-002, NFR-SEC-002).',
    );
  }
  final String container = (env[kHostedGatePsqlContainerVariable] ?? '').trim();
  if (container.isEmpty) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.missingPsqlContainer,
      'The direct Postgres cleanup path is selected but '
      '$kHostedGatePsqlContainerVariable is not set. Name the container that '
      'supplies the psql client binary (`docker ps`); it is only a client and '
      'is never the database being reached.',
    );
  }
  return HostedSupabaseGateConfig(
    baseUrl: baseUrl,
    anonKey: anonKey,
    cleanupMode: HostedCleanupMode.directPostgres,
    databaseUrl: raw,
    databaseHost: parsed.host,
    psqlContainer: container,
  );
}

Uri _requireRemoteHttpsOrigin({
  required String raw,
  required String variable,
  required HostedGateBlocker missing,
  required HostedGateBlocker malformed,
  required HostedGateBlocker insecure,
  required HostedGateBlocker? loopback,
  required String description,
}) {
  if (raw.isEmpty) {
    throw HostedSupabaseGateFailure(
      missing,
      'The hosted gate is selected ($kHostedGateSelectorVariable) but '
      '$variable is not set. It must carry $description',
    );
  }
  final Uri? parsed = Uri.tryParse(raw);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    throw HostedSupabaseGateFailure(
      malformed,
      '$variable must be an absolute https URL. It must carry $description',
    );
  }
  if (parsed.scheme != 'https') {
    throw HostedSupabaseGateFailure(
      insecure,
      '$variable must use https. A hosted exchange carries account tokens and '
      'entity payloads, so TLS is not optional (R-SYNC-002, NFR-SEC-002).',
    );
  }
  if (loopback != null && _isLoopbackHost(parsed.host)) {
    throw HostedSupabaseGateFailure(
      loopback,
      '$variable points at a loopback host, which is the LOCAL gate '
      '(docs/support/local-supabase-sync-gate.md). A loopback result is not '
      'hosted-backend evidence and must never be recorded as one.',
    );
  }
  return parsed;
}

bool _isLoopbackHost(String host) {
  final String value = host.toLowerCase();
  return value == 'localhost' ||
      value == '::1' ||
      value == '0.0.0.0' ||
      value.startsWith('127.');
}

/// A synthetic address for one throwaway hosted account of this gate run.
String syntheticHostedEmail(String role) =>
    syntheticGateEmail(kHostedSyntheticEmailDomain, role);

/// Asserts the resolved hosted project answers at all, and fails otherwise.
///
/// The failure names neither the host nor the port: the origin is a secret URL.
Future<void> requireHostedBackendReachable(
  HostedSupabaseGateConfig config,
) async {
  try {
    final Socket socket = await Socket.connect(
      config.host,
      config.port,
      timeout: const Duration(seconds: 15),
    );
    socket.destroy();
  } on SocketException catch (error) {
    throw HostedSupabaseGateFailure(
      HostedGateBlocker.unreachableBackend,
      'The hosted gate is selected but the configured project origin is not '
      'accepting connections (${error.osError?.message ?? 'refused'}). Check '
      '$kHostedGateUrlVariable and network egress, then re-run. A selected '
      'gate must never pass without a backend.',
    );
  }
}

/// Calls one sanctioned admin [operation] and returns its decoded JSON object.
///
/// The endpoint owns the privileged work; this process only asks for it. A
/// non-2xx answer, a non-JSON body, or a transport failure becomes a
/// [HostedGateBlocker.cleanupUnavailable] failure whose message carries the
/// status code but never the endpoint, the token, or the body.
Future<Map<String, Object?>> callHostedAdmin(
  HostedSupabaseGateConfig config,
  http.Client client,
  HostedAdminOperation operation, {
  Map<String, Object?> arguments = const <String, Object?>{},
}) async {
  final Uri? endpoint = config.adminEndpoint;
  final String? token = config.adminToken;
  if (endpoint == null || token == null) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.missingAdminEndpoint,
      'The sanctioned admin endpoint was asked to perform an operation for a '
      'run that did not resolve one, so no privileged work can be delegated.',
    );
  }
  http.Response response;
  try {
    response = await client.post(
      endpoint,
      headers: <String, String>{
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(<String, Object?>{
        'operation': operation.wire,
        'emailDomain': kHostedSyntheticEmailDomain,
        ...arguments,
      }),
    );
  } on http.ClientException catch (error) {
    throw HostedSupabaseGateFailure(
      HostedGateBlocker.cleanupUnavailable,
      'The sanctioned admin endpoint could not be reached for '
      '${operation.wire} (${error.message}). A selected hosted run must not '
      'create synthetic accounts it cannot delete.',
    );
  } on SocketException catch (error) {
    throw HostedSupabaseGateFailure(
      HostedGateBlocker.cleanupUnavailable,
      'The sanctioned admin endpoint could not be reached for '
      '${operation.wire} (${error.osError?.message ?? 'refused'}).',
    );
  }
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw HostedSupabaseGateFailure(
      HostedGateBlocker.cleanupUnavailable,
      'The sanctioned admin endpoint refused ${operation.wire} with status '
      '${response.statusCode}. Check $kHostedGateAdminEndpointVariable and '
      '$kHostedGateAdminTokenVariable against the contract in '
      'docs/support/hosted-supabase-sync-gate.md.',
    );
  }
  final Object? decoded = jsonDecode(response.body);
  if (decoded is! Map<String, Object?>) {
    throw HostedSupabaseGateFailure(
      HostedGateBlocker.cleanupUnavailable,
      'The sanctioned admin endpoint answered ${operation.wire} with a body '
      'that is not a JSON object.',
    );
  }
  return decoded;
}

/// Fails unless the sanctioned admin path works, BEFORE anything is created.
Future<void> requireHostedCleanupAvailable(
  HostedSupabaseGateConfig config,
  http.Client client,
) async {
  final Map<String, Object?> answer = await callHostedAdmin(
    config,
    client,
    HostedAdminOperation.health,
  );
  if (answer['ok'] != true) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.cleanupUnavailable,
      'The sanctioned admin endpoint did not report itself healthy, so the '
      'gate cannot guarantee it can delete what it is about to create.',
    );
  }
}

/// Deletes every synthetic account this gate has ever created in the configured
/// project, and everything the account owns.
///
/// Idempotent by construction: it is keyed by the reserved
/// [kHostedSyntheticEmailDomain] rather than by ids a previous run had to
/// record, so a crashed run cleans up exactly like a finished one. Returns how
/// many accounts this call deleted; a second immediate call must return zero.
Future<int> cleanupHostedSyntheticAccounts(
  HostedSupabaseGateConfig config,
  http.Client client,
) async {
  final Map<String, Object?> answer = await callHostedAdmin(
    config,
    client,
    HostedAdminOperation.purgeSyntheticAccounts,
  );
  final Object? deleted = answer['deletedAccounts'];
  if (deleted is! int) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.cleanupUnavailable,
      'The sanctioned admin endpoint did not report deletedAccounts as an '
      'integer, so cleanup cannot be proved.',
    );
  }
  return deleted;
}

/// Advances one remote profile's snapshot epoch through the sanctioned path,
/// exactly as a retention purge would, and returns the new epoch.
Future<int> bumpHostedSnapshotEpoch(
  HostedSupabaseGateConfig config,
  http.Client client,
  String remoteProfileId,
) async {
  final Map<String, Object?> answer = await callHostedAdmin(
    config,
    client,
    HostedAdminOperation.bumpSnapshotEpoch,
    arguments: <String, Object?>{'remoteProfileId': remoteProfileId},
  );
  final Object? epoch = answer['snapshotEpoch'];
  if (epoch is! int) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.cleanupUnavailable,
      'The sanctioned admin endpoint did not report snapshotEpoch as an '
      'integer, so the retention-reset leg cannot be observed.',
    );
  }
  return epoch;
}

/// The two operations a hosted client has no RPC for by design, behind whichever
/// sanctioned path the operator selected.
///
/// Both implementations are keyed by the reserved [kHostedSyntheticEmailDomain]
/// rather than by ids a previous run had to record, so a crashed run cleans up
/// exactly like a finished one.
abstract interface class HostedCleanupPath {
  /// How the emitted artifact describes this path. Never an origin or a host.
  String get sanctionedPathLabel;

  /// Fails unless the path works, BEFORE anything is created.
  Future<void> requireUsableBeforeCreation();

  /// Deletes every synthetic account in the reserved domain and everything it
  /// owns. Returns how many accounts this call deleted; a second immediate call
  /// must return zero.
  Future<int> purgeSyntheticAccounts();

  /// Advances one remote profile's snapshot epoch exactly as a retention purge
  /// would, and returns the new epoch.
  Future<int> bumpSnapshotEpoch(String remoteProfileId);
}

/// The default path: privileged authority lives behind a protected endpoint and
/// this process only asks for the work.
final class HostedAdminEndpointCleanup implements HostedCleanupPath {
  const HostedAdminEndpointCleanup(this._config, this._client);

  final HostedSupabaseGateConfig _config;
  final http.Client _client;

  @override
  String get sanctionedPathLabel => 'protected admin endpoint';

  @override
  Future<void> requireUsableBeforeCreation() =>
      requireHostedCleanupAvailable(_config, _client);

  @override
  Future<int> purgeSyntheticAccounts() =>
      cleanupHostedSyntheticAccounts(_config, _client);

  @override
  Future<int> bumpSnapshotEpoch(String remoteProfileId) =>
      bumpHostedSnapshotEpoch(_config, _client, remoteProfileId);
}

/// Runs one statement against the hosted project's database as the operator.
///
/// Modelled on the local gate's `runOperatorSql`, with one difference that
/// matters: the local gate needs no credential because `docker exec` lands
/// inside the database container, whereas here the container lends only its
/// `psql` client and the credential travels with the connection string. That is
/// exactly why a run using this path records the NFR-SEC-002 process-privilege
/// leg as not satisfied.
Future<ProcessResult> runHostedOperatorSql(
  HostedSupabaseGateConfig config,
  String sql,
) {
  final String? connection = config.databaseUrl;
  final String? container = config.psqlContainer;
  if (connection == null || container == null) {
    throw const HostedSupabaseGateFailure(
      HostedGateBlocker.missingDatabaseUrl,
      'Operator SQL was requested for a run that resolved no database '
      'connection, so the direct cleanup path is not available.',
    );
  }
  return Process.run('docker', <String>[
    'exec',
    '-i',
    container,
    'psql',
    connection,
    '-v',
    'ON_ERROR_STOP=1',
    '-t',
    '-A',
    '-c',
    sql,
  ]);
}

/// The explicitly-selected alternative: the same two operations, performed by
/// this process over a database connection it holds itself.
///
/// Choosing it is a recorded privilege caveat, never a silent one: see
/// [describeHostedProcessPrivilege] and [kHostedDatabaseCredentialCaveat].
final class HostedDirectPostgresCleanup implements HostedCleanupPath {
  const HostedDirectPostgresCleanup(this._config);

  final HostedSupabaseGateConfig _config;

  @override
  String get sanctionedPathLabel =>
      'direct Postgres operator connection held by the test process';

  @override
  Future<void> requireUsableBeforeCreation() async {
    ProcessResult result;
    try {
      result = await runHostedOperatorSql(_config, 'select 1;');
    } on ProcessException catch (error) {
      throw HostedSupabaseGateFailure(
        HostedGateBlocker.cleanupUnavailable,
        'The direct Postgres cleanup path needs `docker` to reach a psql '
        'client and it could not be started (${error.message}). A selected '
        'hosted run must not create synthetic accounts it cannot delete.',
      );
    }
    if (result.exitCode != 0) {
      throw HostedSupabaseGateFailure(
        HostedGateBlocker.cleanupUnavailable,
        'The direct Postgres cleanup path could not run SQL against the '
        'configured project (exit ${result.exitCode}). Check '
        '$kHostedGateDatabaseUrlVariable and '
        '$kHostedGatePsqlContainerVariable, then re-run. A direct connection '
        'to db.<project-ref>.supabase.co is IPv6-only on current projects, so '
        'a host without IPv6 egress must use the connection pooler instead.',
      );
    }
  }

  @override
  Future<int> purgeSyntheticAccounts() async {
    // The delete is wrapped in a final `select count(*)` rather than read off a
    // bare `returning`, because `psql` also writes its own command tag to
    // stdout even under `-t -A`; counting output lines therefore reported one
    // deleted account for an empty cleanup and made the idempotency assertion
    // unreachable (the same defect task 4.2 fixed in the local gate).
    final ProcessResult result = await runHostedOperatorSql(_config, '''
with doomed as (
  select id from auth.users where email like '%@$kHostedSyntheticEmailDomain'
), purged as (
  delete from forge.remote_profiles
   where owner_user_id in (select id from doomed)
  returning 1
), removed as (
  delete from auth.users where id in (select id from doomed)
  returning 1
)
select count(*) from removed;
''');
    if (result.exitCode != 0) {
      throw const HostedSupabaseGateFailure(
        HostedGateBlocker.cleanupUnavailable,
        'Cleanup of synthetic $kHostedSyntheticEmailDomain accounts failed '
        'over the direct Postgres path.',
      );
    }
    return _requireSingleInt(
      result,
      'Cleanup of synthetic $kHostedSyntheticEmailDomain accounts did not '
      'report a deleted-account count, so cleanup cannot be proved.',
    );
  }

  @override
  Future<int> bumpSnapshotEpoch(String remoteProfileId) async {
    final ProcessResult result = await runHostedOperatorSql(_config, '''
update forge.remote_profiles
   set snapshot_epoch = snapshot_epoch + 1
 where id = '${_requireUuid(remoteProfileId)}'
returning snapshot_epoch;
''');
    if (result.exitCode != 0) {
      throw const HostedSupabaseGateFailure(
        HostedGateBlocker.cleanupUnavailable,
        'The direct Postgres path could not advance the snapshot epoch, so the '
        'retention-reset leg cannot be observed.',
      );
    }
    return _requireSingleInt(
      result,
      'The direct Postgres path did not report a new snapshotEpoch, so the '
      'retention-reset leg cannot be observed.',
    );
  }

  /// Refuses anything that is not a bare uuid, so no caller can smuggle SQL
  /// through the one interpolated value on this path.
  String _requireUuid(String value) {
    final RegExp uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
      r'[0-9a-fA-F]{12}$',
    );
    if (!uuid.hasMatch(value)) {
      throw const HostedSupabaseGateFailure(
        HostedGateBlocker.cleanupUnavailable,
        'A remote profile id that is not a bare uuid was passed to the direct '
        'Postgres path, which only ever interpolates a uuid.',
      );
    }
    return value;
  }

  int _requireSingleInt(ProcessResult result, String message) {
    final String first = const LineSplitter()
        .convert(result.stdout.toString())
        .map((String line) => line.trim())
        .firstWhere((String line) => line.isNotEmpty, orElse: () => '');
    final int? parsed = int.tryParse(first);
    if (parsed == null) {
      throw HostedSupabaseGateFailure(
        HostedGateBlocker.cleanupUnavailable,
        message,
      );
    }
    return parsed;
  }
}

/// Builds the cleanup path [config] selected.
HostedCleanupPath resolveHostedCleanupPath(
  HostedSupabaseGateConfig config,
  http.Client client,
) => switch (config.cleanupMode) {
  HostedCleanupMode.adminEndpoint => HostedAdminEndpointCleanup(config, client),
  HostedCleanupMode.directPostgres => HostedDirectPostgresCleanup(config),
};

/// A resolved selected run: its configuration, its cleanup path, and the
/// truthful record of what privileged material the process holds.
final class HostedGateResolution {
  const HostedGateResolution({
    required this.config,
    required this.cleanup,
    required this.privilege,
  });

  final HostedSupabaseGateConfig config;
  final HostedCleanupPath cleanup;
  final HostedProcessPrivilege privilege;
}

/// Resolves the gate for a selected run: protected configuration, reachability,
/// and a proven cleanup path, each failing with the operator action that fixes
/// it.
Future<HostedGateResolution> requireSelectedHostedGate(
  http.Client client,
) async {
  final HostedSupabaseGateConfig config = resolveHostedGateConfig();
  await requireHostedBackendReachable(config);
  final HostedCleanupPath cleanup = resolveHostedCleanupPath(config, client);
  await cleanup.requireUsableBeforeCreation();
  return HostedGateResolution(
    config: config,
    cleanup: cleanup,
    privilege: describeHostedProcessPrivilege(config),
  );
}

/// The machine-readable **Blocked** hosted evidence result.
///
/// Task 3.20's report consumes this instead of inferring anything from a silent
/// skip, and the four allowed finding statuses keep `Blocked` distinct from a
/// pass. It names variables and reason codes only, so it is always safe to
/// publish.
Map<String, Object?> hostedGateBlockedEvidence({
  required HostedGateBlockedReason reason,
  String? detail,
}) => <String, Object?>{
  'schema': 'forge.sync.hosted-supabase-full-entity.v1',
  'ownerSpecTask': '3.18',
  'executionSpecTask': '5.1',
  'evidenceStatus': 'Blocked',
  'executed': false,
  'gate': 'isolated hosted Supabase release-readiness gate',
  'reason': reason.wire,
  'detail': detail ?? _defaultBlockedDetail(reason),
  'selector': kHostedGateSelectorVariable,
  'requiredConfiguration': kHostedGateRequiredVariables,
  'cleanupModeSelector': kHostedGateCleanupModeVariable,
  'alternateRequiredConfiguration': kHostedGateDirectPostgresRequiredVariables,
  'matrixDimension': 'evidence_hosted_backend',
  'hostedBackendEntitiesObserved': 0,
  'productionReadyClaimPermitted': false,
};

String _defaultBlockedDetail(HostedGateBlockedReason reason) =>
    switch (reason) {
      HostedGateBlockedReason.selectorAbsent =>
        'the protected hosted selector is absent on this host, so no hosted '
            'result exists and none may be inferred; executing the gate is '
            'task 5.1',
      HostedGateBlockedReason.configurationRefused =>
        'the hosted selector was chosen but the protected configuration was '
            'incomplete or refused, and the selected run failed',
      HostedGateBlockedReason.environmentUnreachable =>
        'the hosted project or its sanctioned admin path could not be reached, '
            'and the selected run failed',
    };

/// Writes the **Blocked** hosted evidence result and returns the file.
///
/// [path] is overridable so the hermetic rule tests can write to a temporary
/// directory instead of the shared artifact location.
Future<File> writeHostedGateBlockedEvidence({
  required HostedGateBlockedReason reason,
  String? detail,
  String path = kHostedGateEvidencePath,
}) async {
  final File artifact = File(path);
  await artifact.parent.create(recursive: true);
  await artifact.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(hostedGateBlockedEvidence(reason: reason, detail: detail))}\n',
  );
  return artifact;
}

/// Marks a test skipped because the protected selector was not chosen. The
/// message names the selector so the reason is never mistaken for a hosted
/// result, and the **Blocked** artifact above carries the machine-readable form.
void skipUnselectedHostedGate() {
  markTestSkipped(
    'the isolated hosted Supabase gate is not selected; set '
    '$kHostedGateSelectorVariable=1 with '
    '${kHostedGateRequiredVariables.join(', ')} to run it. The hosted evidence '
    'result is recorded as Blocked.',
  );
}
