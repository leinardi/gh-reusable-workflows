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
# What the tests of the Flatpak release workflows share: extracting and running a step's script, the
# rules every one of these workflows holds, and planting a violation in a copy of one. Sourced by
# scripts/test-flatpak-release-gate.sh, test-flathub-check.sh and test-flatpak-release-assets.sh,
# which set WORKFLOW first.
#
# Needs: bash, git, yq, jq.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORKFLOWS="$ROOT/.github/workflows"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/home"
PATH="$WORK/bin:$PATH"

# The workflow as JSON, read with jq everywhere: mikefarah's yq v4, or the jq wrapper of that name.
to_json() { yq -o=json '.' "$1" 2>/dev/null || yq '.' "$1"; }
JSON="$WORK/workflow.json"
# shellcheck disable=SC2153 # the test that sources this file sets WORKFLOW.
to_json "$WORKFLOWS/$WORKFLOW" >"$JSON"

PASS=0
FAIL=0
ok() {
	PASS=$((PASS + 1))
	echo "ok   - $1"
}
not_ok() {
	FAIL=$((FAIL + 1))
	echo "FAIL - $1"
	if [ -n "${2:-}" ]; then
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$2"
	fi
}
check() {
	if [ "$2" = "$3" ]; then ok "$1"; else not_ok "$1" "want: $3
got:  $2"; fi
}
finish() {
	echo
	echo "$PASS passed, $FAIL failed"
	[ "$FAIL" -eq 0 ]
}

# extract JOB STEP_ID: the step's script, as the workflow runs it.
extract() {
	jq -r --arg job "$1" --arg id "$2" '.jobs[$job].steps[] | select(.id == $id) | .run // empty' \
		"$JSON" >"$WORK/$2.sh"
	if [ ! -s "$WORK/$2.sh" ]; then
		echo "no script with id '$2' in job '$1' of $WORKFLOW" >&2
		exit 1
	fi
}
# run_step STEP_ID [NAME=VALUE...] runs it in $RUN_IN, the caller's checkout, with a home of its own,
# since a script may write the global git configuration.
run_step() {
	local script=$1
	shift
	OUT_FILE="$WORK/output"
	SUMMARY_FILE="$WORK/summary"
	: >"$OUT_FILE"
	: >"$SUMMARY_FILE"
	STATUS=0
	LOG=$(cd "$RUN_IN" && env HOME="$WORK/home" GITHUB_WORKSPACE="$RUN_IN" GITHUB_OUTPUT="$OUT_FILE" \
		GITHUB_STEP_SUMMARY="$SUMMARY_FILE" "$@" bash "$WORK/$script.sh" 2>&1) || STATUS=$?
	# The tests read both.
	# shellcheck disable=SC2034
	OUTPUT=$(cat "$OUT_FILE") SUMMARY=$(cat "$SUMMARY_FILE")
}
expect_ok() {
	if [ "$STATUS" -eq 0 ]; then ok "$1"; else not_ok "$1 (status $STATUS)" "$LOG"; fi
}
expect_fail() {
	if [ "$STATUS" -ne 0 ] && grep -qF -- "$2" <<<"$LOG"; then ok "$1"; else not_ok "$1 (want a failure with '$2', status $STATUS)" "$LOG"; fi
}
# A command that records its arguments, one call a line, in $WORK/calls, and fails when one of them
# is the content of $WORK/refuse.
stub() {
	cat >"$WORK/bin/$1" <<-'STUB'
		#!/usr/bin/env bash
		work=$(dirname "$(dirname "$0")")
		echo "$(basename "$0") $*" >>"$work/calls"
		for arg in "$@"; do
			[ ! -e "$work/refuse" ] || [ "$arg" != "$(cat "$work/refuse")" ] || exit 1
		done
	STUB
	chmod +x "$WORK/bin/$1"
}
calls() { cat "$WORK/calls" 2>/dev/null || true; }

# The rules every one of these workflows holds, as jq functions that print what breaks one.
# shellcheck disable=SC2016 # a jq program.
COMMON_RULES='
	def expression(name): "${{ " + name + " }}";
	def steps: .jobs | to_entries[] | .key as $job | .value.steps | to_entries[]
		| {job: $job, index: .key, step: .value};
	def named: "\(.job), step \(.step.name)";
	# The steps that may be skipped are only the $allowed ones, as "job: name: condition".
	def conditions($allowed):
		[steps | select(.step.if != null) | "\(.job): \(.step.name): \(.step.if)"] as $have
		| ($have - $allowed)[] | "conditional step: \(.)";
	def common:
		(select((.on | keys) != ["workflow_call"]) | "it runs on more than a call"),
		(select(.permissions != {}) | "the workflow has permissions of its own"),
		(select(.defaults.run != {shell: "bash"}) | "the scripts do not run in bash"),
		(.jobs | to_entries[]
			| (select(.value.permissions != {contents: "read"}) | "\(.key): not contents: read only"),
			  (select(.value["timeout-minutes"] == null) | "\(.key): no timeout"),
			  (select(.value.environment != null) | "\(.key): runs in an environment"),
			  (select(.value.uses != null) | "\(.key): calls another workflow"),
			  (select(.value["continue-on-error"] != null) | "\(.key): continues on error")),
		(select(tostring | test("secrets[.\\[]|github\\.token")) | "it reads a token or a secret"),
		(steps
			| (select(.step.uses != null) | select(.step.uses | test("@[0-9a-f]{40}$") | not) | "\(named): not pinned to a commit"),
			  (select(.step["continue-on-error"] != null) | "\(named): continues on error"),
			  (select(.step.run // "" | contains("${{")) | "\(named): an expression in the script"),
			  (select((.step.run // "") | contains("\n") and (startswith("set -euo pipefail\n") | not))
				| "\(named): does not stop at a failure"),
			  (select(.step.uses // "" | startswith("actions/upload-artifact@"))
				| select(.step.with.overwrite != true)
				| "\(named): a re-run cannot upload its artifact again"),
			  (select(.step.uses // "" | startswith("actions/checkout@"))
				| select(.step.with != {ref: expression("github.sha"), "persist-credentials": false})
				| "\(named): not the calling commit without credentials"));
'
# problems FILE: what breaks a rule, one per line. RULES is the workflow's own jq program.
problems() { jq -r "$COMMON_RULES common, ($RULES)" "$1"; }
no_problems() {
	local found
	found=$(problems "$JSON") || found="the rules did not run"
	check "the workflow holds every rule" "$found" ""
}
# planted NAME JQ_EDIT MESSAGE: the edit changes the workflow and the rules then say MESSAGE.
planted() {
	local found
	jq "$2" "$JSON" >"$WORK/planted.json"
	if cmp -s <(jq -S . "$JSON") <(jq -S . "$WORK/planted.json"); then
		not_ok "planted: $1" "the edit changes nothing"
		return
	fi
	found=$(problems "$WORK/planted.json") || found="the rules did not run"
	if grep -qF -- "$3" <<<"$found"; then ok "planted: $1"; else not_ok "planted: $1" "want: $3
got:  $found"; fi
}
# shellcheck disable=SC2016 # jq programs.
common_controls() {
	local first='(.jobs | to_entries[0].key) as $job | .jobs[$job]'
	planted "a write permission" "$first.permissions.contents = \"write\"" "not contents: read only"
	planted "a dispatch" '.on.workflow_dispatch = null' "runs on more than a call"
	planted "a push" '.on.push = {branches: ["main"]}' "runs on more than a call"
	planted "an environment" "$first.environment = \"release\"" "runs in an environment"
	planted "a permission for every job" '.permissions = {contents: "read"}' "permissions of its own"
	planted "another shell in a container" 'del(.defaults)' "do not run in bash"
	planted "no timeout" "${first%.jobs*}del(.jobs[\$job][\"timeout-minutes\"])" "no timeout"
	planted "a nested reusable workflow" '.jobs.nested = {uses: "./.github/workflows/x.yaml", steps: []}' "calls another workflow"
	planted "a token" "$first"'.steps[0].env.TOKEN = "${{ github.token }}"' "reads a token or a secret"
	planted "an action on a tag" "$first"'.steps += [{name: "x", uses: "actions/cache@v6"}]' "not pinned to a commit"
	planted "a step that may fail" "$first"'.steps[0]["continue-on-error"] = true' "continues on error"
	planted "an input in a script" "$first"'.steps += [{name: "x", run: "echo ${{ inputs.tag }}"}]' "an expression in the script"
	planted "a script that goes on after a failure" "$first"'.steps += [{name: "x", run: "false\ntrue\n"}]' "does not stop at a failure"
	planted "an upload that a re-run cannot repeat" \
		'del(.jobs[].steps[] | select(.uses // "" | startswith("actions/upload-artifact@")) | .with.overwrite)' "a re-run cannot upload"
	planted "a checkout that keeps its credentials" \
		'(.jobs[].steps[] | select(.uses // "" | startswith("actions/checkout@")) | .with["persist-credentials"]) = true' "without credentials"
}

# The application the scripts run on: its checkout, with stubs of the make-common scripts they call.
APP=dev.example.Lumen
N=0
new_app() {
	N=$((N + 1))
	RUN_IN="$WORK/app-$N"
	rm -f "$WORK/calls" "$WORK/refuse"
	mkdir -p "$RUN_IN/scripts" "$RUN_IN/build-aux" "$RUN_IN/data"
	cat >"$RUN_IN/scripts/release-conf.sh" <<-'CONF'
		#!/usr/bin/env bash
		printf '%s\n' APP_ID=dev.example.Lumen MODULE=lumen REPOSITORY=example/lumen LEGACY_FLOOR=
	CONF
	chmod +x "$RUN_IN/scripts/release-conf.sh"
	cat >"$RUN_IN/build-aux/$APP.json" <<-'JSON'
		{
		    "app-id": "dev.example.Lumen",
		    "modules": [
		        "modules/engine.json",
		        {
		            "name": "lumen",
		            "config-opts": ["-Dprofile=default"],
		            "sources": [{"type": "dir", "path": ".."}, "cargo-sources.json"]
		        }
		    ]
		}
	JSON
	git init -q -b main "$RUN_IN"
	git -C "$RUN_IN" config user.email test@example.com
	git -C "$RUN_IN" config user.name test
	git -C "$RUN_IN" config commit.gpgsign false
	printf '_flatpak/\n' >"$RUN_IN/.gitignore"
	echo 'version = "1.2.0"' >"$RUN_IN/Cargo.toml"
	git -C "$RUN_IN" add -A
	git -C "$RUN_IN" commit -q -m "chore(repo): initial commit"
	# shellcheck disable=SC2034 # the tests read it.
	HEAD_SHA=$(git -C "$RUN_IN" rev-parse HEAD)
}
# A bump patch at $WORK/bump.patch, for the checkout as new_app left it.
write_patch() {
	echo 'version = "1.2.1"' >"$RUN_IN/Cargo.toml"
	git -C "$RUN_IN" diff >"$WORK/bump.patch"
	git -C "$RUN_IN" checkout -q -- Cargo.toml
}

# The steps several of them share.
test_conf() {
	new_app
	run_step conf
	check "release.conf: its lines are the step's outputs" "$STATUS $OUTPUT" "0 APP_ID=dev.example.Lumen
MODULE=lumen
REPOSITORY=example/lumen
LEGACY_FLOOR="
	printf '#!/usr/bin/env bash\necho "release-conf: unknown key" >&2\nexit 1\n' >"$RUN_IN/scripts/release-conf.sh"
	run_step conf
	expect_fail "a refused release.conf fails the step" "unknown key"
}
test_patch() {
	new_app
	write_patch
	run_step patch PATCH="$WORK/bump.patch"
	expect_ok "the bump patch applies"
	check "... to the index and the tree" "$(git -C "$RUN_IN" status --porcelain)" "M  Cargo.toml"
	run_step patch PATCH="$WORK/bump.patch"
	expect_fail "a patch that does not apply fails the step" "Cargo.toml"
}
