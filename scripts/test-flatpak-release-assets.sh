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
# Tests .github/workflows/flatpak-release-assets.yaml: its inline scripts, extracted with yq, and that
# it takes exactly the artifacts flatpak-release-gate and flathub-check upload.
#
# Needs: bash, git, yq, jq.

set -euo pipefail

WORKFLOW=flatpak-release-assets.yaml
# shellcheck source=scripts/lib-flatpak-tests.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-flatpak-tests.sh"

extract assets conf
extract assets check

echo "# conf"
test_conf

echo "# the list of assets"
assets() {
	rm -rf "$WORK/assets"
	mkdir -p "$WORK/assets"
	local name
	for name in "$@"; do echo content >"$WORK/assets/$name"; done
}
check_assets() {
	RUN_IN="$WORK"
	run_step check MODULE=lumen ASSETS=assets
}
assets flathub-payload.tar lumen-aarch64.flatpak lumen-x86_64.flatpak
check_assets
expect_ok "the two bundles and the payload pass"
: >"$WORK/assets/lumen-aarch64.flatpak"
check_assets
expect_fail "an empty bundle is refused" "Empty release assets"
assets flathub-payload.tar lumen-x86_64.flatpak
check_assets
expect_fail "a missing bundle is refused" "want:"
assets lumen-aarch64.flatpak lumen-x86_64.flatpak
check_assets
expect_fail "a missing payload is refused" "want:"
assets flathub-payload.tar lumen-aarch64.flatpak lumen-x86_64.flatpak extra
check_assets
expect_fail "an unexpected file is refused" "extra"
assets flathub-payload.tar other-aarch64.flatpak other-x86_64.flatpak
check_assets
expect_fail "another application's bundles are refused" "other-aarch64.flatpak"

echo "# rules"
read -r -d '' RULES <<'JQ' || true
	def steps_of($action): [.jobs.assets.steps[] | select(.uses // "" | startswith($action))];
	"_flatpak/release-assets" as $files
	| conditions([]),
	(.jobs | to_entries[] | select(.value.if != null or .value.needs != null) | "\(.key): not unconditional"),
	(steps_of("actions/download-artifact@") as $downloads
		| select(($downloads | map(.with)) != [{pattern: "{flatpak-bundle-*,flathub-payload}", "merge-multiple": true, path: $files}])
		| "it does not download the bundles and the payload into one directory"),
	(steps_of("actions/upload-artifact@") as $uploads
		| select(($uploads | map(.with | [.name, .path])) != [["release-assets", $files]])
		| "it does not upload that directory as release-assets"),
	(select([.jobs.assets.steps[] | select(.id == "check") | .env.ASSETS] != [$files]) | "the checked directory is not the artifact's"),
	(select([.jobs.assets.steps[] | (.uses // .id // "" | split("@")[0])][-2:] != ["check", "actions/upload-artifact"]) | "the files are not checked before the upload")
JQ
no_problems
common_controls
planted "a conditional check" '(.jobs.assets.steps[] | select(.id == "check")).if = "false"' "conditional step: assets: Check"
planted "no check" 'del(.jobs.assets.steps[] | select(.id == "check"))' "the checked directory is not the artifact's"
planted "another pattern" '(.jobs.assets.steps[] | select(.with.pattern?)).with.pattern = "*"' "does not download the bundles and the payload"
planted "another artifact" '(.jobs.assets.steps[] | select(.with.name?)).with.name = "assets"' "does not upload that directory"
planted "another directory" '(.jobs.assets.steps[] | select(.with.name?)).with.path = "."' "does not upload that directory"
planted "an upload before the check" '.jobs.assets.steps |= (.[:-2] + [.[-1], .[-2]])' "not checked before the upload"

# The names the pattern matches are those the two other workflows upload.
uploads() {
	to_json "$WORKFLOWS/$1" | jq -r '[.jobs[].steps[]? | select(.uses // "" | startswith("actions/upload-artifact@")) | .with.name] | join(" ")'
}
# shellcheck disable=SC2016 # a workflow expression.
check "flatpak-release-gate uploads the bundles only" "$(uploads flatpak-release-gate.yaml)" 'flatpak-bundle-${{ matrix.arch }}'
check "flathub-check uploads the payload, and a test source the pattern leaves out" \
	"$(uploads flathub-check.yaml)" "flathub-payload flathub-test-source"

finish
