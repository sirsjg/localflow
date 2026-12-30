# Releases

## Version

The version is the single line in `VERSION`, as `x.y.z`. `build.sh` writes it into the app, and CI
refuses a tag that doesn't match it. Use patch releases for fixes and minor releases for features.

## Make a release

1. Start from an up-to-date `main` with a clean working tree.
2. Edit `VERSION`, commit, and push `main`.
3. Tag it and push the tag:

```sh
git tag -a v0.1.1 -m 'LocalFlow 0.1.1'
git push origin v0.1.1
```

Never move a published version tag; make a new release instead.

## What CI does

The [Build workflow](../.github/workflows/ci.yml) runs on pushes to `main`, pull requests, version
tags and manual dispatch.

- Every run builds on an Apple silicon runner and runs the unit tests. Branch and pull request
  runs also assemble an ad hoc-signed development app, to prove the bundle builds.
- A version tag signs the app with the Developer ID certificate and the hardened runtime, submits
  it to Apple for notarization, staples the ticket and requires Gatekeeper to accept it.
- The tag run then publishes a GitHub Release with three files: the app ZIP, its SHA-256
  checksum, and `localflow-homebrew.json`, which the Homebrew tap reads.

Missing credentials, a rejected notarization, the wrong signer or a mismatched checksum stop the
release. Signing secrets are scoped to the `macos-release` environment, which only version tags
can use. `GITHUB_TOKEN` can write only in the release job.

## Homebrew

The tap is [sirsjg/homebrew-localflow](https://github.com/sirsjg/homebrew-localflow). Its workflow
checks for a stable, notarized release daily and on manual dispatch, then opens a pull request that
updates `Casks/localflow.rb`. Merge it and the release is installable:

```sh
brew install --cask sirsjg/localflow/localflow
```

The app reads the tap's cask every few hours to learn the latest version. When Homebrew manages
the running copy, **Update to LocalFlow x.y.z…** runs `brew update` and
`brew upgrade --cask sirsjg/localflow/localflow`, then reopens the app. The output goes to
`~/Library/Logs/LocalFlow/update.log`.

## Apple credentials

In this repository's **Settings → Environments → macos-release**, set:

| Secret | Value |
|---|---|
| `APPLE_CERTIFICATE` | Base64 of a PKCS#12 export of the Developer ID Application certificate and its private key |
| `APPLE_CERTIFICATE_PASSWORD` | The password protecting that export |
| `APPLE_API_PRIVATE_KEY` | The contents of the App Store Connect `.p8` API key |
| `APPLE_API_KEY` | That key's Key ID |
| `APPLE_API_ISSUER` | The matching Issuer ID |

The runner imports them into a temporary keychain and deletes it afterwards, even on failure.
Releases must be signed by team `Y35XDMQK6U`; `scripts/release.sh` and the tap both check it.

## Package locally

With the Developer ID certificate in your keychain, store notarization credentials once:

```sh
xcrun notarytool store-credentials localflow --key AuthKey_XXXX.p8 --key-id <key id> --issuer <issuer id>
```

Then `scripts/release.sh` builds, signs, notarizes and writes the ZIP, checksum and Homebrew
metadata to `release-assets/`. `scripts/release.sh --skip-notarize` makes a development archive
marked as not notarized, which the tap refuses.
