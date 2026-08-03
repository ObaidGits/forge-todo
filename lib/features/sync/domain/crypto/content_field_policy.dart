/// Which replicated field values are user content, and therefore sealed before
/// they cross the wire (R-SYNC-002, R-SYNC-004, R-SYNC-007).
///
/// End-to-end content encryption and server-side disjoint-field merge look like
/// they cannot coexist: `R-SYNC-004` requires the server to maintain per-field
/// versions "sufficient for disjoint-field merge" and to preserve losing values
/// in a durable server-side conflict artifact, and a server cannot merge what it
/// cannot read.
///
/// They coexist because **the merge never needed the values**. Disjoint-field
/// merge is decided entirely by field *names* and per-field *version numbers*:
/// two devices that touched different field names merge without either value
/// being inspected, and a same-field collision is decided by the deterministic
/// version policy, not by comparing contents. So the wire keeps the structure
/// legible and seals only the payload values:
///
/// | The server still sees        | The server can no longer read |
/// |------------------------------|-------------------------------|
/// | entity ids and foreign keys  | titles, bodies, notes         |
/// | field **names** that changed | descriptions, labels          |
/// | per-field version numbers    | numeric measurements          |
/// | timestamps and positions     | enum/status values            |
/// | operation kind and ordering  | anything else replicated      |
///
/// A same-field conflict artifact still preserves every losing value exactly as
/// `R-SYNC-004` requires — the server stores the losing **ciphertext**, and the
/// client decrypts both sides to present the choice. Nothing about the artifact's
/// durability or completeness changes; only its legibility to the operator does.
///
/// ## The default is sealed
///
/// Classification is **fail-closed by inversion**: every replicated field is
/// treated as content and sealed *unless* it is explicitly named structural.
/// Enumerating the content fields instead would mean a newly added column leaks
/// in plaintext until someone remembers to classify it — a silent privacy
/// regression. With this direction the same oversight costs a little merge
/// granularity and nothing else, which is the failure worth having. It matches
/// the replication manifest's existing "unknown territory is never serialized"
/// stance.
///
/// This is pure domain policy: no crypto, no Drift, no Flutter.
library;

/// Why one field is exempt from sealing. Recorded so the exemption list reads as
/// a set of reasons rather than an unexplained allowlist, and so a reviewer can
/// judge each entry against the thing it enables.
enum StructuralFieldReason {
  /// An identifier or foreign key. Must stay legible so the server can order
  /// parent-before-child and so typed appliers can resolve references
  /// (R-SYNC-004).
  identity,

  /// A row/field version or client revision counter. This is the input to
  /// disjoint-field merge itself (R-SYNC-004).
  version,

  /// A timestamp used for ordering and retention windows (R-SYNC-008).
  timestamp,

  /// An explicit ordering key within a parent collection. Sealing it would make
  /// a reorder unmergeable without a full round trip.
  ordering,
}

/// The classification of one replicated field for content sealing.
enum ContentFieldClass {
  /// The value is sealed before it crosses the wire. The field NAME still
  /// travels in the clear so per-field merge continues to work.
  sealed,

  /// The value crosses the wire in the clear because the protocol itself needs
  /// to read it. Every exemption carries a [StructuralFieldReason].
  structural,
}

/// Decides which replicated field values are sealed.
///
/// Deliberately name-driven rather than entity-driven: the structural vocabulary
/// (`*_id`, `*_at_utc`, `row_version`, `position`, ...) is consistent across the
/// schema, so one rule set covers every entity and a new entity is correctly
/// classified the moment it is replicated, with no per-entity registration to
/// forget.
abstract final class ContentFieldPolicy {
  /// Exact field names that are structural, with the reason each is exempt.
  static const Map<String, StructuralFieldReason> exactStructuralFields =
      <String, StructuralFieldReason>{
        // Identity.
        'id': StructuralFieldReason.identity,
        'profile_id': StructuralFieldReason.identity,
        'remote_profile_id': StructuralFieldReason.identity,
        'parent_id': StructuralFieldReason.identity,
        'entity_type': StructuralFieldReason.identity,
        // Versioning — the merge inputs themselves.
        'row_version': StructuralFieldReason.version,
        'server_version': StructuralFieldReason.version,
        'client_revision': StructuralFieldReason.version,
        'field_versions': StructuralFieldReason.version,
        'schema_version': StructuralFieldReason.version,
        // Ordering.
        'position': StructuralFieldReason.ordering,
        'sort_order': StructuralFieldReason.ordering,
        'order_index': StructuralFieldReason.ordering,
        'sequence': StructuralFieldReason.ordering,
      };

  /// Suffixes that make a field structural regardless of entity.
  ///
  /// `_id` covers every foreign key without enumerating them, which is what
  /// keeps a newly replicated entity correctly classified on arrival.
  static const Map<String, StructuralFieldReason> structuralSuffixes =
      <String, StructuralFieldReason>{
        '_id': StructuralFieldReason.identity,
        '_ids': StructuralFieldReason.identity,
        '_at_utc': StructuralFieldReason.timestamp,
        '_at_utc_micros': StructuralFieldReason.timestamp,
        '_version': StructuralFieldReason.version,
      };

  /// Field names that *look* structural by suffix but carry user content, so the
  /// suffix rule must not exempt them.
  ///
  /// This is the one direction of the policy that can leak, so it is kept
  /// deliberately tiny and every entry is a considered exception. A free-text
  /// field whose name happens to end in a structural suffix belongs here.
  static const Set<String> contentDespiteStructuralSuffix = <String>{
    // A user-authored external reference is content: it can name a person, a
    // private host, or a document title.
    'external_id',
    'source_id',
    'provider_id',
  };

  /// The classification of [field].
  static ContentFieldClass classOf(String field) {
    if (contentDespiteStructuralSuffix.contains(field)) {
      return ContentFieldClass.sealed;
    }
    if (exactStructuralFields.containsKey(field)) {
      return ContentFieldClass.structural;
    }
    for (final String suffix in structuralSuffixes.keys) {
      if (field.endsWith(suffix)) {
        return ContentFieldClass.structural;
      }
    }
    // Fail closed: anything unrecognized is content.
    return ContentFieldClass.sealed;
  }

  /// Whether [field]'s value is sealed before it crosses the wire.
  static bool isSealed(String field) =>
      classOf(field) == ContentFieldClass.sealed;

  /// Whether [field]'s value crosses the wire in the clear.
  static bool isStructural(String field) =>
      classOf(field) == ContentFieldClass.structural;

  /// Why [field] is exempt from sealing, or null when it is sealed.
  static StructuralFieldReason? structuralReason(String field) {
    if (!isStructural(field)) {
      return null;
    }
    final StructuralFieldReason? exact = exactStructuralFields[field];
    if (exact != null) {
      return exact;
    }
    for (final MapEntry<String, StructuralFieldReason> entry
        in structuralSuffixes.entries) {
      if (field.endsWith(entry.key)) {
        return entry.value;
      }
    }
    return null;
  }

  /// Partitions [fields] into the sealed and structural names, both sorted so
  /// the wire ordering stays deterministic.
  static ({List<String> sealed, List<String> structural}) partition(
    Iterable<String> fields,
  ) {
    final List<String> sealed = <String>[];
    final List<String> structural = <String>[];
    for (final String field in fields) {
      (isSealed(field) ? sealed : structural).add(field);
    }
    sealed.sort();
    structural.sort();
    return (sealed: sealed, structural: structural);
  }
}
