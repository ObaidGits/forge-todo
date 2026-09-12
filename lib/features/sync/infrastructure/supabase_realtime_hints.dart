/// Supabase Realtime hint source: the push half of live multi-device sync
/// (R-SYNC-003, R-SYNC-005; data-model.md §6 "Realtime is only a pull hint").
///
/// ## What this is, and deliberately is not
///
/// The outbound half of live sync already existed: a committed outbox group
/// emits `sync.outbox_committed`, and the runtime host turns that into an
/// immediate exchange, so **this** device uploads at once. The inbound half was
/// missing — [SyncRuntimeSignalSources.realtimeHints] was never supplied by the
/// composition root, so a second device only discovered a change on its next
/// foreground or periodic sync. That is the delay a user reads as "sync is
/// broken".
///
/// This closes it with a socket that carries **no data**. Every frame the server
/// sends is discarded; the only thing that escapes is a `void` tick on [hints]
/// meaning "ask the server, in order, through the cursor". That is not a
/// stylistic choice — a realtime payload is unordered, best-effort, and arrives
/// outside the cursor, so applying one directly would let a device write a row it
/// has no ordered position for and advance past changes it never saw. The hosted
/// gate already pins this: convergence must not depend on a hint arriving, and a
/// hint must never carry trusted payload.
///
/// So a lost socket costs latency, never correctness. If realtime never connects
/// at all, Forge behaves exactly as it did before this file existed.
///
/// ## Protocol
///
/// Hand-rolled Phoenix v1.0.0 JSON frames over `dart:io`'s WebSocket. Forge has
/// no Supabase SDK — the whole transport is `package:http` against PostgREST —
/// and `dart:io` covers every platform Forge ships (Android, Linux, Windows), so
/// this adds no dependency.
///
///  * connect: `wss://<host>/realtime/v1/websocket?apikey=<key>&vsn=1.0.0`
///  * join `realtime:forge:<remote_profile_id>` with a `postgres_changes`
///    subscription on `forge.change_feed`, filtered to this owner's rows;
///  * `heartbeat` on topic `phoenix` every 25s, or the server closes the socket;
///  * `access_token` re-sent in-band on refresh, so an expiring JWT does not
///    silently kill the channel.
///
/// The `access_token` MUST be the account's GoTrue JWT. Supabase silently
/// ignores a `sb_*` publishable key in that field, which would leave the channel
/// unauthorised and — because RLS then matches nothing — perfectly silent. The
/// publishable key belongs in the `apikey` URL parameter and nowhere else.
library;

// Named constructor parameters bind to private fields; the initializing-formal
// form would leak underscored parameter names into the public API.
// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:forge/features/sync/application/sync_live_hints.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';

/// The bidirectional socket this source drives, abstracted so the protocol is
/// testable without a network or a compositor.
abstract interface class RealtimeSocket {
  /// Frames received from the server, as text.
  Stream<String> get messages;

  /// Sends one text frame.
  void send(String frame);

  /// Closes the socket. Must be idempotent.
  Future<void> close();
}

/// Opens a [RealtimeSocket] for [url], or throws.
typedef RealtimeSocketConnector = Future<RealtimeSocket> Function(Uri url);

/// Production connector over `dart:io`.
final class IoRealtimeSocket implements RealtimeSocket {
  IoRealtimeSocket._(this._socket);

  static Future<RealtimeSocket> connect(Uri url) async =>
      IoRealtimeSocket._(await io.WebSocket.connect(url.toString()));

  final io.WebSocket _socket;
  bool _closed = false;

  @override
  Stream<String> get messages =>
      _socket.where((Object? frame) => frame is String).cast<String>();

  @override
  void send(String frame) {
    if (_closed) {
      return;
    }
    _socket.add(frame);
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _socket.close();
  }
}

/// Emits IDs-free pull hints when the account's change feed moves.
final class SupabaseRealtimeHintSource implements SyncLiveHints {
  SupabaseRealtimeHintSource({
    required Uri baseUrl,
    required String anonKey,
    required SupabaseSyncSession session,
    RealtimeSocketConnector? connector,
    Duration heartbeatInterval = const Duration(seconds: 25),
    List<Duration> reconnectDelays = const <Duration>[
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 10),
    ],
  }) : _baseUrl = baseUrl,
       _anonKey = anonKey,
       _session = session,
       _connect = connector ?? IoRealtimeSocket.connect,
       _heartbeatInterval = heartbeatInterval,
       _reconnectDelays = reconnectDelays;

  final Uri _baseUrl;
  final String _anonKey;
  final SupabaseSyncSession _session;
  final RealtimeSocketConnector _connect;
  final Duration _heartbeatInterval;
  final List<Duration> _reconnectDelays;

  final StreamController<void> _hints = StreamController<void>.broadcast();
  final StreamController<bool> _availability =
      StreamController<bool>.broadcast();

  RealtimeSocket? _socket;
  StreamSubscription<String>? _frames;
  Timer? _heartbeat;
  Timer? _reconnect;
  int _ref = 0;
  int _attempt = 0;
  bool _disposed = false;
  bool _subscribed = false;
  String? _joinedToken;

  /// A tick means "there may be new server changes; pull in order". It carries
  /// nothing else, by design.
  Stream<void> get hints => _hints.stream;

  /// Whether the change feed is currently being watched. False is not an error —
  /// it means live updates are degraded to periodic sync.
  Stream<bool> get availability => _availability.stream;

  /// True once the server has confirmed the Postgres subscription.
  bool get isSubscribed => _subscribed;

  /// Connects and joins, if there is an account and a link to join for.
  ///
  /// Safe to call repeatedly: a live socket is left alone. Signed out or
  /// unlinked, this is a no-op — there is no owner to filter the feed by, and a
  /// socket without one would either fail authorisation or, worse, watch rows
  /// that are not ours.
  @override
  Future<void> start() async {
    if (_disposed || _socket != null) {
      return;
    }
    final String? token = _session.accessToken;
    final RemoteProfileId? profile = _session.remoteProfileId;
    if (token == null || token.isEmpty || profile == null) {
      _publishAvailability(false);
      return;
    }

    final RealtimeSocket socket;
    try {
      socket = await _connect(_socketUrl());
    } on Object {
      // A refused connection is a latency problem, never a correctness one:
      // periodic sync still converges. Retry on the backoff ladder.
      _publishAvailability(false);
      _scheduleReconnect();
      return;
    }
    if (_disposed) {
      await socket.close();
      return;
    }

    _socket = socket;
    _joinedToken = token;
    _frames = socket.messages.listen(
      _onFrame,
      onError: (Object _) => _dropAndRetry(),
      onDone: _dropAndRetry,
      cancelOnError: false,
    );

    _send(
      topic: _topicFor(profile),
      event: 'phx_join',
      payload: <String, Object?>{
        'config': <String, Object?>{
          'broadcast': <String, Object?>{'ack': false, 'self': false},
          'presence': <String, Object?>{'enabled': false},
          'postgres_changes': <Object?>[
            <String, Object?>{
              'event': 'INSERT',
              'schema': 'forge',
              'table': 'change_feed',
              // Only this owner's feed. RLS would refuse anything else anyway;
              // the filter keeps us from being woken by another tenant's volume.
              'filter': 'remote_profile_id=eq.${profile.value}',
            },
          ],
          'private': false,
        },
        'access_token': token,
      },
    );

    _heartbeat = Timer.periodic(_heartbeatInterval, (Timer _) {
      _send(topic: 'phoenix', event: 'heartbeat');
    });
  }

  /// Re-sends the account token in-band after a refresh.
  ///
  /// Without this the channel dies when the JWT expires and only comes back on
  /// the next reconnect, so a long foreground session would quietly stop
  /// receiving hints.
  @override
  void tokenRefreshed() {
    final String? token = _session.accessToken;
    final RemoteProfileId? profile = _session.remoteProfileId;
    if (token == null || token.isEmpty || profile == null) {
      return;
    }
    if (_socket == null || token == _joinedToken) {
      return;
    }
    _joinedToken = token;
    _send(
      topic: _topicFor(profile),
      event: 'access_token',
      payload: <String, Object?>{'access_token': token},
    );
  }

  /// Closes the socket and stops watching. Idempotent.
  @override
  Future<void> stop() async {
    _reconnect?.cancel();
    _reconnect = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    await _frames?.cancel();
    _frames = null;
    final RealtimeSocket? socket = _socket;
    _socket = null;
    _subscribed = false;
    _publishAvailability(false);
    await socket?.close();
  }

  /// Permanently releases every resource this source owns.
  @override
  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _hints.close();
    await _availability.close();
  }

  Uri _socketUrl() => Uri(
    scheme: _baseUrl.scheme == 'http' ? 'ws' : 'wss',
    host: _baseUrl.host,
    port: _baseUrl.hasPort ? _baseUrl.port : null,
    path: '/realtime/v1/websocket',
    queryParameters: <String, String>{'apikey': _anonKey, 'vsn': '1.0.0'},
  );

  String _topicFor(RemoteProfileId profile) =>
      'realtime:forge:${profile.value}';

  void _send({
    required String topic,
    required String event,
    Map<String, Object?> payload = const <String, Object?>{},
  }) {
    final RealtimeSocket? socket = _socket;
    if (socket == null) {
      return;
    }
    _ref += 1;
    final String ref = '$_ref';
    socket.send(
      jsonEncode(<String, Object?>{
        'topic': topic,
        'event': event,
        'payload': payload,
        'ref': ref,
        if (event == 'phx_join' || event == 'access_token') 'join_ref': ref,
      }),
    );
  }

  /// Routes one server frame. Nothing here reads a record: the payload is
  /// deliberately never decoded past the event name.
  void _onFrame(String frame) {
    final Object? decoded;
    try {
      decoded = jsonDecode(frame);
    } on FormatException {
      // An unparseable frame is the server's problem, not a reason to tear a
      // working channel down.
      return;
    }
    if (decoded is! Map) {
      return;
    }
    final Object? event = decoded['event'];
    switch (event) {
      case 'postgres_changes':
        // The whole point. A change landed for this owner; ask for an ordered
        // pull and discard everything the frame carried.
        _attempt = 0;
        if (!_hints.isClosed) {
          _hints.add(null);
        }
      case 'phx_reply':
        _onReply(decoded['payload']);
      case 'system':
        _onSystem(decoded['payload']);
      case 'phx_error':
      case 'phx_close':
        _dropAndRetry();
    }
  }

  void _onReply(Object? payload) {
    if (payload is! Map) {
      return;
    }
    if (payload['status'] == 'ok') {
      _attempt = 0;
      return;
    }
    // A rejected join is reported and retried on the ladder; the server already
    // adds its own backoff before replying, so this must not spin.
    _subscribed = false;
    _publishAvailability(false);
    _dropAndRetry();
  }

  void _onSystem(Object? payload) {
    if (payload is! Map) {
      return;
    }
    final bool isPostgres = payload['extension'] == 'postgres_changes';
    final bool ok = payload['status'] == 'ok';
    if (isPostgres && ok) {
      _subscribed = true;
      _attempt = 0;
      _publishAvailability(true);
      return;
    }
    if (!ok) {
      _subscribed = false;
      _publishAvailability(false);
    }
  }

  void _publishAvailability(bool value) {
    if (!_availability.isClosed) {
      _availability.add(value);
    }
  }

  void _dropAndRetry() {
    if (_disposed) {
      return;
    }
    unawaited(stop().then((_) => _scheduleReconnect()));
  }

  void _scheduleReconnect() {
    if (_disposed || _reconnect != null) {
      return;
    }
    final Duration delay =
        _reconnectDelays[_attempt.clamp(0, _reconnectDelays.length - 1)];
    _attempt += 1;
    _reconnect = Timer(delay, () {
      _reconnect = null;
      unawaited(start());
    });
  }
}
