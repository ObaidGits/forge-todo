/// Shared typed presentation primitives for the Forge Foundry component library
/// (`UXR-CMP-001`, `UXR-CMP-002`).
///
/// These are the small, dependency-free value types the shared components pass
/// across the view-state/intent boundary. They are **presentation-only**: they
/// never touch database tables, network adapters, secure storage, or platform
/// plugins, and they own no controllers or focus nodes (`UXR-CMP-001`). The
/// route/controller layer converts durable application state into these values
/// and implements the intents that return them.
library;

import 'package:flutter/foundation.dart';
import 'package:forge/core/domain/local_date.dart';

/// An opaque route/record identifier passed between the controller and a
/// component. Presentation never parses or derives meaning from the string; it
/// is round-tripped verbatim so route shape/IDs stay opaque (matches the design
/// `OpaqueRouteId` extension type).
extension type const OpaqueRouteId(String value) {}

/// The typed outcome of a single-flight commit intent (`UXR-CMP-002`).
///
/// A `CommitResult` is only ever produced **after** the local transaction has
/// resolved: [CommitCommitted] means the local write committed, while
/// [CommitValidationFailure] and [CommitFailure] both mean nothing durable
/// changed. Components use the sealed shape to render committed/validation/
/// failure feedback without knowing how the commit was performed.
@immutable
sealed class CommitResult<T> {
  const CommitResult();

  /// Whether this result represents a durable local commit.
  bool get isCommitted => this is CommitCommitted<T>;
}

/// The commit succeeded and is durable in the local source of truth.
@immutable
final class CommitCommitted<T> extends CommitResult<T> {
  const CommitCommitted(this.value);

  /// The committed value (e.g. the toggled row's opaque id).
  final T value;
}

/// The commit was rejected by validation; no durable change occurred.
@immutable
final class CommitValidationFailure<T> extends CommitResult<T> {
  const CommitValidationFailure(this.message);

  /// The already-localized validation message.
  final String message;
}

/// The commit failed (e.g. a storage error); no durable change occurred.
@immutable
final class CommitFailure<T> extends CommitResult<T> {
  const CommitFailure(this.message);

  /// The already-localized failure message.
  final String message;
}

/// The mutually-exclusive due-date intents a task/record can hold (matches the
/// design `DueIntent` sealed hierarchy).
///
/// The hierarchy makes it **structurally impossible** to hold both a
/// date-only ([FloatingDueDate]) and an absolute-instant ([ExactDueInstant])
/// due form at the same time: a value is exactly one subtype. A
/// [FloatingDueDate] is therefore never silently converted to an instant — the
/// two persist to different columns (`due_date` vs `due_at`) and switching mode
/// is always an explicit user intent, never an implicit coercion.
@immutable
sealed class DueIntent {
  const DueIntent();
}

/// No due date is set.
@immutable
final class NoDueIntent extends DueIntent {
  const NoDueIntent();

  @override
  bool operator ==(Object other) => other is NoDueIntent;

  @override
  int get hashCode => (NoDueIntent).hashCode;
}

/// A timezone-free calendar date, persisted as `due_date`. It is never
/// converted to an absolute instant.
@immutable
final class FloatingDueDate extends DueIntent {
  const FloatingDueDate(this.date);

  /// The timezone-free calendar date.
  final LocalDate date;

  @override
  bool operator ==(Object other) =>
      other is FloatingDueDate && other.date == date;

  @override
  int get hashCode => Object.hash(FloatingDueDate, date);
}

/// An absolute instant (UTC) paired with the IANA timezone it is displayed in,
/// persisted as `due_at`.
@immutable
final class ExactDueInstant extends DueIntent {
  const ExactDueInstant({
    required this.instantUtc,
    required this.displayTimeZone,
  });

  /// The absolute instant, always in UTC.
  final DateTime instantUtc;

  /// The IANA timezone id the instant is displayed in (e.g. `America/New_York`).
  final String displayTimeZone;

  @override
  bool operator ==(Object other) =>
      other is ExactDueInstant &&
      other.instantUtc == instantUtc &&
      other.displayTimeZone == displayTimeZone;

  @override
  int get hashCode => Object.hash(ExactDueInstant, instantUtc, displayTimeZone);
}

/// Whether a [DueIntent] is consistent with an editor's current mode.
///
/// In date-only mode a due intent may only be [NoDueIntent] or
/// [FloatingDueDate]; in exact-time mode it may only be [NoDueIntent] or
/// [ExactDueInstant]. This guards the "never stores both forms / never converts
/// a floating date to an instant" invariant at the boundary.
bool dueIntentMatchesMode(DueIntent intent, {required bool exactTime}) {
  return switch (intent) {
    NoDueIntent() => true,
    FloatingDueDate() => !exactTime,
    ExactDueInstant() => exactTime,
  };
}
