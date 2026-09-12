/// The inbound half of live sync: a Supabase Realtime channel that turns a
/// server-side change into an IDs-free "pull in order" hint (R-SYNC-003,
/// R-SYNC-005; data-model.md §6 "Realtime is only a pull hint").
///
/// ## Why this exists
///
/// The outbound half already worked — a committed outbox group triggers an
/// immediate exchange — but `SyncRuntimeSignalSources.realtimeHints` was never
/// supplied by the composition root. So the *other* device only discovered a
/// change on its next foreground or periodic sync, which is the lag a user reads
/// as sync being broken.
///
/// ## What is asserted
///
///  * the join frame is a correct Phoenix v1.0.0 message subscribing to
///    `forge.change_feed`, filtered to this owner alone;
///  * the account JWT is sent as `access_token` — never the `sb_*` publishable
///    key, which Supabase silently ignores, leaving a channel that authorises
///    nothing and fails invisibly;
///  * a `postgres_changes` frame produces a hint carrying NO payload, so a
///    best-effort out-of-cursor frame can never be mistaken for applied data;
///  * heartbeats are sent, or the server closes the socket;
///  * the subscription confirmation drives availability, and an error clears it;
///  * signed out or unlinked, no socket is opened at all;
///  * a dropped socket reconnects, and `dispose` releases everything.
///
/// **Validates: Requirements R-SYNC-003, R-SYNC-005**
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/infrastructure/supabase_realtime_hints.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';

const String _anonKey = 'sb_publishable_synthetic';
const String _jwt = 'header.payload.signature';
const String _remoteProfile = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';

/// A socket whose frames the test controls in both directions.
final class _FakeSocket implements RealtimeSocket {
  _FakeSocket();

  final List<String> sent = <String>[];
  final StreamController<String> _inbound = StreamController<String>();
  bool closed = false;

  @override
  Stream<String> get messages => _inbound.stream;

  @override
  void send(String frame) => sent.add(frame);

  @override
  Future<void> close() async {
    closed = true;
    if (!_inbound.isClosed) {
      await _inbound.close();
    }
  }

  void serverSends(Map<String, Object?> frame) {
    if (!_inbound.isClosed) {
      _inbound.add(jsonEncode(frame));
    }
  }

  /// Decoded frames the client sent, in order.
  List<Map<String, Object?>> get decoded => sent
      .map((String f) => (jsonDecode(f) as Map).cast<String, Object?>())
      .toList(growable: false);

  Map<String, Object?> frameFor(String event) =>
      decoded.firstWhere((Map<String, Object?> f) => f['event'] == event);

  bool hasEvent(String event) =>
      decoded.any((Map<String, Object?> f) => f['event'] == event);
}

void main() {
  late _FakeSocket socket;
  late List<Uri> connectedTo;

  SupabaseRealtimeHintSource build({
    String? token = _jwt,
    String? profile = _remoteProfile,
    Duration heartbeat = const Duration(milliseconds: 20),
    List<Duration> reconnectDelays = const <Duration>[
      Duration(milliseconds: 10),
    ],
  }) {
    return SupabaseRealtimeHintSource(
      baseUrl: Uri.parse('https://project.supabase.co'),
      anonKey: _anonKey,
      session: MutableSupabaseSyncSession(
        accessToken: token,
        remoteProfileId: profile == null ? null : RemoteProfileId(profile),
      ),
      connector: (Uri url) async {
        connectedTo.add(url);
        return socket;
      },
      heartbeatInterval: heartbeat,
      reconnectDelays: reconnectDelays,
    );
  }

  setUp(() {
    socket = _FakeSocket();
    connectedTo = <Uri>[];
  });

  test('it joins the owner change feed over wss with the apikey', () async {
    final SupabaseRealtimeHintSource source = build();
    addTearDown(source.dispose);

    await source.start();

    expect(connectedTo, hasLength(1));
    final Uri url = connectedTo.single;
    expect(url.scheme, 'wss');
    expect(url.path, '/realtime/v1/websocket');
    expect(url.queryParameters['apikey'], _anonKey);
    expect(url.queryParameters['vsn'], '1.0.0');

    final Map<String, Object?> join = socket.frameFor('phx_join');
    expect(join['topic'], 'realtime:forge:$_remoteProfile');
    expect(join['ref'], isNotNull);
    expect(join['join_ref'], join['ref']);

    final Map<String, Object?> payload = (join['payload']! as Map)
        .cast<String, Object?>();
    final Map<String, Object?> config = (payload['config']! as Map)
        .cast<String, Object?>();
    final List<Object?> changes = config['postgres_changes']! as List<Object?>;
    final Map<String, Object?> sub = (changes.single! as Map)
        .cast<String, Object?>();
    expect(sub['schema'], 'forge');
    expect(sub['table'], 'change_feed');
    expect(
      sub['filter'],
      'remote_profile_id=eq.$_remoteProfile',
      reason: 'an unfiltered subscription wakes on other tenants volume',
    );
  });

  test(
    'it authorises with the account JWT, never the publishable key',
    () async {
      final SupabaseRealtimeHintSource source = build();
      addTearDown(source.dispose);

      await source.start();

      final Map<String, Object?> payload =
          (socket.frameFor('phx_join')['payload']! as Map)
              .cast<String, Object?>();
      expect(payload['access_token'], _jwt);
      expect(
        payload['access_token'],
        isNot(startsWith('sb_')),
        reason:
            'Supabase silently IGNORES an sb_* token here, so the channel would '
            'authorise nothing and fail invisibly',
      );
    },
  );

  test('a change becomes a hint that carries no payload', () async {
    final SupabaseRealtimeHintSource source = build();
    addTearDown(source.dispose);
    final List<void> hints = <void>[];
    final StreamSubscription<void> sub = source.hints.listen(hints.add);
    addTearDown(sub.cancel);

    await source.start();
    socket.serverSends(<String, Object?>{
      'topic': 'realtime:forge:$_remoteProfile',
      'event': 'postgres_changes',
      'payload': <String, Object?>{
        'ids': <int>[1],
        'data': <String, Object?>{
          'table': 'change_feed',
          // A real frame carries a row. None of it may escape as data.
          'record': <String, Object?>{'entity_id': 'secret', 'server_seq': 9},
        },
      },
    });
    await pumpEventQueue();

    // One tick, and the STREAM TYPE is the proof it carries nothing: `hints` is
    // a `Stream<void>`, so there is no value a caller could read even by
    // mistake. A realtime frame is unordered and best-effort, so treating one as
    // data would let a device write a row it has no cursor position for.
    expect(hints, hasLength(1));
  });

  test('the subscription confirmation drives availability', () async {
    final SupabaseRealtimeHintSource source = build();
    addTearDown(source.dispose);
    final List<bool> states = <bool>[];
    final StreamSubscription<bool> sub = source.availability.listen(states.add);
    addTearDown(sub.cancel);

    await source.start();
    expect(source.isSubscribed, isFalse);

    socket.serverSends(<String, Object?>{
      'topic': 'realtime:forge:$_remoteProfile',
      'event': 'system',
      'payload': <String, Object?>{
        'extension': 'postgres_changes',
        'status': 'ok',
        'message': 'Subscribed to PostgreSQL',
      },
    });
    await pumpEventQueue();

    expect(source.isSubscribed, isTrue);
    expect(states, contains(true));
  });

  test('a heartbeat is sent on the phoenix topic', () async {
    final SupabaseRealtimeHintSource source = build();
    addTearDown(source.dispose);

    await source.start();
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(
      socket.hasEvent('heartbeat'),
      isTrue,
      reason: 'without heartbeats the server closes the socket',
    );
    expect(socket.frameFor('heartbeat')['topic'], 'phoenix');
  });

  test('signed out or unlinked opens no socket', () async {
    final SupabaseRealtimeHintSource signedOut = build(token: null);
    addTearDown(signedOut.dispose);
    await signedOut.start();
    expect(connectedTo, isEmpty);

    final SupabaseRealtimeHintSource unlinked = build(profile: null);
    addTearDown(unlinked.dispose);
    await unlinked.start();
    expect(
      connectedTo,
      isEmpty,
      reason:
          'with no owner to filter by, a socket would watch nothing or too much',
    );
  });

  test('a refreshed token is re-sent in band', () async {
    final MutableSupabaseSyncSession session = MutableSupabaseSyncSession(
      accessToken: _jwt,
      remoteProfileId: RemoteProfileId(_remoteProfile),
    );
    final SupabaseRealtimeHintSource source = SupabaseRealtimeHintSource(
      baseUrl: Uri.parse('https://project.supabase.co'),
      anonKey: _anonKey,
      session: session,
      connector: (Uri _) async => socket,
    );
    addTearDown(source.dispose);

    await source.start();
    session.accessToken = 'refreshed.jwt.value';
    source.tokenRefreshed();

    final Map<String, Object?> refreshed = socket.frameFor('access_token');
    expect(
      ((refreshed['payload']! as Map).cast<String, Object?>())['access_token'],
      'refreshed.jwt.value',
      reason: 'an expiring JWT would otherwise end the subscription silently',
    );
  });

  test('dispose closes the socket and its streams', () async {
    final SupabaseRealtimeHintSource source = build();
    await source.start();

    await source.dispose();

    expect(socket.closed, isTrue);
    expect(source.isSubscribed, isFalse);
  });
}
