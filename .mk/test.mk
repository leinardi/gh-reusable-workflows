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

ifndef MK_LOCAL_TEST_INCLUDED
MK_LOCAL_TEST_INCLUDED := 1

.PHONY: test
test: ## Test the inline scripts of the reusable workflows (stub gh, no network, no token)
	@"$(REPO_ROOT)/scripts/test-simple-tag-and-release.sh"
	@"$(REPO_ROOT)/scripts/test-version-bump-pr.sh"
	@"$(REPO_ROOT)/scripts/test-release-on-merge.sh"
	@"$(REPO_ROOT)/scripts/test-dependabot-release.sh"
	@"$(REPO_ROOT)/scripts/test-pre-commit-warmup.sh"
	@"$(REPO_ROOT)/scripts/test-flatpak-release-gate.sh"
	@"$(REPO_ROOT)/scripts/test-flathub-check.sh"
	@"$(REPO_ROOT)/scripts/test-flatpak-release-assets.sh"

endif # MK_LOCAL_TEST_INCLUDED
