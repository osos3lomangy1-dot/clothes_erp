---
name: token-saver
description: >-
  Enforces strict token, context, and turn-budget efficiency when working on
  large Flutter/Dart repositories (especially clothes_erp / Bay3ah ERP). Use on
  multi-file tasks, large screens, debugging, or when the user asks to conserve
  tokens or avoid hitting usage limits.
---

# Token & Context Saver Playbook

Follow these rules strictly to cut token consumption by 50–70% without sacrificing accuracy or safety:

## 1. Locate First, Read Small Slices Only
- **Never** read entire large files (`pos_screen.dart` ~9k lines, `system_settings_screen.dart` ~6.9k lines, `excel_workbook_service.dart` ~4.4k lines, `app_database.dart` ~1.6k lines, `installments_facade_impl.dart` ~2k lines).
- Always run a targeted PowerShell `Select-String` (or `git diff`) first to get exact line numbers, piped with `| Select-Object -First 20` so output never floods context.
- Read only the exact 40–100 line range around the target symbol using `read_file(StartLine, EndLine)`.
- **Never re-read** lines already in your context unless you edited them.

## 2. Batch Independent Tool Calls
- Combine independent `read_file`, `Select-String`, and non-overlapping `edit_file` calls into **one parallel turn** instead of sequential one-by-one turns.
- When updating multiple files for one feature, prepare all edits together once the interfaces are known.

## 3. Keep Terminal & Test Output Compact
- Always use `flutter test --reporter compact` (never verbose expanded logs unless debugging a specific failure).
- During iteration, run **only the targeted test file(s)** and `flutter analyze <modified_files>`. Run the full `flutter test` suite only once at the final pre-release gate.
- On Windows PowerShell, remember `rg` is not installed — use `Select-String` and `Get-ChildItem`, and join commands with `;` (not `&&`).

## 4. Bay3ah ERP Fast-Lookup Cheat Sheet (Skip Re-Discovery)
- **No DB Schema Changes:** Extra contract/plan/setting data lives in `app_meta` (`installment_promissory_notes`, `installments.plans_meta`, `updates.channel`, `idempotency.tx.<opId>`).
- **Customers without phone:** Stored as `__NO_PHONE__<id>` to satisfy SQLite `UNIQUE`; check `CustomerEntity.isRealPhoneValue`.
- **Git Push on Windows:** Use `git -c http.sslBackend=schannel push origin main` when local OpenSSL CA fails.
- **Release Flow:** `push` to `main` publishes **Beta** (`Pre-release` + `version_beta.json`); `Promote Beta to Production (Fast)` publishes **Stable** (`version.json` + Google Drive Setup `.exe`).

## 5. Concise Communication
- Reply in short, direct bullet points with clickable `file://` links.
- Do not paste large code blocks or repeat full summaries of edits already shown unless asked.
