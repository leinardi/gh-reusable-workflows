#!/usr/bin/env bash
#
# MIT License
#
# Copyright (c) 2026 Roberto Leinardi
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#
# Tests .github/workflows/flathub-check.yaml: its inline scripts, extracted with yq and run on a
# throwaway application, with local repositories in the place of Flathub's, and the rules a caller
# relies on, each with a planted violation.
#
# Needs: bash, git, yq, jq, tar.

set -euo pipefail

WORKFLOW=flathub-check.yaml
# shellcheck source=scripts/lib-flatpak-tests.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-flatpak-tests.sh"

for step in tag patch conf cargo-sources payload lint diff test-source; do extract prepare "$step"; done
for step in test-copy build; do extract build "$step"; done
stub make
stub flatpak-builder-lint
stub flatpak-builder

# The workflow's own env, which every script sees.
mapfile -t ENV < <(jq -r '.env | to_entries[] | "\(.key)=\(.value)"' "$JSON")
PAYLOAD=$(jq -r .env.PAYLOAD "$JSON")
FILES=$(jq -r .env.FILES "$JSON")
TEST_SOURCE=$(jq -r .env.TEST_SOURCE "$JSON")

echo "# tag, conf, patch and cargo-sources"
RUN_IN="$WORK"
for tag in v0.1.0 v1.2.3 v10.20.30; do
	run_step tag TAG="$tag"
	expect_ok "the tag $tag is accepted"
done
for tag in "" 1.2.3 v1.2 v01.2.3 v1.2.3-rc1 "v1.2.3
x"; do
	run_step tag TAG="$tag"
	expect_fail "the tag '$tag' is refused" "must be vX.Y.Z"
done
test_conf
test_patch
new_app
run_step cargo-sources
check "the caller's make cargo-sources runs" "$STATUS $(calls)" "0 make cargo-sources"

echo "# payload"
# make-common's flathub-manifest.sh, as far as the scripts here see it.
app_with_payload() {
	new_app
	cat >"$RUN_IN/scripts/flathub-manifest.sh" <<-'MANIFEST'
		#!/usr/bin/env bash
		set -euo pipefail
		mkdir -p "$4/modules"
		jq --indent 4 --arg tag "$2" --arg commit "$3" '.modules[1].sources[0] =
			{type: "git", url: "https://github.com/example/lumen.git", tag: $tag, commit: $commit}' "$1" >"$4/$(basename "$1")"
		echo '[]' >"$4/cargo-sources.json"
		echo '{"name": "engine"}' >"$4/modules/engine.json"
	MANIFEST
	chmod +x "$RUN_IN/scripts/flathub-manifest.sh"
}
payload() { run_step payload "${ENV[@]}" TAG=v1.2.1 APP_ID="$APP" GITHUB_SHA="$HEAD_SHA"; }
app_with_payload
payload
expect_ok "the payload is written"
check "... as a sorted archive with no ./ prefix" "$(tar --list --file="$RUN_IN/$FILES/flathub-payload.tar")" "cargo-sources.json
$APP.json
modules/
modules/engine.json"
first=$(sha256sum <"$RUN_IN/$FILES/flathub-payload.tar")
touch -d 2001-01-01 "$RUN_IN/$PAYLOAD/cargo-sources.json"
chmod 600 "$RUN_IN/$PAYLOAD/cargo-sources.json"
mv "$RUN_IN/$PAYLOAD" "$WORK/same-payload"
# shellcheck disable=SC2016 # the fake script's own argument.
printf '#!/usr/bin/env bash\ncp -a "%s" "$4"\n' "$WORK/same-payload" >"$RUN_IN/scripts/flathub-manifest.sh"
payload
check "... the same bytes whatever the dates and modes" "$(sha256sum <"$RUN_IN/$FILES/flathub-payload.tar")" "$first"
printf '#!/usr/bin/env bash\necho "flathub-manifest: no" >&2\nexit 1\n' >"$RUN_IN/scripts/flathub-manifest.sh"
payload
expect_fail "a refused manifest fails the step" "flathub-manifest: no"

app_with_payload
payload
rm -f "$WORK/calls"
run_step lint "${ENV[@]}" APP_ID="$APP"
check "the payload's manifest is linted" "$STATUS $(calls)" "0 flatpak-builder-lint manifest $PAYLOAD/$APP.json"
echo manifest >"$WORK/refuse"
run_step lint "${ENV[@]}" APP_ID="$APP"
if [ "$STATUS" -ne 0 ]; then ok "a refused manifest fails the lint"; else not_ok "a refused manifest fails the lint" "$LOG"; fi

echo "# diff"
# flathub DIR [BRANCH]: the Flathub repository, one commit of DIR's files on master and on BRANCH.
flathub() {
	rm -rf "$WORK/flathub"
	mkdir -p "$WORK/flathub"
	git init -q -b master "$WORK/flathub/tree"
	cp -R "$1/." "$WORK/flathub/tree/"
	git -C "$WORK/flathub/tree" add -A
	git -C "$WORK/flathub/tree" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false \
		commit -q -m "a release"
	[ -z "${2:-}" ] || git -C "$WORK/flathub/tree" branch -q "$2"
	git clone -q --bare "$WORK/flathub/tree" "$WORK/flathub/$APP.git"
}
diff_step() {
	rm -rf "$RUN_IN/_flatpak/flathub-branch"
	run_step diff "${ENV[@]}" TAG="$1" APP_ID="$APP" MODULE=lumen REPOSITORY=example/lumen BRANCH_DIR=_flatpak/flathub-branch \
		MARKER=build-aux/flathub/first-submission GIT_CONFIG_COUNT=1 \
		GIT_CONFIG_KEY_0="url.file://$WORK/flathub/.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/flathub/
}
says() { if grep -qF -- "$2" <<<"$LOG$SUMMARY"; then ok "$1"; else not_ok "$1 (want '$2')" "$LOG$SUMMARY"; fi; }
released="$WORK/released"
cp -R "$RUN_IN/$PAYLOAD" "$released"
jq '.modules[1].sources[0] += {tag: "v1.2.0", commit: "older"}' "$RUN_IN/$PAYLOAD/$APP.json" >"$released/$APP.json"
flathub "$released" beta
diff_step v1.2.1
expect_ok "a stable release is compared with Flathub"
says "... with master" "Flathub master differs only in the app source's tag and commit"
diff_step v0.9.0
says "a 0.x release is compared with beta" "Flathub beta differs only in"
echo '{"name": "engine", "buildsystem": "simple"}' >"$released/modules/engine.json"
flathub "$released"
diff_step v1.2.1
expect_ok "a changed module file passes"
says "... with its diff" '+{"name": "engine"}'
says "... and is named for review" "differs beyond the app source's tag and commit"
rm "$released/modules/engine.json"
flathub "$released"
diff_step v1.2.1
says "a new module file is named for review too" "differs beyond the app source's tag and commit"
says "... with its content" '+{"name": "engine"}'
echo '{"name": "engine"}' >"$released/modules/engine.json"
mkdir -p "$released/patches"
echo "an old patch" >"$released/patches/old.patch"
echo "a patch with an accent" >"$released/patches/café.patch"
flathub "$released"
diff_step v1.2.1
expect_ok "a patch only on the branch passes"
says "... and is named for review" "differs beyond the app source's tag and commit"
says "... with its content" "-an old patch"
says "... whatever its name" "-a patch with an accent"
mkdir -p "$RUN_IN/$PAYLOAD/patches"
cp "$released/patches/café.patch" "$RUN_IN/$PAYLOAD/patches/"
diff_step v1.2.1
if grep -qF 'café.patch' <<<"$LOG"; then
	not_ok "a file on both sides is no difference in the file list, whatever its name" "$LOG"
else
	ok "a file on both sides is no difference in the file list, whatever its name"
fi
rm -r "$RUN_IN/$PAYLOAD/patches"
rm -r "$released/patches"
echo "Flathub's own README" >"$released/README.md"
echo '[{"type": "archive"}]' >"$released/cargo-sources.json"
flathub "$released"
diff_step v1.2.1
says "other crates alone are only mentioned" "tag and commit (cargo-sources.json differs as well)"
echo '[]' >"$released/cargo-sources.json"
flathub "$released"
diff_step v0.9.0
expect_ok "a 0.x release without a beta branch passes"
says "... and says so" "has no beta branch"
says "... compared with master" "Flathub master differs only in"
jq '.["finish-args"] = ["--share=network"]' "$released/$APP.json" >"$WORK/changed.json"
cp "$WORK/changed.json" "$released/$APP.json"
flathub "$released"
diff_step v1.2.1
expect_ok "another difference passes"
says "... and is named for review" "differs beyond the app source's tag and commit"
jq '.modules[1].sources += [{type: "git", url: "https://example.org/dependency.git", tag: "v1"}]' \
	"$RUN_IN/$PAYLOAD/$APP.json" >"$released/$APP.json"
flathub "$released"
diff_step v1.2.1
says "a difference in another git source of the module is named too" "differs beyond"
rm "$released/$APP.json"
echo "a file of Flathub's" >"$released/flathub.json"
flathub "$released"
diff_step v1.2.1
expect_ok "a branch without the manifest passes"
says "... as a difference" "differs beyond"
for tag in v1.2.1 v0.9.0; do
	rm -rf "$WORK/flathub"
	diff_step "$tag"
	if [ "$STATUS" -ne 0 ]; then ok "an unreachable Flathub repository fails the check of $tag"; else not_ok "an unreachable Flathub repository fails the check of $tag" "$LOG"; fi
done
mkdir -p "$RUN_IN/build-aux/flathub"
touch "$RUN_IN/build-aux/flathub/first-submission"
diff_step v1.0.0
expect_ok "the first submission has no repository to compare with"
says "... and says so" "first submission"

echo "# test source and test copy"
test_copy() {
	run_step test-copy "${ENV[@]}" APP_ID="$APP" MODULE=lumen REPOSITORY=example/lumen PATCHED="$1" GITHUB_SHA="$HEAD_SHA"
}
app_source() { jq -c '.modules[1].sources[0]' "$RUN_IN/_flatpak/flathub-clean/$APP.test.json"; }
# The build job has no checkout: only the two artifacts reach its workspace.
build_job() {
	local from=$RUN_IN
	RUN_IN="$WORK/build-$N"
	mkdir -p "$RUN_IN/$FILES"
	cp "$from/$FILES/flathub-payload.tar" "$RUN_IN/$FILES/"
	[ ! -d "$from/$TEST_SOURCE" ] || cp -R "$from/$TEST_SOURCE" "$RUN_IN/$TEST_SOURCE"
}
app_with_payload
write_patch
run_step patch PATCH="$WORK/bump.patch"
payload
run_step test-source "${ENV[@]}"
expect_ok "the bumped tree is bundled"
tree=$(git -C "$RUN_IN" write-tree)
build_job
test_copy true
expect_ok "a dry run's test copy is written from the two artifacts"
commit=$(cat "$RUN_IN/$TEST_SOURCE/commit")
check "... its source is the bundled commit, with no tag" "$(app_source)" \
	"{\"type\":\"git\",\"url\":\"file://$RUN_IN/_flatpak/source.git\",\"commit\":\"$commit\"}"
check "... which holds exactly the bumped tree" "$(git -C "$RUN_IN/_flatpak/source.git" rev-parse "$commit^{tree}")" "$tree"
check "... with the bump in it" "$(git -C "$RUN_IN/_flatpak/source.git" show "$commit:Cargo.toml")" 'version = "1.2.1"'
check "... and nothing else differs from the payload's manifest" \
	"$(jq -c 'del(.modules[1].sources[0])' "$RUN_IN/_flatpak/flathub-clean/$APP.test.json")" \
	"$(jq -c 'del(.modules[1].sources[0])' "$RUN_IN/_flatpak/flathub-clean/$APP.json")"

app_with_payload
payload
build_job
test_copy false
expect_ok "a release's test copy is written"
check "... its source is the calling commit on GitHub, with no tag" "$(app_source)" \
	"{\"type\":\"git\",\"url\":\"https://github.com/example/lumen.git\",\"commit\":\"$HEAD_SHA\"}"
app_with_payload
payload
jq '.modules[1].sources += [{type: "git", url: "https://example.org/dependency.git", tag: "v1"}]' \
	"$RUN_IN/$PAYLOAD/$APP.json" >"$WORK/two.json"
cp "$WORK/two.json" "$RUN_IN/$PAYLOAD/$APP.json"
tar --create --directory="$RUN_IN/$PAYLOAD" --file="$RUN_IN/$FILES/flathub-payload.tar" "$APP.json"
build_job
test_copy false
expect_ok "a module with another git source is accepted"
check "... which keeps its tag" "$(jq -r '.modules[1].sources[-1].tag' "$RUN_IN/_flatpak/flathub-clean/$APP.test.json")" "v1"
rm -f "$WORK/calls"
BUILD_ROOT=$RUN_IN
RUN_IN="$BUILD_ROOT/$(jq -r '.jobs.build.steps[] | select(.id == "build")["working-directory"]' "$JSON")"
run_step build APP_ID="$APP" ARCH=x86_64 GITHUB_WORKSPACE="$BUILD_ROOT"
expect_ok "the test copy is built in the clean directory"
if grep -q -- "--arch=x86_64 .* $APP.test.json$" <<<"$(calls)"; then ok "... for the runner's architecture"; else not_ok "... for the runner's architecture" "$(calls)"; fi

for edit in 'del(.modules[1].sources[0].tag)' '.modules[1].sources[0] = {type: "dir", path: ".."}' '.modules[1].name = "other"'; do
	app_with_payload
	payload
	jq "$edit" "$RUN_IN/$PAYLOAD/$APP.json" >"$WORK/broken.json"
	cp "$WORK/broken.json" "$RUN_IN/$PAYLOAD/$APP.json"
	tar --create --directory="$RUN_IN/$PAYLOAD" --file="$RUN_IN/$FILES/flathub-payload.tar" "$APP.json"
	build_job
	test_copy false
	expect_fail "a payload after $edit is refused" "does not have one git source"
done

echo "# rules"
read -r -d '' RULES <<'JQ' || true
	"inputs.patch_artifact != ''" as $patched
	| conditions([
		"prepare: Download the bump patch: \($patched)",
		"prepare: Apply the bump patch: \($patched)",
		"prepare: Write the test source: inputs.build_payload && \($patched)",
		"prepare: Upload the test source: inputs.build_payload && \($patched)",
		"build: Download the test source: \($patched)"]),
	(select(.jobs.prepare.if != null) | "prepare: not unconditional"),
	(select(.jobs.build.if != "inputs.build_payload" or .jobs.build.needs != "prepare") | "build: not the input's"),
	(select(.on.workflow_call.inputs.build_payload.default != true) | "the payload is not built by default"),
	(select([.jobs.build.strategy.matrix.include[].arch] != ["x86_64", "aarch64"]) | "not both architectures"),
	(steps | select(.job == "build" and (.step.uses // "" | startswith("actions/checkout@"))) | "the build has a checkout"),
	(select([.jobs.prepare.steps[] | select(.id == "lint")] | length != 1) | "no lint of the manifest"),
	(select([.jobs.prepare.steps[] | select(.with.name? == "flathub-payload")] | length != 1) | "no payload for flatpak-release-assets")
JQ
LINT='(.jobs.prepare.steps[] | select(.id == "lint"))'
no_problems
common_controls
planted "a conditional check" '.jobs.prepare.if = "inputs.build_payload"' "prepare: not unconditional"
planted "a payload never built" '.jobs.build.if = "false"' "build: not the input's"
planted "a payload not built by default" '.on.workflow_call.inputs.build_payload.default = false' "not built by default"
planted "a checkout next to the payload" \
	'.jobs.build.steps += [.jobs.prepare.steps[] | select(.uses // "" | startswith("actions/checkout@"))]' "the build has a checkout"
planted "no lint" "del($LINT)" "no lint of the manifest"
planted "a conditional lint" "$LINT.if = \"false\"" "conditional step: prepare: Lint"
planted "one architecture" 'del(.jobs.build.strategy.matrix.include[0])' "not both architectures"
planted "another payload name" '(.jobs.prepare.steps[] | select(.with.name? == "flathub-payload")).with.name = "x"' "no payload for"

finish
