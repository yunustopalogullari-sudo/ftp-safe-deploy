#!/usr/bin/env bash
# End-to-end tests against a real local FTP server (pyftpdlib). Requires: python3 -m pip install pyftpdlib
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="$ROOT/ftp-safe-deploy"
WORK="$(mktemp -d)"; SERVER="$WORK/server"; SITE="$WORK/site"
PORT="${FSD_TEST_PORT:-2121}"
mkdir -p "$SERVER/www" "$SITE"
pass=0; fail=0

python3 -m pyftpdlib -p "$PORT" -u tester -P secret -d "$SERVER" -w >"$WORK/ftpd.log" 2>&1 &
FTPD=$!
trap 'kill $FTPD 2>/dev/null; wait $FTPD 2>/dev/null; rm -rf "$WORK"' EXIT
for _ in $(seq 1 50); do (echo >"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && break; sleep 0.1; done

ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
check(){ if eval "$2"; then ok "$1"; else bad "$1"; fi; }

cd "$SITE" || exit 1
cat > .ftpdeploy <<EOF
FTP_HOST=127.0.0.1
FTP_PORT=$PORT
FTP_USER=tester
REMOTE_DIR=www
PROTOCOL=ftp
EXCLUDE=*.log secret/*
EOF
export FTP_PASSWORD=secret
echo "<?php echo 'v1';" > index.php
mkdir -p css secret; echo "body{color:red}" > css/app.css; echo "x" > debug.log; echo "key" > secret/k.txt

echo "first deploy"
"$TOOL" > "$WORK/out1" 2>&1
check "uploads files"                 '[ "$(cat "$SERVER/www/index.php")" = "<?php echo '"'"'v1'"'"';" ]'
check "creates nested dirs"           '[ -f "$SERVER/www/css/app.css" ]'
check "honours EXCLUDE"               '[ ! -e "$SERVER/www/debug.log" ] && [ ! -e "$SERVER/www/secret/k.txt" ]'
check "leaves no temp files"           '[ -z "$(find "$SERVER" -name ".fsd-*")" ]'
check "records absent files"          'grep -q "^absent	index.php" .deploy-backups/*/manifest'

echo "incremental deploy"
"$TOOL" > "$WORK/out2" 2>&1
check "nothing changed -> no upload"  'grep -q "Nothing changed" "$WORK/out2"'
echo "<?php echo 'v2';" > index.php
"$TOOL" --dry-run > "$WORK/out3" 2>&1
check "dry run uploads nothing"       'grep -q "v1" "$SERVER/www/index.php"'
check "dry run lists only the change" 'grep -q "index.php" "$WORK/out3" && ! grep -q "app.css" "$WORK/out3"'
"$TOOL" > "$WORK/out4" 2>&1
check "uploads only changed file"     'grep -q "v2" "$SERVER/www/index.php" && ! grep -q "app.css" "$WORK/out4"'
check "backs up previous live file"   'grep -rq "v1" .deploy-backups/*/files/index.php'

echo "restore"
"$TOOL" restore > "$WORK/out5" 2>&1
check "restore brings back v1"        'grep -q "v1" "$SERVER/www/index.php"'

echo "health check rollback"
echo "<?php echo 'v3';" > index.php
echo "HEALTH_URLS=http://127.0.0.1:9/never-up" >> .ftpdeploy
"$TOOL" > "$WORK/out6" 2>&1
# shellcheck disable=SC2034  # rc is read inside the eval in check()
rc=$?
check "failing health exits non-zero" '[ $rc -ne 0 ]'
check "auto rollback restores live"   'grep -q "v1" "$SERVER/www/index.php"'
sed -i.bak '/HEALTH_URLS/d' .ftpdeploy && rm -f .ftpdeploy.bak

echo "new file removed on restore"
echo "new" > added.txt
"$TOOL" added.txt > "$WORK/out7" 2>&1
check "new file uploaded"             '[ -f "$SERVER/www/added.txt" ]'
"$TOOL" restore > "$WORK/out8" 2>&1
check "restore removes new file"      '[ ! -e "$SERVER/www/added.txt" ]'

echo "byte-exact restore of an existing (binary) file"
head -c 300000 /dev/urandom > blob.bin; cp blob.bin "$WORK/blob.A"
"$TOOL" blob.bin > "$WORK/out10" 2>&1
head -c 300000 /dev/urandom > blob.bin
"$TOOL" blob.bin > "$WORK/out11" 2>&1
check "B is live after update"        '! cmp -s "$SERVER/www/blob.bin" "$WORK/blob.A"'
"$TOOL" restore > "$WORK/out12" 2>&1
check "restore gives byte-exact A"    'cmp -s "$SERVER/www/blob.bin" "$WORK/blob.A"'

echo "interrupted upload"
printf 'A' > big.bin; "$TOOL" big.bin > "$WORK/out13" 2>&1
head -c 2000000 /dev/urandom > big.bin
echo "CURL_EXTRA=--limit-rate 100k --max-time 3" >> .ftpdeploy
"$TOOL" big.bin > "$WORK/out14" 2>&1
# shellcheck disable=SC2034  # rc2 is read inside the eval in check()
rc2=$?
sed -i.bak '/CURL_EXTRA/d' .ftpdeploy && rm -f .ftpdeploy.bak
check "cut upload exits non-zero"     '[ $rc2 -ne 0 ] && grep -q "upload failed" "$WORK/out14"'
check "live file stays intact"        '[ "$(cat "$SERVER/www/big.bin")" = "A" ]'
check "no temp file left on server"   '[ -z "$(find "$SERVER" -name ".fsd-*")" ]'
check "failed deploy is retried"      '"$TOOL" > "$WORK/out15" 2>&1 && grep -q "big.bin" "$WORK/out15" && cmp -s "$SERVER/www/big.bin" big.bin'

echo "REMOTE_TEMP_DIR outside the web root"
echo "REMOTE_TEMP_DIR=tmp" >> .ftpdeploy
mkdir -p sub/deep; echo "nested" > sub/deep/n.txt
"$TOOL" sub/deep/n.txt > "$WORK/out16" 2>&1
check "lands in place via temp dir"   '[ "$(cat "$SERVER/www/sub/deep/n.txt")" = nested ]'
check "no temp files in web root"     '[ -z "$(find "$SERVER/www" -name ".fsd-*")" ]'
check "temp dir left empty"           '[ -z "$(find "$SERVER/tmp" -type f)" ]'
check "no web-root warning when set"  '! grep -q "REMOTE_TEMP_DIR is not set" "$WORK/out16"'

echo "rename failure keeps live file"
mkdir -p locked; echo "old" > locked/x.txt; "$TOOL" locked/x.txt > "$WORK/out17" 2>&1
echo "new" > locked/x.txt; chmod 555 "$SERVER/www/locked"
"$TOOL" locked/x.txt > "$WORK/out18" 2>&1
chmod 755 "$SERVER/www/locked"
check "rename failure is reported"    'grep -q "rename into place failed" "$WORK/out18"'
check "live file unchanged"           '[ "$(cat "$SERVER/www/locked/x.txt")" = old ]'
check "temp cleaned after failure"    '[ -z "$(find "$SERVER" -name ".fsd-*")" ]'

echo "unsafe or unusable temp dir is refused"
sed -i.bak 's#^REMOTE_TEMP_DIR=.*#REMOTE_TEMP_DIR=www/tmp#' .ftpdeploy && rm -f .ftpdeploy.bak
echo "v9" > locked/x.txt
"$TOOL" locked/x.txt > "$WORK/out19" 2>&1
check "temp dir inside web root fails" 'grep -q "inside REMOTE_DIR" "$WORK/out19" && [ "$(cat "$SERVER/www/locked/x.txt")" = old ]'
printf 'file' > "$SERVER/blocked"
sed -i.bak 's#^REMOTE_TEMP_DIR=.*#REMOTE_TEMP_DIR=blocked/tmp#' .ftpdeploy && rm -f .ftpdeploy.bak
"$TOOL" locked/x.txt > "$WORK/out20" 2>&1
check "unusable temp dir fails"       'grep -q "not usable" "$WORK/out20" && [ "$(cat "$SERVER/www/locked/x.txt")" = old ]'
check "no silent fallback to web root" '[ -z "$(find "$SERVER/www" -name ".fsd-*")" ]'
sed -i.bak '/REMOTE_TEMP_DIR/d' .ftpdeploy && rm -f .ftpdeploy.bak
echo "old" > locked/x.txt
check "backups are owner-only (700)"  '[ "$(ls -ld .deploy-backups | cut -c1-10)" = drwx------ ]'

echo "deploy after restore re-uploads (issue #1)"
echo "first" > again.txt; "$TOOL" again.txt > "$WORK/out21" 2>&1
echo "second" > again.txt; "$TOOL" > "$WORK/out22" 2>&1
"$TOOL" restore > "$WORK/out23" 2>&1
check "restore put 'first' back"      '[ "$(cat "$SERVER/www/again.txt")" = first ]'
"$TOOL" > "$WORK/out24" 2>&1
check "next deploy re-uploads it"     '[ "$(cat "$SERVER/www/again.txt")" = second ]'
echo "only" > fresh.txt; "$TOOL" fresh.txt > "$WORK/out25" 2>&1
"$TOOL" restore > "$WORK/out26" 2>&1
"$TOOL" > "$WORK/out27" 2>&1
check "removed-by-restore file returns" '[ "$(cat "$SERVER/www/fresh.txt" 2>/dev/null)" = only ]'

echo "safety"
check "password not in process args"  '! grep -q secret "$WORK/out1"'
"$TOOL" list > "$WORK/out9" 2>&1
check "one backup per deploy"         '[ "$(grep -c "file(s)" "$WORK/out9")" -ge 14 ]'

echo "EXCLUDE is not expanded against the current folder"
mkdir -p dist; echo a > dist/app.log; echo p > dist/page.html; echo d > debug.log
sed -i.bak 's#^EXCLUDE=.*#EXCLUDE=*.log secret/* .env#' .ftpdeploy && rm -f .ftpdeploy.bak
echo "LOCAL_DIR=dist" >> .ftpdeploy
"$TOOL" --all > "$WORK/out28" 2>&1
check "glob excludes under LOCAL_DIR" '[ -f "$SERVER/www/page.html" ] && [ ! -e "$SERVER/www/app.log" ]'
sed -i.bak '/LOCAL_DIR/d' .ftpdeploy && rm -f .ftpdeploy.bak

echo "explicitly named files obey EXCLUDE"
echo "PW=1" > .env; echo ok > named.txt
"$TOOL" --dry-run .env > "$WORK/out29" 2>&1
# shellcheck disable=SC2034  # read inside the eval in check()
rc3=$?
check "dry run refuses excluded file" '[ $rc3 -ne 0 ] && grep -q "matches EXCLUDE" "$WORK/out29"'
"$TOOL" named.txt .env > "$WORK/out30" 2>&1
check "nothing uploaded with it"      '[ ! -e "$SERVER/www/.env" ] && [ ! -e "$SERVER/www/named.txt" ]'
"$TOOL" ./.env > "$WORK/out31" 2>&1; "$TOOL" ./secret//k.txt >> "$WORK/out31" 2>&1; "$TOOL" css/../.env >> "$WORK/out31" 2>&1
check "other spellings are refused"   '[ ! -e "$SERVER/www/.env" ] && [ ! -e "$SERVER/www/secret/k.txt" ]'
"$TOOL" .ftpdeploy > "$WORK/out32" 2>&1
check "config file is never uploaded" '[ ! -e "$SERVER/www/.ftpdeploy" ]'
"$TOOL" ./named.txt > "$WORK/out33" 2>&1
check "./file still deploys"          '[ "$(cat "$SERVER/www/named.txt")" = ok ]'

echo "restore --dry-run changes nothing"
echo changed > named.txt; echo added > dry-new.txt
"$TOOL" named.txt dry-new.txt > "$WORK/out34" 2>&1
cp .ftpdeploy-state "$WORK/state.before"
# no password and a closed port: a dry run must neither prompt nor connect
sed -i.bak "s#^FTP_PORT=.*#FTP_PORT=9#" .ftpdeploy && rm -f .ftpdeploy.bak
FTP_PASSWORD='' "$TOOL" restore --dry-run > "$WORK/out35" 2>&1 < /dev/null
# shellcheck disable=SC2034  # read inside the eval in check()
rc4=$?
sed -i.bak "s#^FTP_PORT=.*#FTP_PORT=$PORT#" .ftpdeploy && rm -f .ftpdeploy.bak
check "restore dry run exits 0 offline" '[ $rc4 -eq 0 ] && grep -q "nothing was changed" "$WORK/out35"'
check "it lists restore and delete"   'grep -q "would restore named.txt" "$WORK/out35" && grep -q "would delete dry-new.txt" "$WORK/out35"'
check "live files and state kept"     '[ "$(cat "$SERVER/www/named.txt")" = changed ] && [ -f "$SERVER/www/dry-new.txt" ] && cmp -s .ftpdeploy-state "$WORK/state.before"'
usage_fails() { "$TOOL" "$@" > "$WORK/usage" 2>&1; [ $? -eq 2 ] && grep -q "^Usage:" "$WORK/usage"; }
check "list --dry-run is an error"    'usage_fails list --dry-run'
check "restore --all is an error"     'usage_fails restore --all && [ "$(cat "$SERVER/www/named.txt")" = changed ]'
check "two STAMPs are an error"       'usage_fails restore a b'
check "--all with files is an error"  'usage_fails --all named.txt'

echo "backup only records absent when it is really absent"
last_manifest() { cat "$(find .deploy-backups -name manifest | LC_ALL=C sort | tail -1)"; }
echo brand > brand-new.txt
"$TOOL" brand-new.txt > "$WORK/out36" 2>&1
check "missing file is absent"        'last_manifest | grep -q "^absent	brand-new.txt"'
echo dot > .newdot
"$TOOL" .newdot > "$WORK/out46" 2>&1
check "missing dot file is absent"    'last_manifest | grep -q "^absent	.newdot" && [ -f "$SERVER/www/.newdot" ]'
mkdir -p nodir/sub; echo n > nodir/sub/new.txt
"$TOOL" nodir/sub/new.txt > "$WORK/out37" 2>&1
check "missing parent dir is absent"  'last_manifest | grep -q "^absent	nodir/sub/new.txt" && [ -f "$SERVER/www/nodir/sub/new.txt" ]'
sed -i.bak 's#^REMOTE_DIR=.*#REMOTE_DIR=fresh/root#' .ftpdeploy && rm -f .ftpdeploy.bak
"$TOOL" brand-new.txt > "$WORK/out38" 2>&1
check "missing REMOTE_DIR is absent"  'last_manifest | grep -q "^absent	brand-new.txt" && [ -f "$SERVER/fresh/root/brand-new.txt" ]'
sed -i.bak 's#^REMOTE_DIR=.*#REMOTE_DIR=www#' .ftpdeploy && rm -f .ftpdeploy.bak

unreadable() {   # $1 = file to deploy, $2 = server path to lock. Must stop without touching anything.
  local out="$WORK/unreadable" rc
  echo new > "$1"; echo other > other.txt
  chmod 000 "$SERVER/www/$2"
  "$TOOL" other.txt "$1" > "$out" 2>&1; rc=$?
  chmod 755 "$SERVER/www/$2"
  [ $rc -ne 0 ] && grep -qF "could not back up $1" "$out" && grep -q "NOTHING was uploaded" "$out" \
    && [ ! -e "$SERVER/www/other.txt" ] && [ "$(cat "$SERVER/www/$1")" = old ]
}
mkdir -p priv; echo old > noread.txt; echo old > .hidden; echo old > priv/f.txt
"$TOOL" noread.txt .hidden priv/f.txt > "$WORK/out39" 2>&1
check "unreadable file stops deploy"  'unreadable noread.txt noread.txt'
check "unreadable dot file too"       'unreadable .hidden .hidden'
check "unreadable folder (exit 9)"    'unreadable priv/f.txt priv'
# if SIZE fails as well, the directory listing alone has to catch the file
mkdir -p "$WORK/nosize"
cat > "$WORK/nosize/curl" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = -I ] && exit 19; done
exec "$(command -v curl)" "\$@"
EOF
chmod +x "$WORK/nosize/curl"
check "listing alone catches it"      'PATH="$WORK/nosize:$PATH" unreadable noread.txt noread.txt'

echo "size mismatch after rename puts the old file back"
# curl shim: damages the live file right after the rename, once (or every time with FSD_CORRUPT=always)
mkdir -p "$WORK/corrupt"
cat > "$WORK/corrupt/curl" <<EOF
#!/usr/bin/env bash
"$(command -v curl)" "\$@"; rc=\$?
case "\$*" in *"-RNTO /www/corrupt"*)
  if [ -f "$WORK/flag" ] || [ "\${FSD_CORRUPT:-}" = always ]; then
    rm -f "$WORK/flag"; for f in "$SERVER"/www/corrupt*; do printf 'broken!' > "\$f"; done
  fi;;
esac
exit \$rc
EOF
chmod +x "$WORK/corrupt/curl"
echo good-old > corrupt.txt; "$TOOL" corrupt.txt > "$WORK/out40" 2>&1
echo good-new-longer > corrupt.txt; touch "$WORK/flag"
PATH="$WORK/corrupt:$PATH" "$TOOL" corrupt.txt > "$WORK/out41" 2>&1
# shellcheck disable=SC2034  # read inside the eval in check()
rc5=$?
check "mismatch exits non-zero"       '[ $rc5 -ne 0 ] && grep -q "size mismatch after rename" "$WORK/out41"'
check "previous version is live"      '[ "$(cat "$SERVER/www/corrupt.txt")" = good-old ] && grep -q "previous version put back" "$WORK/out41"'
"$TOOL" > "$WORK/out42" 2>&1
check "next deploy uploads it again"  '[ "$(cat "$SERVER/www/corrupt.txt")" = good-new-longer ]'
rm corrupt.txt "$SERVER/www/corrupt.txt"; echo first-time > corrupt-new.txt; touch "$WORK/flag"
PATH="$WORK/corrupt:$PATH" "$TOOL" corrupt-new.txt > "$WORK/out43" 2>&1
check "damaged new file is removed"   '[ ! -e "$SERVER/www/corrupt-new.txt" ] && grep -q "removed again" "$WORK/out43"'
echo good-old > corrupt.txt; "$TOOL" corrupt.txt > "$WORK/out44" 2>&1
echo good-new-longer > corrupt.txt
FSD_CORRUPT=always PATH="$WORK/corrupt:$PATH" "$TOOL" corrupt.txt > "$WORK/out45" 2>&1
check "failed put-back is reported"   'grep -q "may be wrong" "$WORK/out45" && grep -q "restore 2" "$WORK/out45"'

echo
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
