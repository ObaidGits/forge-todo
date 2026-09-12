/// The account avatar: a cached provider photo when one is available, initials
/// otherwise.
///
/// The photo path is deliberately awkward to use wrong. There is no URL-taking
/// image widget here — the only way in is an [AvatarImageCache], which fetches
/// once per device and serves bytes from disk afterwards. Handing a provider URL
/// to a network image widget instead would contact the identity provider on every
/// paint of the app chrome, turning an app that boots with zero network egress
/// into one that reports every app-open and every navigation.
///
/// Initials are not a placeholder to be replaced; they are the steady state. A
/// provider avatar URL rotates and expires, so "no photo" recurs over the life of
/// an install and must look intentional rather than broken.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:forge/core/domain/avatar_image_cache.dart';
import 'package:forge/core/ui/components/forge_initials_avatar.dart';

/// A circular account avatar over [ForgeInitialsAvatar].
final class ForgeAccountAvatar extends StatefulWidget {
  const ForgeAccountAvatar({
    required this.displayName,
    required this.cache,
    this.avatarUrl,
    this.diameter = ForgeInitialsAvatarTokens.compactDiameter,
    super.key,
  });

  /// The display name the initials fall back to.
  final String displayName;

  /// Resolves [avatarUrl] to cached bytes. [NullAvatarImageCache] is the default
  /// everywhere a real cache is not wired, which keeps this widget's contract
  /// non-nullable and its behaviour identical to initials-only.
  final AvatarImageCache cache;

  /// The provider avatar URL, or null when the account has none.
  final String? avatarUrl;

  final double diameter;

  @override
  State<ForgeAccountAvatar> createState() => _ForgeAccountAvatarState();
}

class _ForgeAccountAvatarState extends State<ForgeAccountAvatar> {
  Uint8List? _bytes;

  /// The URL the current [_bytes] belong to, so a changed URL invalidates them
  /// rather than showing the previous account's face.
  String? _loadedFor;

  @override
  void initState() {
    super.initState();
    unawaited(_resolve());
  }

  @override
  void didUpdateWidget(ForgeAccountAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatarUrl != widget.avatarUrl) {
      unawaited(_resolve());
    }
  }

  Future<void> _resolve() async {
    final String? url = widget.avatarUrl;
    if (url == null) {
      // Drop any previously loaded image immediately: this is the sign-out path,
      // and continuing to show the face of an account that is no longer signed in
      // would misrepresent the device as still linked.
      if (_bytes != null || _loadedFor != null) {
        setState(() {
          _bytes = null;
          _loadedFor = null;
        });
      }
      return;
    }
    final Uint8List? loaded = await widget.cache.load(url);
    if (!mounted) {
      return;
    }
    // Guards against a slow first request landing after the URL changed again.
    if (widget.avatarUrl != url) {
      return;
    }
    setState(() {
      _bytes = loaded;
      _loadedFor = url;
    });
  }

  @override
  Widget build(BuildContext context) {
    final Uint8List? bytes = _bytes;
    if (bytes == null) {
      return ForgeInitialsAvatar(
        displayName: widget.displayName,
        diameter: widget.diameter,
      );
    }
    final ColorScheme colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: widget.diameter,
      child: ClipOval(
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: colors.outlineVariant,
              width: ForgeInitialsAvatarTokens.borderWidth,
            ),
          ),
          child: Image.memory(
            bytes,
            fit: BoxFit.cover,
            width: widget.diameter,
            height: widget.diameter,
            // A cached file can still be corrupt (a truncated write from an
            // older build, a filesystem fault). Decoding failure falls back to
            // initials rather than showing Flutter's broken-image glyph.
            errorBuilder:
                (BuildContext context, Object error, StackTrace? stack) =>
                    ForgeInitialsAvatar(
                      displayName: widget.displayName,
                      diameter: widget.diameter,
                    ),
            // The bytes are already local, so there is no fade to stage; a
            // transition here would flash on every rebuild of the chrome.
            gaplessPlayback: true,
          ),
        ),
      ),
    );
  }
}
