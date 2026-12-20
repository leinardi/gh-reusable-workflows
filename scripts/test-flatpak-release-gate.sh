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
# Tests .github/workflows/flatpak-release-gate.yaml: its inline scripts, extracted with yq, and the
# rules a caller relies on and cannot check (the audit always runs, no cache is saved, the tests run,
# both lints run), each with a planted violation.
#
# Needs: bash, git, yq, jq.

set -euo pipefail

WORKFLOW=flatpak-release-gate.yaml
# shellcheck source=scripts/lib-flatpak-tests.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-flatpak-tests.sh"

for step in patch conf cargo-sources screenshots manifest verify lint; do extract build "$step"; done
stub make
stub flatpak-builder-lint

echo "# conf and patch"
test_conf
test_patch

echo "# cargo-sources"
new_app
run_step cargo-sources
check "the caller's make cargo-sources runs" "$STATUS $(calls)" "0 make cargo-sources"

echo "# screenshots"
metainfo() {
	new_app
	METAINFO="$RUN_IN/data/$APP.metainfo.xml.in.in"
	printf '<image>https://raw.githubusercontent.com/%s/data/%s.png</image>\n' "$1" one "$1" two >"$METAINFO"
}
screenshots() { run_step screenshots APP_ID="$APP" REPOSITORY=example/lumen TRUNK=main GITHUB_SHA="$HEAD_SHA"; }
metainfo example/lumen/main
screenshots
expect_ok "the screenshots of the trunk are found"
check "... and every one names the commit" "$(grep -c "/example/lumen/$HEAD_SHA/data/" "$METAINFO")" "2"
metainfo example/other/main
screenshots
expect_fail "a metainfo with no screenshot on the trunk is refused" "No screenshot URL"

echo "# gate manifest"
manifest() { run_step manifest APP_ID="$APP" MODULE=lumen CONFIG_OPTS="$1" TEST_ARGS="$2"; }
gate() { jq -c "$1" "$RUN_IN/build-aux/$APP.gate.json"; }
new_app
manifest "" ""
expect_ok "the gate manifest is written"
check "... with the tests on and nothing else changed" \
	"$(gate .)" "$(jq -c '.modules[1]["run-tests"] = true' "$RUN_IN/build-aux/$APP.json")"
manifest "-Dselftest=true
  -Dcargo_tests=false

" "--env=STRICT=1"
expect_ok "options and test arguments are added"
check "... the options after the manifest's own" "$(gate '.modules[1]["config-opts"]')" \
	'["-Dprofile=default","-Dselftest=true","-Dcargo_tests=false"]'
check "... the test arguments to the build options" "$(gate '.["build-options"]["test-args"]')" '["--env=STRICT=1"]'
check "... and the tests are on" "$(gate '.modules[1]["run-tests"]')" "true"
# shellcheck disable=SC2016 # the command substitution must reach the step unexpanded.
OPTION='-Dx=$(touch PWNED)'
manifest "$OPTION" ""
check "an option is data, not code" "$STATUS $(gate '.modules[1]["config-opts"][1]')" "0 \"$OPTION\""
check "... and nothing ran" "$(find "$RUN_IN" -name PWNED)" ""
jq '.modules[1].name = "other"' "$RUN_IN/build-aux/$APP.json" >"$WORK/other.json"
cp "$WORK/other.json" "$RUN_IN/build-aux/$APP.json"
manifest "" ""
expect_fail "a manifest without the module is refused" "exactly one lumen module"

echo "# verify and lint"
new_app
# shellcheck disable=SC2016 # the step's shell expands it.
run_step verify VERIFY_COMMAND='test "$ARCH" = x86_64 && make check-selftest' ARCH=x86_64
check "the repository's check runs, with the architecture" "$STATUS $(calls)" "0 make check-selftest"
run_step verify VERIFY_COMMAND="false; true" ARCH=x86_64
check "a check that fails midway fails the step" "$STATUS" "1"
new_app
run_step lint APP_ID="$APP"
check "the manifest and the repository are linted" "$STATUS $(calls)" "0 flatpak-builder-lint manifest build-aux/$APP.json
flatpak-builder-lint repo repo"
for what in manifest repo; do
	echo "$what" >"$WORK/refuse"
	run_step lint APP_ID="$APP"
	if [ "$STATUS" -ne 0 ]; then ok "a refused $what fails the step"; else not_ok "a refused $what fails the step" "$LOG"; fi
done

echo "# rules"
read -r -d '' RULES <<'JQ' || true
	conditions([
		"build: Download the bump patch: inputs.patch_artifact != ''",
		"build: Apply the bump patch: inputs.patch_artifact != ''",
		"build: Point the screenshots at the commit off the trunk: github.ref != format('refs/heads/{0}', github.event.repository.default_branch)",
		"build: Run the repository's check of the build: inputs.verify_command != ''"]),
	(.jobs | to_entries[] | select(.value.if != null or .value.needs != null) | "\(.key): not unconditional"),
	(select(.jobs.audit.steps // [] | map(select(.run == "make rust-deny")) | length != 1) | "the audit does not run make rust-deny"),
	(select([.jobs.build.strategy.matrix.include[].arch] != ["x86_64", "aarch64"]) | "not both architectures"),
	([steps | select(.step.uses // "" | startswith("flatpak/flatpak-github-actions/flatpak-builder@"))] as $builds
		| [steps | select(.step.id == "lint") | .index] as $lints
		| if ($builds | length) != 1 then "not one Flatpak build" else
			($builds[0].step.with
				| (select(.["save-cache"] != false) | "the build saves a cache"),
				  (select(.cache != expression("inputs.restore_cache")) | "the cache is not the input's"),
				  (select(.["run-tests"] != true) | "the build runs no tests"),
				  (select(.["manifest-path"] != "build-aux/" + expression("steps.conf.outputs.APP_ID") + ".gate.json") | "the build is not of the gate manifest"),
				  (select(.["repo-dir"] != "repo") | "the linted repository is not the build's"),
				  (select(.["keep-build-dirs"] != expression("inputs.verify_command != ''")) | "the check has no build directories")),
			(select(($lints[0] // -1) < $builds[0].index) | "no lint after the build")
		end),
	(steps | select(.step.uses // "" | test("^actions/cache|rust-cache")) | "\(named): a cache of its own"),
	(select(.on.workflow_call.inputs.restore_cache.default != false) | "a cache is restored by default"),
	(select([.jobs.build.steps[] | select(.with.name? == "flatpak-bundle-" + expression("matrix.arch"))] | length != 1) | "no bundle for flatpak-release-assets")
JQ
BUILD='(.jobs.build.steps[] | select(.id == "build"))'
LINT='(.jobs.build.steps[] | select(.id == "lint"))'
AUDIT='(.jobs.audit.steps[] | select(.id == "deny"))'
no_problems
common_controls
planted "a conditional audit" '.jobs.audit.if = "inputs.patch_artifact"' "audit: not unconditional"
planted "a conditional audit step" "$AUDIT.if = \"false\"" "conditional step: audit"
planted "an audit without the advisories" "$AUDIT.run = \"make rust-deny-offline\"" "does not run make rust-deny"
planted "no audit" 'del(.jobs.audit)' "does not run make rust-deny"
planted "a saved cache" "$BUILD.with[\"save-cache\"] = true" "saves a cache"
planted "a cache saved by default" "del($BUILD.with[\"save-cache\"])" "saves a cache"
# shellcheck disable=SC2016 # a workflow expression.
planted "a cache saved by input" "$BUILD"'.with["save-cache"] = "${{ inputs.restore_cache }}"' "saves a cache"
planted "a cache action" '.jobs.build.steps += [{name: "x", uses: ("actions/cache/save@" + "0" * 40)}]' "a cache of its own"
planted "a cache restored by default" '.on.workflow_call.inputs.restore_cache.default = true' "restored by default"
planted "the tests off" "$BUILD.with[\"run-tests\"] = false" "runs no tests"
planted "the plain manifest built" "$BUILD.with[\"manifest-path\"] = \"build-aux/x.json\"" "not of the gate manifest"
planted "no lint" "del($LINT)" "no lint after the build"
planted "a conditional lint" "$LINT.if = \"false\"" "conditional step: build: Lint"
planted "one architecture" 'del(.jobs.build.strategy.matrix.include[1])' "not both architectures"
planted "another bundle name" \
	'(.jobs.build.steps[] | select(.with.name? // "" | startswith("flatpak-bundle-"))).with.name = "bundle"' "no bundle for"

finish
