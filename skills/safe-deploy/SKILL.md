---
name: safe-deploy
description: Safely deploy to shared hosting and undo it. Use for "deploy to shared hosting", "upload site via FTP / FTPS", "the upload broke my live site", "roll back a deploy", "restore previous version", "no SSH on my hosting", and before uploading any file to an FTP-only web host (hosts such as netcup, IONOS, Strato, All-Inkl or cPanel / Plesk plans are common examples). Backs up the live files, uploads to a temp name, checks the size, renames into place.
---

# Safe deploy over FTP / FTPS

Use [ftp-safe-deploy](https://github.com/yunustopalogullari-sudo/ftp-safe-deploy), a single Bash script (needs `bash`, `curl`, and `sha256sum` or `shasum`).

**Not for:** hosts where SSH/rsync, git deploy or a platform CLI is available (use those), or SFTP (the tool speaks only `ftp` and `ftps`, explicit TLS).

Compatibility with a given host: only what the "Host compatibility" table in the project's README says. Do not promise more.

## Hard rules

- Never overwrite live files with raw `ftp`, `lftp`, `curl -T` or a FileZilla-style upload.
- Never deploy without a remote backup of the files being replaced. If the backup step fails, stop; do not work around it.
- Never put the password on a command line, in `.ftpdeploy`, or in any committed file, and do not ask the user to paste it into the chat.
- Never delete remote files unless the user asked. (`restore` removes files that the restored deploy had added; tell the user which.)
- Do not add `--insecure` to `CURL_EXTRA` or switch `ftps` to `ftp` (cleartext password) to get past an error without the user's agreement.

## 1. Get the script

If `ftp-safe-deploy` is not on `PATH`, look for `../../ftp-safe-deploy` relative to this file (plugin install or repo clone) and run it with `bash`. If you only have this skill folder, install it as the README says (use another writable path if `/usr/local/bin` is not writable):

```bash
curl -fsSL https://raw.githubusercontent.com/yunustopalogullari-sudo/ftp-safe-deploy/main/ftp-safe-deploy \
  -o /usr/local/bin/ftp-safe-deploy && chmod +x /usr/local/bin/ftp-safe-deploy
```

## 2. Configure

Ask the user for host, FTP user, remote path, local folder and a health-check URL. Never guess the remote path. Create `.ftpdeploy` in the project root (no inline comments):

```ini
FTP_HOST=ftp.example.com
FTP_USER=web123
REMOTE_DIR=httpdocs
REMOTE_TEMP_DIR=fsd-tmp
LOCAL_DIR=.
PROTOCOL=ftps
HEALTH_URLS=https://example.com/
EXCLUDE=*.log .env node_modules/* tests/*
PASSWORD_CMD=security find-generic-password -a web123 -s my-ftp -w
```

- `REMOTE_DIR` and `REMOTE_TEMP_DIR` are relative to the FTP login folder. `REMOTE_TEMP_DIR` should be outside the web root (it must not be inside `REMOTE_DIR`); without it, in-flight files may be reachable over HTTP.
- Other keys: `FTP_PORT`, `PLAIN_FALLBACK_EXT`, `CURL_EXTRA`. Unknown keys are an error.
- Password: `$FTP_PASSWORD`, else the output of `PASSWORD_CMD`, else an interactive prompt. The user sets one of the first two (`PASSWORD_CMD` can call Keychain, `pass`, Doppler, 1Password CLI ...). In a non-interactive shell the prompt fails with `empty password`.
- `PASSWORD_CMD` is executed as a shell command: do not run a `.ftpdeploy` from an untrusted source unread.
- Add `.ftpdeploy`, `.ftpdeploy-state` and `.deploy-backups/` to `.gitignore`.
- Run every command from this same folder: config, state and backups are looked up there.

## 3. Deploy

```bash
ftp-safe-deploy --dry-run            # list what would be uploaded
ftp-safe-deploy                      # files changed since the last successful deploy
ftp-safe-deploy index.php css/a.css  # only these files (paths relative to LOCAL_DIR)
ftp-safe-deploy --all                # everything, ignoring the change state
```

1. **Read the dry-run list.** It does not connect to the server, so it checks neither password nor remote path. The first run lists every file in `LOCAL_DIR`; `.gitignore` is not honoured. Stop if it shows secrets or files that do not belong on the web.
   - `EXCLUDE` patterns match the path relative to `LOCAL_DIR`. Naming an excluded file on the command line is an error and nothing is uploaded; do not work around it by editing `EXCLUDE` unless the user asks.
2. **First deploy to a new remote path:** before the real one, deploy one new harmless file (`ftp-safe-deploy fsd-check.txt`), fetch its public URL, then `ftp-safe-deploy restore STAMP` removes it again. If the URL does not show it, the path is wrong: ask the user.
3. Deploy, with a command timeout long enough to finish. Keep the `STAMP` from the output.
4. Read `.deploy-backups/STAMP/manifest`: `present` means backed up, `absent` means a server listing did not show the file, so `restore` will delete it. If a file that should exist is `absent`, stop, do not restore, and check `REMOTE_DIR` with the user.
5. Check the live URL yourself. The health check only looks at the HTTP status (2xx/3xx), so a blank page or error text with status 200 passes. Check the content.
6. Tell the user the exact undo command, with the folder to run it in: `ftp-safe-deploy restore STAMP`.

## Undo

```bash
ftp-safe-deploy list            # backups, oldest first
ftp-safe-deploy restore --dry-run STAMP  # list what would be restored and deleted; does not connect
ftp-safe-deploy restore STAMP   # undo that deploy; without STAMP: the latest complete one
```

- `restore` changes the live site at once, so run it with `--dry-run` first. It does not back up what it overwrites. (Version 0.2.0 and older ignore `--dry-run` on `restore` and really restore: check `--help` shows `restore [--dry-run]`.)
- Restoring an older `STAMP` puts its files back to their state before that deploy, over any later changes.
- Only deploys made with this tool can be restored. If another upload broke the site, there is no backup here: deploy a known-good local copy with this tool, or use the host's own backups.

## When it fails

| Output | What the tool did | What you do |
|---|---|---|
| `backup of X failed: NOTHING was uploaded` | Stopped before uploading. The backup is marked incomplete. | Fix connection, login or path. Do not bypass. |
| `REMOTE_TEMP_DIR ... is not usable` / `is inside REMOTE_DIR` | Stopped before uploading. | Ask for a writable folder outside the web root. |
| `upload failed`, `size mismatch after upload`, `rename into place failed` | That live file was not replaced; temp file deleted. Files already renamed stay live. **No automatic rollback.** | Check the site. Either restore the printed `STAMP`, or fix and rerun. |
| `size mismatch after rename` | The file **was** renamed into place, then the tool put the previous version back (or removed a new file): `previous version put back` / `removed again`. Files already renamed stay live. During `restore` there is no put-back. | Check the site; restore the printed `STAMP` or fix and rerun. If it says `the live file may be wrong`, check that file and restore the printed `STAMP`. |
| `could not remove temp file` | Left a `.fsd-...` file on the server. | Give the user the full path to delete by hand. |
| `Health check failed: rolling back automatically.` | Ran `restore` for this deploy. | Look for `Restore complete.` and no `! could not remove` lines, check the live URL, find the cause before retrying. |
| `restore stopped at X` | Files before X were restored, the rest were not. | Run the same `restore STAMP` again once the cause is fixed. |

If the command was killed midway, check the site; there is no automatic rollback then. Restore the `STAMP` shown by `list` if needed.

A rerun after a partial failure makes a **new** backup, which contains the files the failed run had already replaced. To get back to the original state, restore the **first** `STAMP`, so give the user that one.

## What the tool does not do

- A deploy is not a transaction across files: for a few seconds some files are new and others old. For schema changes, deploy the backwards-compatible part first.
- It does not delete remote files that were deleted locally.
- Backups exist only on this machine, in `.deploy-backups/`, and may contain old source code and secrets.