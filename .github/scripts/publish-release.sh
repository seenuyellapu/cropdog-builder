#!/usr/bin/env bash
# PUBLISH THE WINDOWS BUILD onto the v<version> release of seenuyellapu/cropdog-releases
# (crop-dog's desktop/RELEASING.md, HANDOVER §5.148). ONE release per version carries
# both platforms: this puts the Windows zip, the installer and the build's .json
# sidecar on it as a DRAFT; crop-dog's release.mjs then adds the Mac zip, publishes the
# release and moves manifest.latest, latestWin and latestWinInstaller in one write. No
# desktop-v<version>-win pre-release is made any more.
#
#   publish-release.sh <version> <zip> <setup.exe> <sidecar.json> [<owner/repo>]
#
# Needs GH_TOKEN (the RELEASES_TOKEN secret: a fine-grained token, Contents read/write
# on the releases repo). Prints the release id and state; writes to $GITHUB_STEP_SUMMARY
# when set. Exit 1 on anything unexpected.
#
#   no release v<version>              -> create it as a draft with the three files
#   a DRAFT v<version>                 -> replace its Windows files (a draft is never live:
#                                         a rebuild may overwrite it)
#   a PUBLISHED v<version>             -> add the three files ONLY if none of them is on it
#                                         yet (a Mac-only release that Windows follows);
#                                         never overwrite a file a studio may be updating from
#   more than one release with the tag -> stop: delete the extra drafts first
set -euo pipefail

version="${1:?version}"; zip="${2:?zip}"; setup="${3:?setup}"; json="${4:?json}"
repo="${5:-seenuyellapu/cropdog-releases}"
tag="v$version"
if [ -z "${GH_TOKEN:-}" ]; then
  echo "::error::publish was requested but GH_TOKEN (the RELEASES_TOKEN secret) is empty — set it in the builder repo, or publish from the Mac (RELEASING.md)."; exit 1
fi
for f in "$zip" "$setup" "$json"; do [ -s "$f" ] || { echo "::error::missing or empty: $f"; exit 1; }; done
summary() { echo "$1"; if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$1" >> "$GITHUB_STEP_SUMMARY"; fi; }

# Every release carrying the tag, drafts included (a draft has no tag yet, so `gh release
# view <tag>` cannot be the test). One JSON line per release.
found="$(gh api --paginate "repos/$repo/releases?per_page=100" --jq ".[] | select(.tag_name == \"$tag\") | {id, draft, assets: [.assets[].name]}")"
count=0; [ -n "$found" ] && count="$(printf '%s\n' "$found" | wc -l | tr -d ' ')"
if [ "$count" -gt 1 ]; then echo "::error::$count releases in $repo carry the tag $tag (drafts can share one) — delete the extra drafts first."; exit 1; fi

upload() {  # upload <release id> <file>
  local id="$1" file="$2" name; name="$(basename "$file")"
  gh api --method POST -H "Content-Type: application/octet-stream" \
    "https://uploads.github.com/repos/$repo/releases/$id/assets?name=$name" --input "$file" --jq .name
}

if [ "$count" -eq 0 ]; then
  sig="$(jq -r 'if .signed then "Signed by \(.signer)." else "Unsigned build." end' "$json")"
  id="$(gh api --method POST "repos/$repo/releases" -f "tag_name=$tag" -f "name=CropDog $version" -F draft=true -F prerelease=false \
        -f "body=Windows build for CropDog $version. $sig Not live for anyone until crop-dog's release.mjs adds the Mac build, publishes this release and moves the manifest." --jq .id)"
  for f in "$zip" "$setup" "$json"; do upload "$id" "$f"; done
  summary "release: created the DRAFT $tag (id $id) with $(basename "$zip"), $(basename "$setup"), $(basename "$json")"
  exit 0
fi

id="$(printf '%s\n' "$found" | jq -r .id)"
draft="$(printf '%s\n' "$found" | jq -r .draft)"
if [ "$draft" = "true" ]; then
  # A draft is never live: a rebuild replaces its Windows files.
  for f in "$zip" "$setup" "$json"; do
    name="$(basename "$f")"
    aid="$(gh api "repos/$repo/releases/$id/assets" --paginate --jq ".[] | select(.name == \"$name\") | .id")"
    for a in $aid; do gh api --method DELETE "repos/$repo/releases/assets/$a"; echo "replaced $name"; done
    upload "$id" "$f"
  done
  summary "release: the DRAFT $tag (id $id) now holds this build's $(basename "$zip"), $(basename "$setup"), $(basename "$json")"
  exit 0
fi

# Published: add the Windows files only where none of them is there yet.
for f in "$zip" "$setup" "$json"; do
  name="$(basename "$f")"
  if printf '%s\n' "$found" | jq -e --arg n "$name" '.assets | index($n)' > /dev/null; then
    echo "::error::release $tag is published and already holds $name — never overwritten. A redo is a new, higher version."; exit 1
  fi
done
for f in "$zip" "$setup" "$json"; do upload "$id" "$f"; done
summary "release: added $(basename "$zip"), $(basename "$setup"), $(basename "$json") to the PUBLISHED $tag (id $id); run release.mjs --target win to move the Windows keys"
