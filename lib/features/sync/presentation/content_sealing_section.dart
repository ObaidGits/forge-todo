/// The content-encryption surface on the Account & sync screen (R-SYNC-007).
///
/// Four states, each saying only what is true:
///
///  * **off** — offer to turn sealing on, and state the recovery obligation up
///    front rather than after the user has committed.
///  * **showing recovery code** — the code, once, with an explicit acknowledgement.
///  * **locked** — the account seals content but the key is not in memory, so sync
///    is *blocked*. This says so plainly instead of appearing idle.
///  * **active** — sealing is live, with the honest caveat that anything synced
///    before it was enabled is still readable until a re-upload.
///
/// Copy follows this screen's existing convention of direct English literals
/// rather than l10n, matching `account_sync_screen.dart`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/sync/presentation/content_sealing_controller.dart';
import 'package:forge/features/sync/presentation/content_sealing_providers.dart';

/// Identifies the section for widget tests.
const Key contentSealingSectionKey = ValueKey<String>('content-sealing');

final class ContentSealingSection extends ConsumerStatefulWidget {
  const ContentSealingSection({super.key});

  @override
  ConsumerState<ContentSealingSection> createState() =>
      _ContentSealingSectionState();
}

class _ContentSealingSectionState extends ConsumerState<ContentSealingSection> {
  final TextEditingController _passphrase = TextEditingController();
  final TextEditingController _recoveryCode = TextEditingController();
  bool _usingRecoveryCode = false;

  @override
  void dispose() {
    _passphrase.dispose();
    _recoveryCode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<ContentSealingViewState> async = ref.watch(
      contentSealingControllerProvider,
    );
    final ContentSealingViewState? view = async.value;
    if (view == null || view.stage == ContentSealingStage.unavailable) {
      // Sealing is not wired in this build; the section collapses rather than
      // offering a control that cannot work.
      return const SizedBox.shrink();
    }

    return Section(
      key: contentSealingSectionKey,
      state: const SectionViewState(title: 'Content encryption'),
      intents: const _NoopIntents(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ..._body(context, view),
          if (view.errorMessage != null) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _Message(view.errorMessage!, isError: true),
          ],
        ],
      ),
    );
  }

  List<Widget> _body(BuildContext context, ContentSealingViewState view) =>
      switch (view.stage) {
        ContentSealingStage.unavailable => const <Widget>[],
        ContentSealingStage.off => _off(view),
        ContentSealingStage.showingRecoveryCode => _recoveryCodeShown(view),
        ContentSealingStage.locked => _locked(view),
        ContentSealingStage.active => _active(context, view),
      };

  List<Widget> _off(ContentSealingViewState view) => <Widget>[
    const Text(
      'Encrypt your content on this device before it is uploaded, so the '
      'backend operator cannot read it.',
    ),
    const SizedBox(height: ForgeSpacing.xs),
    // Stated before committing, not after: the obligation is the real cost of
    // this feature and burying it would be the dishonest ordering.
    const Text(
      'You will get a recovery code once. If you lose both your passphrase and '
      'that code, the data on this device stays fine — but the copy on the '
      'backend becomes unreadable.',
    ),
    const SizedBox(height: ForgeSpacing.sm),
    _PassphraseField(
      controller: _passphrase,
      label: 'Choose a passphrase (at least 12 characters)',
      enabled: !view.busy,
    ),
    const SizedBox(height: ForgeSpacing.sm),
    FilledButton(
      key: const ValueKey<String>('content-sealing-enable'),
      onPressed: view.busy
          ? null
          : () => unawaited(
              ref
                  .read(contentSealingControllerProvider.notifier)
                  .enable(
                    _passphrase.text,
                    // Measured, not assumed: an account that has never synced has no
                    // cleartext history on the server, so it must not be warned about
                    // one. Warning regardless would train the user to ignore it.
                    accountHasSyncedBefore: ref.read(
                      accountHasSyncedBeforeProvider,
                    ),
                  ),
            ),
      child: Text(view.busy ? 'Encrypting…' : 'Turn on content encryption'),
    ),
  ];

  List<Widget> _recoveryCodeShown(ContentSealingViewState view) => <Widget>[
    const Text(
      'Write this recovery code down and keep it somewhere safe. It is shown '
      'once and cannot be retrieved later.',
    ),
    const SizedBox(height: ForgeSpacing.sm),
    Container(
      key: const ValueKey<String>('content-sealing-recovery-code'),
      width: double.infinity,
      padding: const EdgeInsets.all(ForgeSpacing.md),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).colorScheme.outline),
        borderRadius: const BorderRadius.all(Radius.circular(ForgeRadii.card)),
      ),
      child: SelectableText(
        view.recoveryCode?.formatted ?? '',
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          letterSpacing: 1.5,
        ),
      ),
    ),
    const SizedBox(height: ForgeSpacing.sm),
    FilledButton(
      key: const ValueKey<String>('content-sealing-ack-code'),
      onPressed: () => ref
          .read(contentSealingControllerProvider.notifier)
          .acknowledgeRecoveryCode(),
      child: const Text('I have saved this code'),
    ),
  ];

  List<Widget> _locked(ContentSealingViewState view) => <Widget>[
    // Named as a blocked state, not an idle one: sync genuinely will not run.
    _Message(
      'This account encrypts synced content, and the key is locked. Syncing is '
      'paused until you unlock it — Forge will not upload readable content.',
      isError: false,
    ),
    const SizedBox(height: ForgeSpacing.sm),
    if (_usingRecoveryCode)
      _PassphraseField(
        controller: _recoveryCode,
        label: 'Recovery code',
        enabled: !view.busy,
        obscure: false,
      )
    else
      _PassphraseField(
        controller: _passphrase,
        label: 'Passphrase',
        enabled: !view.busy,
      ),
    const SizedBox(height: ForgeSpacing.sm),
    Wrap(
      spacing: ForgeSpacing.sm,
      runSpacing: ForgeSpacing.xs,
      children: <Widget>[
        FilledButton(
          key: const ValueKey<String>('content-sealing-unlock'),
          onPressed: view.busy
              ? null
              : () {
                  final ContentSealingController controller = ref.read(
                    contentSealingControllerProvider.notifier,
                  );
                  // The controller owns the busy flag and its own error
                  // reporting, so the button does not await the (deliberately
                  // slow) Argon2id derivation.
                  unawaited(
                    _usingRecoveryCode
                        ? controller.unlockWithRecoveryCode(_recoveryCode.text)
                        : controller.unlockWithPassphrase(_passphrase.text),
                  );
                },
          child: Text(view.busy ? 'Unlocking…' : 'Unlock'),
        ),
        TextButton(
          key: const ValueKey<String>('content-sealing-toggle-method'),
          onPressed: view.busy
              ? null
              : () => setState(() => _usingRecoveryCode = !_usingRecoveryCode),
          child: Text(
            _usingRecoveryCode
                ? 'Use passphrase instead'
                : 'Use recovery code instead',
          ),
        ),
      ],
    ),
  ];

  List<Widget> _active(
    BuildContext context,
    ContentSealingViewState view,
  ) => <Widget>[
    const Text(
      'Content encryption is on. New changes are encrypted on this '
      'device before upload.',
    ),
    // The honest caveat. Enabling does not reach backwards, so an account that
    // synced before turning this on still has readable history on the
    // backend; saying "your content is encrypted" flat would be wrong about
    // exactly the data the user cares most about.
    if (!view.transition.mayClaimContentProtected) ...<Widget>[
      const SizedBox(height: ForgeSpacing.xs),
      _Message(
        'Anything synced before you turned this on is still readable on the '
        'backend. It stays that way until it is re-uploaded.',
        isError: false,
      ),
    ],
    const SizedBox(height: ForgeSpacing.xs),
    // Always present, in both states: the metadata caveat is mandatory in the
    // sealed trust model and must not be reachable only by scrolling elsewhere.
    Text(
      view.disclosure.factCopy.entries
              .where(
                (MapEntry<Object, String> entry) =>
                    entry.value.contains('operator CAN still see'),
              )
              .map((MapEntry<Object, String> entry) => entry.value)
              .firstOrNull ??
          'The operator can still see which items exist, when they changed, '
              'and which fields changed — encryption hides what your data '
              'says, not that it exists.',
      style: Theme.of(context).textTheme.bodySmall,
    ),
    const SizedBox(height: ForgeSpacing.sm),
    Wrap(
      spacing: ForgeSpacing.sm,
      runSpacing: ForgeSpacing.xs,
      children: <Widget>[
        OutlinedButton(
          key: const ValueKey<String>('content-sealing-lock'),
          onPressed: () =>
              ref.read(contentSealingControllerProvider.notifier).lock(),
          child: const Text('Lock key'),
        ),
      ],
    ),
  ];
}

final class _PassphraseField extends StatelessWidget {
  const _PassphraseField({
    required this.controller,
    required this.label,
    required this.enabled,
    this.obscure = true,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final bool obscure;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    enabled: enabled,
    obscureText: obscure,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
    ),
  );
}

final class _Message extends StatelessWidget {
  const _Message(this.text, {required this.isError});

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(
          child: Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            size: 18,
            color: isError ? colors.error : colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: ForgeSpacing.xs),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: isError ? colors.error : null,
            ),
          ),
        ),
      ],
    );
  }
}

final class _NoopIntents implements SectionIntents {
  const _NoopIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}
