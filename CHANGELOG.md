# Changelog

## 0.3.0 (2026-12-31)
- Agent skill `skills/safe-deploy`, installable as a Claude Code plugin or by copying the folder.
- Fix: `EXCLUDE` patterns are no longer expanded against the current folder (`*.log` could miss files
  under `LOCAL_DIR`).
- Change: naming an excluded file (including `.ftpdeploy` and other built-in exclusions) on the command
  line is now an error instead of uploading it. File names containing `..` are refused.
- Fix: `restore --dry-run` no longer performs the restore; it prints the plan without connecting.
- Change: unsupported option combinations (`list --dry-run`, `restore --all`, two STAMPs, `--all` with
  file names) are usage errors.
- Fix: a file that exists but cannot be read is no longer recorded as absent (which made `restore`
  delete it). Absence is confirmed by a directory listing, otherwise the deploy stops.
- Fix: after a size mismatch following the rename, the backed-up version is put back.

## 0.2.0 (2026-11-02)
- GitHub Action (`action.yml`): state cached between runs, backups stay on the runner, tested in CI.
- Host compatibility report form and a per-scenario table (worked / failed with report link / not tried); netcup test recorded as #2.

## 0.1.1 (2026-10-23)
- Fix #1: `restore` now removes restored files from `.ftpdeploy-state`, so the next normal deploy
  uploads them again instead of reporting "Nothing changed". Regression tests added.
- Docs: describe the tool as atomic *per file*, not across the whole deploy.

## 0.1.0 (2026-10-23)
- First release: backup before upload, hidden extension-preserving temp file + size check + rename (temp deleted on failure), health-check rollback,
  `restore` (re-uploads old files, deletes files the deploy added), incremental deploys by SHA-256,
  `--dry-run`, `--all`, `list`, `PASSWORD_CMD`, `PLAIN_FALLBACK_EXT`, `REMOTE_TEMP_DIR` (temp uploads
  outside the web root, checked before deploying), owner-only local backups, failed-cleanup reporting.
- Fix: random temp-name generation no longer hangs where SIGPIPE is ignored (found by CI on macOS).
