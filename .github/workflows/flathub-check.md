# flathub-check

Reusable workflow for the Flathub side of a release of an application that make-common's release
configuration (`build-aux/release.conf`) describes. It writes the payload of the Flathub repository,
lints it, prints its diff against the Flathub branch and builds it from a clean directory. It pushes
nothing: the maintainer opens the Flathub pull request from the release, with make-common's
`flathub-release.sh`.

## Inputs

| Input | Type | Default | Meaning |
| --- | --- | --- | --- |
| `tag` | string | required | The release tag the manifest names, `vX.Y.Z`. It need not exist yet. |
| `patch_artifact` | string | `""` | An artifact of the calling run holding `bump.patch`, applied to the commit first. Empty: the commit as it is. |
| `container_image` | string | required | The flatpak-github-actions image, as for [`flatpak-release-gate`](flatpak-release-gate.md). |
| `build_payload` | boolean | `true` | Build the payload on both architectures. Off, it is still written, linted and compared. |

There are no outputs. The run uploads `flathub-payload`, holding `flathub-payload.tar`, for
[`flatpak-release-assets`](flatpak-release-assets.md), and with a patch `flathub-test-source`, which
only its own `build` job reads.

The calling job grants `contents: read`.

## Jobs

### prepare

`make cargo-sources`, then `scripts/flathub-manifest.sh` writes the payload, which is packed into a
reproducible archive. `flatpak-builder-lint` checks its manifest. The diff is printed for review:

| The release | Compared with |
| --- | --- |
| `v0.*` | `beta`, or `master` while there is no `beta` |
| any other | `master` |
| any, with `build-aux/flathub/first-submission` committed | nothing: the Flathub repository does not exist yet |

A difference beyond the application source's tag and commit, in the manifest or in a module file or
patch (new, changed, or only on the branch), never fails the check; the log shows its diff, and the
summary names it and says whether `cargo-sources.json` differs as well. A Flathub repository that
cannot be read fails it.

### build

The payload is unpacked into a directory with no checkout of the application and built there by
`flatpak-builder`. The tag does not exist yet, so the build uses a copy of the manifest whose
application source is the same git source without a tag: the calling commit on GitHub, or, with a
patch, a temporary repository holding exactly the patched tree.

## What the repository provides

`build-aux/release.conf`, the stable manifest, `make cargo-sources`, and make-common's
`release-conf.sh`, `flathub-manifest.sh` and `flathub-refs.jq` in `scripts/`. It ignores `_flatpak/`,
where everything is written, and its manifest's `dir` source skips it.

## Usage

A dry run, which proves that the payload builds:

```yaml
jobs:
  flathub:
    needs: bump
    permissions:
      contents: read
    uses: leinardi/gh-reusable-workflows/.github/workflows/flathub-check.yaml@<sha> # vX.Y.Z
    with:
      tag: ${{ needs.bump.outputs.tag }}
      patch_artifact: version-bump-pr-patch
      container_image: ghcr.io/flathub-infra/flatpak-github-actions:gnome-51
```
