# flatpak-release-assets

Reusable workflow that collects what [`flatpak-release-gate`](flatpak-release-gate.md) and
[`flathub-check`](flathub-check.md) uploaded in the calling run into one artifact, `release-assets`,
and checks that it holds exactly the files a release attaches, none of them empty:

- `flathub-payload.tar`
- `<MODULE>-aarch64.flatpak`
- `<MODULE>-x86_64.flatpak`

`MODULE` comes from `build-aux/release.conf`, read with make-common's `scripts/release-conf.sh`.

It has no inputs and no outputs. The calling job grants `contents: read`.

Call it from the publish run and from the dry run, so that a dry run covers everything up to the tag.
[`simple-tag-and-release`](simple-tag-and-release.md) attaches the artifact.

## Usage

```yaml
jobs:
  assets:
    needs: [gate, flathub]
    permissions:
      contents: read
    uses: leinardi/gh-reusable-workflows/.github/workflows/flatpak-release-assets.yaml@<sha> # vX.Y.Z

  publish:
    needs: [decide, assets]
    permissions:
      contents: write
    uses: leinardi/gh-reusable-workflows/.github/workflows/simple-tag-and-release.yaml@<sha> # vX.Y.Z
    with:
      version: ${{ needs.decide.outputs.tag }}
      artifact_name: release-assets
```
