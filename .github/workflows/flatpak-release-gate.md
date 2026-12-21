# flatpak-release-gate

Reusable workflow for the gate of a release of a Meson and Flatpak application that make-common's
release configuration (`build-aux/release.conf`) describes. It builds the stable manifest the way
Flathub builds it, with the tests on, lints it and audits the dependencies. A release publishes only
when it passed. It writes nothing outside the run.

## Inputs

| Input | Type | Default | Meaning |
| --- | --- | --- | --- |
| `patch_artifact` | string | `""` | An artifact of the calling run holding `bump.patch`, applied to the commit before the build. [`version-bump-pr`](version-bump-pr.md)'s dry run uploads one, `version-bump-pr-patch`. Empty: the commit as it is. |
| `container_image` | string | required | The flatpak-github-actions image to build in, such as `ghcr.io/flathub-infra/flatpak-github-actions:gnome-51`. Its tag is the runtime of the manifest. |
| `rust_toolchain` | string | required | The Rust toolchain of the audit: the one `rust-toolchain.toml` pins, which takes precedence over it. |
| `config_opts` | string | `""` | Meson options added to the application's module, one per line. |
| `test_args` | string | `""` | `test-args` added to the manifest's top-level `build-options`, one per line. |
| `restore_cache` | boolean | `false` | Restore a flatpak-builder cache the caller's CI saved. The gate never saves one, and no input changes that. |
| `verify_command` | string | `""` | A command of the repository run after the build, with `ARCH` set and the build directories kept in `.flatpak-builder/build`. Leave `restore_cache` off with it: a module restored from the cache is not built or tested again. |

There are no outputs. The run uploads `flatpak-bundle-x86_64` and `flatpak-bundle-aarch64`, each
holding `<MODULE>-<arch>.flatpak`, for [`flatpak-release-assets`](flatpak-release-assets.md).

The calling job grants `contents: read`.

## Jobs

| Job | Runs |
| --- | --- |
| `build` | On x86_64 and aarch64, natively: the patch, `make cargo-sources`, the stable manifest with `run-tests` on the application's module, `flatpak-builder-lint` on the manifest and on the exported repository, the bundle. |
| `audit` | `make rust-deny`: cargo-deny with the advisories. It has no condition, because a caller's CI may leave them out of the push a release comes from. |

Off the default branch (a dry run of a pull request branch) the metainfo's screenshot URLs are
pointed at the calling commit, so its own screenshots are mirrored and linted.

## What the repository provides

| File or target | Use |
| --- | --- |
| `build-aux/release.conf`, `scripts/release-conf.sh` | `APP_ID`, `MODULE` and `REPOSITORY` ([make-common](https://github.com/leinardi/make-common)) |
| `build-aux/<APP_ID>.json` | The stable manifest, with one `<MODULE>` module. |
| `data/<APP_ID>.metainfo.xml.in.in` | At least one screenshot on `raw.githubusercontent.com/<REPOSITORY>/<default branch>/`. |
| `make cargo-sources` | Writes `build-aux/cargo-sources.json` from `Cargo.lock`, in the container. |
| `make rust-deny` | cargo-deny, advisories included. |

## Usage

```yaml
jobs:
  gate:
    permissions:
      contents: read
    uses: leinardi/gh-reusable-workflows/.github/workflows/flatpak-release-gate.yaml@<sha> # vX.Y.Z
    with:
      container_image: ghcr.io/flathub-infra/flatpak-github-actions:gnome-51
      rust_toolchain: 1.100.1
```
