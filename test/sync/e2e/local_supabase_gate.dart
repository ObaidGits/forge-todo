/// The explicit selector, configuration, and cleanup for the local Supabase
/// end-to-end gate (task 3.17; bugfix clauses 1.9, 1.10, 1.12, 2.9, 2.10, 2.12,
/// 3.10, 3.12).
///
/// ## Why a selector at all
///
/// `flutter test test/` must stay hermetic: it runs with no network, no docker,
/// and no backend. A test that quietly skips when a backend is missing is
/// therefore the only honest default — but the same silence is exactly what made
/// the previous local gate worthless as evidence, because a maintainer who
/// *intended* to run it against a live backend got a green run that proved
/// nothing.
///
/// So the two cases are separated:
///
///  * selector absent → the gate is skipped, and says so. This is the default
///    unit-suite path and never touches the network.
///  * selector present → the gate MUST run. An unreachable backend, missing
///    configuration, or unusable cleanup path is a **failure**, never a skip.
///
/// The selector is an environment variable rather than a `--dart-define`
/// because the gate also has to reach `docker` for its operator-side cleanup,
/// which already puts it in `Platform.environment` territory:
///
/// ```sh
/// FORGE_LOCAL_SUPABASE_GATE=1 \
/// FORGE_LOCAL_SUPABASE_URL=http://127.0.0.1:54321 \
/// FORGE_LOCAL_SUPABASE_ANON_KEY="$(supabase status -o env \
///   | sed -n 's/^ANON_KEY="\(.*\)"$/\1/p')" \
/// flutter test --no-pub test/sync/e2e/
/// ```
///
/// No credential is committed: both the URL and the publishable key come from
/// the environment, and a missing one fails the selected gate instead of falling
/// back to a baked-in default.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'supabase_gate_shared.dart';

export 'supabase_gate_shared.dart'
    show SensitiveValueScanner, gateSelectorEnabled, isServiceRoleKey;

/// Set to `1`/`true` to select the local-backend gate.
const String kGateSelectorVariable = 'FORGE_LOCAL_SUPABASE_GATE';

/// The local Supabase API origin, e.g. `http://127.0.0.1:54321`.
const String kGateUrlVariable = 'FORGE_LOCAL_SUPABASE_URL';

/// The local publishable (anon) key. Never a `service_role` secret.
const String kGateAnonKeyVariable = 'FORGE_LOCAL_SUPABASE_ANON_KEY';

/// Overrides the local database container used for operator-side cleanup.
const String kGateDbContainerVariable = 'FORGE_LOCAL_SUPABASE_DB_CONTAINER';

/// The default local database container name `supabase start` creates for this
/// project (`supabase/config.toml` → `project_id`).
const String kDefaultDbContainer = 'supabase_db_forge-todo';

/// The synthetic e-mail domain every account this gate creates belongs to.
///
/// Cleanup keys off this domain, which is why it must never be a real one:
/// `.invalid` is reserved by RFC 2606 and can never resolve.
const String kSyntheticEmailDomain = 'forge-local-gate.invalid';

/// The synthetic account password. Not a credential: it authenticates only
/// throwaway accounts on a local, loopback-only dev backend, and cleanup deletes
/// them.
const String kSyntheticPassword = kSyntheticGatePassword;

/// Why a selected gate cannot run. Each case is a failure, not a skip.
enum LocalGateBlocker {
  missingUrl,
  missingAnonKey,
  malformedUrl,
  serviceRoleKey,
  unreachableBackend,
  cleanupUnavailable,
}

/// The resolved gate configuration.
final class LocalSupabaseGateConfig {
  const LocalSupabaseGateConfig({
    required this.baseUrl,
    required this.anonKey,
    required this.dbContainer,
  });

  final Uri baseUrl;
  final String anonKey;
  final String dbContainer;

  String get host => baseUrl.host;

  int get port => baseUrl.hasPort
      ? baseUrl.port
      : baseUrl.scheme == 'https'
      ? 443
      : 80;
}

/// A resolution failure with the exact operator action that fixes it.
final class LocalSupabaseGateFailure implements Exception {
  const LocalSupabaseGateFailure(this.blocker, this.message);

  final LocalGateBlocker blocker;

  /// Actionable, and free of the key/token values themselves.
  final String message;

  @override
  String toString() => 'LocalSupabaseGateFailure(${blocker.name}): $message';
}

/// Reads the selector out of [environment] (the process environment by
/// default).
bool localGateSelected([Map<String, String>? environment]) =>
    gateSelectorEnabled(
      (environment ?? Platform.environment)[kGateSelectorVariable],
    );

/// Resolves the gate configuration, or throws [LocalSupabaseGateFailure].
///
/// Pure over [environment] so the resolution rules themselves are unit-testable
/// without a backend.
LocalSupabaseGateConfig resolveLocalGateConfig([
  Map<String, String>? environment,
]) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String url = (env[kGateUrlVariable] ?? '').trim();
  if (url.isEmpty) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.missingUrl,
      'The local-backend gate is selected ($kGateSelectorVariable) but '
      '$kGateUrlVariable is not set. Set it to the API origin printed by '
      '`supabase status` (locally http://127.0.0.1:54321).',
    );
  }
  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.malformedUrl,
      '$kGateUrlVariable must be an absolute origin such as '
      'http://127.0.0.1:54321.',
    );
  }
  final String anonKey = (env[kGateAnonKeyVariable] ?? '').trim();
  if (anonKey.isEmpty) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.missingAnonKey,
      'The local-backend gate is selected ($kGateSelectorVariable) but '
      '$kGateAnonKeyVariable is not set. Use the publishable/anon key from '
      '`supabase status`; never a service_role key.',
    );
  }
  if (isServiceRoleKey(anonKey)) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.serviceRoleKey,
      '$kGateAnonKeyVariable carries service-role authority. A client must '
      'never hold one (NFR-SEC-002): use the publishable/anon key.',
    );
  }
  final String container = (env[kGateDbContainerVariable] ?? '').trim();
  return LocalSupabaseGateConfig(
    baseUrl: parsed,
    anonKey: anonKey,
    dbContainer: container.isEmpty ? kDefaultDbContainer : container,
  );
}

/// Asserts the resolved backend is actually listening, and fails otherwise.
Future<void> requireBackendReachable(LocalSupabaseGateConfig config) async {
  try {
    final Socket socket = await Socket.connect(
      config.host,
      config.port,
      timeout: const Duration(seconds: 5),
    );
    socket.destroy();
  } on SocketException catch (error) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.unreachableBackend,
      'The local-backend gate is selected but ${config.host}:${config.port} '
      'is not accepting connections (${error.osError?.message ?? 'refused'}). '
      'Start it with `supabase start` (and `supabase db reset` to apply '
      'supabase/migrations), then re-run. A selected gate must never pass '
      'without a backend.',
    );
  }
}

/// Runs one SQL statement as the local database operator.
///
/// The gate's own client work never uses this path: it exists only for the
/// out-of-band operations a backend operator performs (bumping a snapshot epoch
/// on a retention purge, deleting synthetic accounts), for which the client has
/// no RPC by design. It reaches the database through `docker exec` on the local
/// container rather than a connection string, so no database credential is
/// needed or stored.
Future<ProcessResult> runOperatorSql(
  LocalSupabaseGateConfig config,
  String sql,
) => Process.run('docker', <String>[
  'exec',
  '-i',
  config.dbContainer,
  'psql',
  '-U',
  'postgres',
  '-d',
  'postgres',
  '-v',
  'ON_ERROR_STOP=1',
  '-t',
  '-A',
  '-c',
  sql,
]);

/// Fails unless the operator-side cleanup path works, because a gate that
/// cannot clean up leaks synthetic accounts into the next run.
Future<void> requireCleanupAvailable(LocalSupabaseGateConfig config) async {
  ProcessResult result;
  try {
    result = await runOperatorSql(config, 'select 1;');
  } on ProcessException catch (error) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.cleanupUnavailable,
      'The local-backend gate needs `docker` to reach the local database '
      'container for its idempotent cleanup, and it could not be started '
      '(${error.message}).',
    );
  }
  if (result.exitCode != 0) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.cleanupUnavailable,
      'The local-backend gate could not run SQL in container '
      '${config.dbContainer}. Set $kGateDbContainerVariable to the local '
      'database container name (`docker ps`) and re-run.',
    );
  }
}

/// Deletes every synthetic account this gate has ever created, and everything
/// the account owns, without depending on the previous run having finished.
///
/// Idempotent by construction: it is keyed by the reserved
/// [kSyntheticEmailDomain] rather than by ids a previous run had to record, it
/// deletes nothing else, and deleting an empty set is a no-op. `forge` data is
/// removed through the `owner_user_id` foreign key cascade from
/// `forge.remote_profiles`, so a partially created profile cleans up the same
/// way a complete one does.
/// The deletion is wrapped in a final `select count(*)` rather than read off a
/// bare `returning`, because `psql` also writes its own command tag (`DELETE 0`)
/// to stdout even under `-t -A`. Counting output lines therefore reported one
/// deleted account for an empty cleanup, which made the idempotency assertion
/// (`secondPreCleanRows == 0`) unreachable against a real backend. A single
/// parsed integer has no such ambiguity.
Future<int> cleanupSyntheticAccounts(LocalSupabaseGateConfig config) async {
  final ProcessResult result = await runOperatorSql(config, '''
with doomed as (
  select id from auth.users where email like '%@$kSyntheticEmailDomain'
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
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.cleanupUnavailable,
      'Cleanup of synthetic $kSyntheticEmailDomain accounts failed in '
      'container ${config.dbContainer}.',
    );
  }
  final String deleted = const LineSplitter()
      .convert(result.stdout.toString())
      .map((String line) => line.trim())
      .firstWhere((String line) => line.isNotEmpty, orElse: () => '');
  final int? count = int.tryParse(deleted);
  if (count == null) {
    throw LocalSupabaseGateFailure(
      LocalGateBlocker.cleanupUnavailable,
      'Cleanup of synthetic $kSyntheticEmailDomain accounts did not report a '
      'deleted-account count, so cleanup cannot be proved.',
    );
  }
  return count;
}

/// A synthetic address for one throwaway account of this gate run.
String syntheticEmail(String role) =>
    syntheticGateEmail(kSyntheticEmailDomain, role);

/// Resolves the gate for a selected run: configuration, reachability, and a
/// usable cleanup path, each failing with the operator action that fixes it.
Future<LocalSupabaseGateConfig> requireSelectedGate() async {
  final LocalSupabaseGateConfig config = resolveLocalGateConfig();
  await requireBackendReachable(config);
  await requireCleanupAvailable(config);
  return config;
}

/// Marks a test skipped because the selector was not chosen. The message names
/// the selector so the reason is never mistaken for a backend result.
void skipUnselectedGate() {
  markTestSkipped(
    'the local Supabase gate is not selected; set $kGateSelectorVariable=1 '
    'with $kGateUrlVariable and $kGateAnonKeyVariable to run it',
  );
}

// The redaction scanner, the service-role rule, the selector parser, and the
// synthetic-identity rule are shared with the hosted gate and re-exported above
// from `supabase_gate_shared.dart`, so both gates hold one policy.
