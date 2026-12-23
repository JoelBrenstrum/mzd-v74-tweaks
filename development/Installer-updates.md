# Installer updates over Wi-Fi

**Tools > Update Installer** (`usb/tweaks/update-installer/`) downloads the latest GitHub release to the USB
drive. The launcher applies it on Exit.

## Download

- The CMU's `curl` has no SSL support, so `fetch.sh` sends HTTP/1.0 requests through `openssl s_client`.
- GitHub requires TLS 1.2, which needs OpenSSL 1.0.1. Status reports `unavailable` on older versions.
- The CMU clock starts in 1970, so certificates look not yet valid and the peer is not authenticated. Trust
  comes only from the release signature, and the version inside the package must equal the announced one and
  be newer than the installed one.
- `/releases/latest` redirects to the newest tag; prereleases are never offered.
- The official repository is set in `assets/source.conf`, its key in `assets/release-key.pem`. Sources in
  `user/update-installer/sources/` add a repository and its own key; each release is checked only against the key
  of the selected repository.
- **Replace even if older** skips the version comparison, not the signature check.

## Apply

The worker stages files and never replaces the running package:

| Path in `update/` | Content |
| --- | --- |
| `new/` | unpacked release |
| `old/` | previous version, filled while applying |
| `apply.sh` | copy of `lib/update-apply.sh`, usable while `lib/` is missing |
| `ready` | written last: new version, the version it was staged for, and its repository |
| `failed` | `ready`, renamed after a failed or outdated update |
| `apply.log` | log of the last apply |

`autorun.sh` runs a RAM copy of `apply.sh` on Exit or Restart, before it releases the session. It also runs it
at startup when `ready` still exists, which finishes an interrupted update. Folders are swapped by renaming
and `autorun.sh` is replaced last, so the stick can always resume. A failed step restores the old version.

## Signing key

Releases are signed with an RSA key. Create it once, on a computer:

```sh
openssl genrsa -out mzd-release-private.pem 3072
openssl rsa -in mzd-release-private.pem -pubout -out usb/tweaks/update-installer/assets/release-key.pem
```

1. Store the private key as the `RELEASE_SIGNING_KEY` Actions secret (`gh secret set RELEASE_SIGNING_KEY < mzd-release-private.pem`)
   and keep an offline backup. Never commit it.
2. Commit `release-key.pem`.

`publish-release.yml` then uploads `mzd-v74-tweaks-<tag>.zip.sig` next to the ZIP. Until the public key is
committed, the tweak is `unavailable` and releases are published unsigned. Having only one of the two keys
fails the release. A car can only update to releases signed with the key on its USB drive, so a lost or
replaced key means one update on a computer.

## Try it from a fork

The release workflows do not run in forks. Put a build with this tweak on the USB drive
and add the fork as a source with your own public key (see the [tweak README](../usb/tweaks/update-installer/README.md#other-repositories)).
Raise `usb/VERSION`, commit it and publish that version by hand:

```sh
sh build/release-zip.sh dist/mzd-v74-tweaks-X.Y.Z.zip
RELEASE_SIGNING_KEY=$(cat mzd-release-private.pem) sh build/release-sign.sh dist/mzd-v74-tweaks-X.Y.Z.zip <public-key.pem>
gh release create X.Y.Z dist/mzd-v74-tweaks-X.Y.Z.zip dist/mzd-v74-tweaks-X.Y.Z.zip.sig --repo <owner>/mzd-v74-tweaks
```

## Not verified in a vehicle

A full download from GitHub, applying the update, and the relaunch after Exit.

Verified on firmware 74.00.324 (2026-12-24): OpenSSL 1.0.1u, and TLS 1.2 answers from `github.com` and
`release-assets.githubusercontent.com` over `wlan0` with the installer open.
