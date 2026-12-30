#!/usr/bin/env bash
# TESTS for publish-release.sh, with a fake `gh` that answers from a scenario and
# records every call. Run: bash .github/scripts/publish-release.test.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/files"
echo zip > "$T/files/CropDog-9.9.9-win-x64.zip"; echo exe > "$T/files/CropDog-Setup-9.9.9.exe"
echo '{"signed":true,"signer":"CN=Test"}' > "$T/files/CropDog-9.9.9-win.json"
cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
# the fake: $SCENARIO holds one JSON line per release carrying the tag; every call is logged
echo "gh $*" >> "$CALLS"
case "$*" in
  *"repos/"*"/releases?per_page=100"*)  cat "$SCENARIO" ;;
  *"--method POST"*"/releases "*)        echo 4242 ;;
  *"--method POST"*"uploads.github.com"*) echo "$(echo "$*" | sed 's/.*name=\([^ ]*\).*/\1/')" ;;
  *"/assets --paginate"*)                echo 77 ;;
  *"--method DELETE"*)                   : ;;
  *) echo "fake gh: unexpected call: $*" >&2; exit 9 ;;
esac
GH
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" CALLS="$T/calls" SCENARIO="$T/scenario" GH_TOKEN=fake-token
run() { : > "$CALLS"; set +e; (cd "$T/files" && bash "$HERE/publish-release.sh" 9.9.9 CropDog-9.9.9-win-x64.zip CropDog-Setup-9.9.9.exe CropDog-9.9.9-win.json owner/repo) > "$T/out" 2>&1; RC=$?; set -e; }
pass=0; fail() { echo "FAIL: $1"; echo "--- out"; cat "$T/out"; echo "--- calls"; cat "$CALLS"; exit 1; }
ok() { pass=$((pass+1)); echo "ok   $1"; }

: > "$SCENARIO"; run
[ $RC -eq 0 ] || fail "no release: should create a draft"
grep -q -- "--method POST repos/owner/repo/releases -f tag_name=v9.9.9 -f name=CropDog 9.9.9 -F draft=true -F prerelease=false" "$CALLS" || fail "no release: the draft is created with tag v9.9.9"
[ "$(grep -c "uploads.github.com/repos/owner/repo/releases/4242/assets?name=" "$CALLS")" -eq 3 ] || fail "no release: three uploads onto the new draft"
grep -q "created the DRAFT v9.9.9" "$T/out" || fail "no release: says so"
ok "no release -> a draft v9.9.9 with the three files"

echo '{"id":11,"draft":true,"assets":["CropDog-9.9.9-win-x64.zip","CropDog-9.9.9-win.json"]}' > "$SCENARIO"; run
[ $RC -eq 0 ] || fail "draft: should replace"
[ "$(grep -c -- "--method DELETE repos/owner/repo/releases/assets/77" "$CALLS")" -eq 3 ] || fail "draft: the old files are deleted first (one lookup each)"
[ "$(grep -c "releases/11/assets?name=" "$CALLS")" -eq 3 ] || fail "draft: three uploads onto the draft"
grep -q -- "--method POST repos/test/releases " "$CALLS" && fail "draft: no second release is created"
ok "a draft -> its Windows files are replaced, no new release"

echo '{"id":12,"draft":false,"assets":["CropDog-9.9.9-mac-arm64.zip"]}' > "$SCENARIO"; run
[ $RC -eq 0 ] || fail "published without Windows files: should add"
[ "$(grep -c "releases/12/assets?name=" "$CALLS")" -eq 3 ] || fail "published: three uploads"
grep -q "DELETE" "$CALLS" && fail "published: nothing is deleted"
grep -q "added .* to the PUBLISHED v9.9.9" "$T/out" || fail "published: says so"
ok "a published release without the Windows files -> they are added, nothing deleted"

echo '{"id":13,"draft":false,"assets":["CropDog-9.9.9-mac-arm64.zip","CropDog-Setup-9.9.9.exe"]}' > "$SCENARIO"; run
[ $RC -ne 0 ] || fail "published with one Windows file: must refuse"
grep -q "already holds CropDog-Setup-9.9.9.exe — never overwritten" "$T/out" || fail "published: names the file"
grep -q "assets?name=" "$CALLS" && fail "published: nothing uploaded"
ok "a published release that already holds a Windows file -> refused, nothing uploaded"

printf '%s\n%s\n' '{"id":14,"draft":true,"assets":[]}' '{"id":15,"draft":true,"assets":[]}' > "$SCENARIO"; run
[ $RC -ne 0 ] || fail "two drafts: must stop"
grep -q "2 releases in owner/repo carry the tag v9.9.9" "$T/out" || fail "two drafts: says so"
ok "two releases with the tag -> stop"

: > "$SCENARIO"; GH_TOKEN="" run
[ $RC -ne 0 ] || fail "empty token: must stop"
grep -q "RELEASES_TOKEN" "$T/out" || fail "empty token: names the secret"
[ ! -s "$CALLS" ] || fail "empty token: gh is never called"
ok "no token -> stop before any call"

echo "$pass tests passed"
