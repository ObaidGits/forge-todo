# Platform limitations

Current target records are unverified and cannot be labeled Full support. Android background work, exact alarms, notification actions, and OEM restrictions vary by device. iOS background execution is opportunistic and is build-only before V1. Windows notifications and secure storage depend on package identity. Linux behavior depends on the exact distribution, desktop, package, notification daemon, accessibility stack, and Secret Service availability.

CI proves source-contract validity, compilation, Flutter tests, keyboard behavior, and semantics assertions on target runners. It cannot prove physical notification delivery, background limits, biometrics, secure storage persistence, package install/upgrade identity, screen-reader experience, signing, or performance. Those requirements are enumerated without substitution in `external-evidence.md`.

Absent secure key storage may use only the validated passphrase-wrapped fallback with disclosed degradation. If neither is available, that exact target is unsupported; plaintext databases or keys are forbidden.

## Wave 13 scope decisions

These decisions are recorded in the scope-change ADR `docs/adr/0002-wave13-scope-change-macos-windows.md` and reflected in the support/capability matrix.

- **Windows reminders are in-app-only.** Without a packaged Windows identity, OS-notification transport cannot be honestly claimed. Forge reports OS notifications unavailable on Windows, surfaces due reminders in an in-app list, and reconciles all reminder state in the encrypted store. No OS-notification delivery is claimed for Windows until a packaged identity and physical-device evidence exist.
- **macOS is a preview/unsigned, non-supported target.** macOS is runnable for contributors but is deliberately excluded from the support/capability matrix and carries no support claim. There is no notarization or signing pipeline. A future macOS support claim requires signing, notarization, and physical-device capability evidence plus an update to the scope-change ADR.
- **The consolidated product specification is the authoritative reachability record.** The requirement → task → evidence graph resolves only against it; earlier, superseded specs are retained as non-authoritative historical references.
- **The Dashboard is explainable-only.** Derived goal progress and aggregated metrics are reproducible from the user's own source records under the versioned metric policy and expose an accessible table alternative. No composite productivity score, cross-user benchmarking, or addictive streak pressure is presented (`R-INSIGHT-005`, `R-INSIGHT-006`).
