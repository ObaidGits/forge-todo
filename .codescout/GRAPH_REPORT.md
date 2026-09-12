# CodeScout — Graph Report

> Auto-generated architectural overview. No LLM tokens used.

## 📊 Statistics

| Metric | Value |
|--------|-------|
| Nodes | 247 |
| Edges | 306 |
| Avg connections/file | 2.5 |
| Max fan-in | 28 |
| Max fan-out | 17 |

## 🏛️ God Nodes (highest connectivity)

These files are the backbone of the project — many other files depend on them.

- **tool/release/evidence_registry.py** — 29 connections (hub (many depend on it))
- **docs/support/sync-hardening-evidence-report.md** — 21 connections (orchestrator (imports many))
- **lib/features/README.md** — 18 connections (hub (many depend on it))
- **docs/generated/repository-contract.md** — 17 connections (orchestrator (imports many))
- **README.md** — 14 connections (module)
- **tool/release/release_governance.py** — 11 connections (hub (many depend on it))
- **tool/trace_contract.py** — 11 connections (hub (many depend on it))
- **docs/support/external-evidence.md** — 9 connections (hub (many depend on it))

## 🏘️ Communities (file clusters)

### docs/evidence
docs/evidence module (168 files)

- ARCHITECTURE.md
- CONTRIBUTING.md
- DEVELOPMENT.md
- PRIVACY.md
- README.md
- SECURITY.md
- SUPPORT.md
- THIRD_PARTY_NOTICES.md
- config/README.md
- docs/RELEASE.md
- ... and 158 more

### docs/evidence
docs/evidence module (7 files)

- docs/evidence/ui-baseline/README.md
- docs/evidence/ui-baseline/accessibility-snapshot.md
- docs/evidence/ui-baseline/artifacts/README.md
- docs/evidence/ui-baseline/capture-runbook.md
- docs/evidence/ui-baseline/component-inventory.md
- docs/evidence/ui-baseline/heuristic-evaluation.md
- docs/evidence/ui-baseline/performance-baseline.md

### tool/probes
tool/probes module (6 files)

- docs/evidence/BENCHMARK-PROFILE.md
- tool/probes/benchmark_profile/README.md
- tool/probes/benchmark_profile/generator.py
- tool/probes/benchmark_profile/profile.py
- tool/probes/benchmark_profile/test_generator.py
- tool/probes/benchmark_profile/test_profile.py

### tool/ios
tool/ios module (6 files)

- android/app/src/main/kotlin/app/forge/forge/widgets/README.md
- ios/ForgeWidgets/README.md
- ios/ShareExtension/README.md
- lib/features/widgets/README.md
- tool/ios/add_app_extension_targets.py
- tool/ios/verify_app_extension_targets.py

### tool
tool module (5 files)

- tool/apply_supabase_migrations.py
- tool/check_rpc_signature.py
- tool/expose_forge_schema.py
- tool/inspect_supabase_state.py
- tool/verify_rpc_as_authenticated.py

### docs/evidence
docs/evidence module (3 files)

- docs/evidence/ACCESSIBILITY-CAPABILITY-MATRIX.md
- tool/release/accessibility_capability_matrix.py
- tool/tests/test_accessibility_capability_matrix.py

### docs/evidence
docs/evidence module (3 files)

- docs/evidence/tranche-c/MANUAL-EVIDENCE-MATRIX.md
- docs/evidence/tranche-c/README.md
- docs/evidence/tranche-c/RELEASE-PROMOTION-READINESS.md

### docs/evidence
docs/evidence module (2 files)

- docs/evidence/KEYVAULT-STATE-MACHINE.md
- tool/probes/key_vault_compatibility/README.md

### docs/evidence
docs/evidence module (2 files)

- docs/evidence/SCHEDULING-COMPATIBILITY.md
- tool/probes/scheduling_compatibility/README.md

### docs/evidence
docs/evidence module (2 files)

- docs/evidence/tranche-a/MANUAL-EVIDENCE-MATRIX.md
- docs/evidence/tranche-a/README.md

### docs/evidence
docs/evidence module (2 files)

- docs/evidence/tranche-b/MANUAL-EVIDENCE-MATRIX.md
- docs/evidence/tranche-b/README.md

### docs/evidence
docs/evidence module (2 files)

- docs/evidence/tranche-c/DEFINITION-OF-DONE.md
- docs/evidence/tranche-c/PREMIUM-QUALITY-RUBRIC.md

### tool/maintenance
tool/maintenance module (2 files)

- tool/maintenance/maintenance_monitoring.py
- tool/tests/test_maintenance_monitoring.py

### tool/probes
tool/probes module (2 files)

- tool/probes/ux_accessibility/probe.py
- tool/probes/ux_accessibility/test_probe.py

### tool/tests
Test files (2 files)

- tool/tests/test_wave0_gate.py
- tool/wave0_gate.py

### root
root module (1 files)

- UI_UX_Redesign.md

### docs/adr
docs/adr module (1 files)

- docs/adr/0000-template.md

### docs/adr
docs/adr module (1 files)

- docs/adr/0003-sync-content-encryption.md

### docs/adr
docs/adr module (1 files)

- docs/adr/0007-automatic-conflict-resolution.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/SQLITE-ENCRYPTION-COMPARISON.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/UX-ACCESSIBILITY-REVIEW.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/spike-template.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-a/ORIGINALITY-REVIEW.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-a/RATIFICATION-STUDIES.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-b/DEFINITION-OF-DONE.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-b/ORIGINALITY-REVIEW.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-b/PREMIUM-QUALITY-RUBRIC.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-b/RATIFICATION-STUDIES.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-c/ORIGINALITY-REVIEW.md

### docs/evidence
docs/evidence module (1 files)

- docs/evidence/tranche-c/RATIFICATION-STUDIES.md

### docs/governance
docs/governance module (1 files)

- docs/governance/scope-change-template.md

### ios/Flutter
ios/Flutter module (1 files)

- ios/Flutter/ephemeral/flutter_lldb_helper.py

### ios/Runner
ios/Runner module (1 files)

- ios/Runner/Assets.xcassets/LaunchImage.imageset/README.md

### lib/features
lib/features module (1 files)

- lib/features/_template/application/README.md

### lib/features
lib/features module (1 files)

- lib/features/_template/domain/README.md

### lib/features
lib/features module (1 files)

- lib/features/_template/infrastructure/README.md

### lib/features
lib/features module (1 files)

- lib/features/_template/presentation/README.md

### lib/features
lib/features module (1 files)

- lib/features/focus/README.md

### tool
tool module (1 files)

- tool/icon_audit.py

### tool
tool module (1 files)

- tool/make_tray_ico.py

### tool
tool module (1 files)

- tool/make_tray_icon.py

### tool/probes
tool/probes module (1 files)

- tool/probes/linux_build_compatibility/README.md

### tool/probes
tool/probes module (1 files)

- tool/probes/linux_build_compatibility/bundle_manifest.py

### tool/tests
Test files (1 files)

- tool/tests/test_flutter_scaffold.py

### tool/widgets
tool/widgets module (1 files)

- tool/widgets/check_signer_vectors.py

### root
root module (1 files)

- AGENTS.md

### root
root module (1 files)

- CLAUDE.md

### android/app
android/app module (1 files)

- android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java

## ❓ Suggested Questions

Questions this graph is well-positioned to answer:

- What is the responsibility of release/evidence_registry.py and why does everything depend on it?
- How do docs/evidence and docs/evidence interact?
- What is the data flow between release/evidence_registry.py and support/sync-hardening-evidence-report.md?
- Which files would be affected if I refactor the most-connected module?
- Is plugins/GeneratedPluginRegistrant.java still needed or is it dead code?

---
*Generated by CodeScout • 9/12/2026 • Zero tokens used*
