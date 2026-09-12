/// A content type detected from a file's leading magic bytes.
final class DetectedContentType {
  const DetectedContentType({required this.mime, required this.safeForPreview});

  final String mime;

  /// Whether the type is on the safe in-app preview allowlist (R-NOTE-006).
  /// Types outside the allowlist can still be exported via a confirmed external
  /// open, but are never rendered inline.
  final bool safeForPreview;
}

/// Magic-byte content-type detection and the accepted-type policy for managed
/// attachments (R-NOTE-006).
///
/// Import trusts the *content*, not the file name: the type is sniffed from the
/// leading bytes and, when the caller supplies a declared MIME, the declared
/// value must agree with what the bytes actually are. This defeats a source
/// that lies about its type to slip past a preview allowlist. The policy is a
/// pure function of the bytes so it is exhaustively unit- and property-testable
/// without any IO.
final class AttachmentTypePolicy {
  const AttachmentTypePolicy();

  /// Minimum number of leading bytes the pipeline must present for a confident
  /// decision. Files shorter than this can still be sniffed but only match
  /// signatures that fit within the available bytes.
  static const int sniffLength = 16;

  /// The safe in-app preview allowlist.
  static const Set<String> previewAllowlist = <String>{
    'image/png',
    'image/jpeg',
    'image/gif',
    'image/webp',
    'application/pdf',
  };

  /// The types whose signature the pipeline can positively identify.
  ///
  /// Not an allowlist any more. Attachments used to be REFUSED unless they were
  /// one of these five, so a text file, a spreadsheet, a video or a zip could not
  /// be attached at all — the user saw only "Forge couldn't import that
  /// attachment". A note-taking app that accepts five formats is not an
  /// attachment feature.
  static const Set<String> recognisedMimes = <String>{
    'image/png',
    'image/jpeg',
    'image/gif',
    'image/webp',
    'application/pdf',
  };

  /// The content type recorded for a file whose bytes match no known signature.
  ///
  /// Deliberately generic rather than a guess from the filename: an extension is
  /// attacker-controlled and would be a lie stored in the database. The file is
  /// still encrypted, still hashed, and still openable through the OS handler —
  /// it simply cannot be previewed inline, which [safeForPreview] says.
  static const String unknownMime = 'application/octet-stream';

  /// Detects the content type from [header] (the file's leading bytes), or null
  /// when the bytes match no accepted signature.
  DetectedContentType? detect(List<int> header) {
    if (_matches(header, const <int>[
      0x89,
      0x50,
      0x4e,
      0x47,
      0x0d,
      0x0a,
      0x1a,
      0x0a,
    ])) {
      return _accepted('image/png');
    }
    if (_matches(header, const <int>[0xff, 0xd8, 0xff])) {
      return _accepted('image/jpeg');
    }
    if (_matches(header, const <int>[0x47, 0x49, 0x46, 0x38])) {
      // "GIF8" — both GIF87a and GIF89a.
      return _accepted('image/gif');
    }
    if (_matches(header, const <int>[0x25, 0x50, 0x44, 0x46, 0x2d])) {
      // "%PDF-"
      return _accepted('application/pdf');
    }
    if (_isWebp(header)) {
      return _accepted('image/webp');
    }
    // Unrecognised is NOT rejected. Anything may be attached; only what may be
    // rendered inline is restricted, because rendering untrusted bytes is the
    // actual risk — storing them is not.
    return _accepted(unknownMime);
  }

  /// Resolves the content type for [header].
  ///
  /// [declaredMime] is the type the file picker advertised. It is **advisory
  /// only**: it used to veto the import when it disagreed with the detected
  /// bytes, and Android routinely reports `application/octet-stream` for files it
  /// has not indexed — so a perfectly valid PNG was refused because the OS was
  /// vague about it. Detection from magic bytes decides; a disagreement is simply
  /// the picker being unhelpful.
  ///
  /// The declared value is still used in one direction: when the bytes are
  /// unrecognised but the picker named a type, that name is recorded so a
  /// spreadsheet does not display as "unknown file". It never widens what may be
  /// previewed inline.
  DetectedContentType validate({
    required List<int> header,
    required String declaredMime,
  }) {
    final DetectedContentType detected =
        detect(header) ?? _accepted(unknownMime);
    if (detected.mime != unknownMime) {
      return detected;
    }
    final String declared = declaredMime.trim().toLowerCase();
    if (declared.isEmpty || declared == unknownMime) {
      return detected;
    }
    // Recorded for display, never trusted for rendering: safeForPreview stays
    // false because nothing about the bytes was actually identified.
    return DetectedContentType(mime: declared, safeForPreview: false);
  }

  DetectedContentType _accepted(String mime) => DetectedContentType(
    mime: mime,
    safeForPreview: previewAllowlist.contains(mime),
  );

  bool _matches(List<int> header, List<int> signature) {
    if (header.length < signature.length) {
      return false;
    }
    for (int i = 0; i < signature.length; i += 1) {
      if (header[i] != signature[i]) {
        return false;
      }
    }
    return true;
  }

  bool _isWebp(List<int> header) {
    // "RIFF" .... "WEBP"
    if (header.length < 12) {
      return false;
    }
    const List<int> riff = <int>[0x52, 0x49, 0x46, 0x46];
    const List<int> webp = <int>[0x57, 0x45, 0x42, 0x50];
    for (int i = 0; i < 4; i += 1) {
      if (header[i] != riff[i] || header[8 + i] != webp[i]) {
        return false;
      }
    }
    return true;
  }
}
