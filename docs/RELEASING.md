# Releasing browserer

## Cut a release

1. Check that CI passed on `develop`. Review the changes to shipping code, scripts and workflows before granting them access to signing credentials. Restrict writes and merges to `deploy` to trusted maintainers.
2. Merge `develop` into `deploy`. Each push to `deploy` starts **Release**. To ship the same commit again, choose **Actions > Release > Run workflow** and select `deploy`. Other refs skip the release job.
3. Check the run and the resulting GitHub release. Verify the downloads below. If the tap token is configured, confirm the new cask landed in `hesennivas/homebrew-tap`.

Publishing a release also offers it to every installed copy: the apps read `appcast.xml` from the latest release within a day. To rehearse an update on your Mac without publishing anything, run `scripts/rehearse-update.sh` (see [CONTRIBUTING.md](../CONTRIBUTING.md)).

The root `VERSION` file holds the base version, initially `0.0.1`. Edit it on `develop` only when changing the base. Each release takes the UTC time once when its queued job starts. For example, `0.0.1-20261220093015` creates tag `v0.0.1-20261220093015` on the triggering commit. No manual tag, build counter or per-release edit is needed.

Both bundles use the base as `CFBundleShortVersionString` and the 14 digits `YYYYMMDDHHMMSS` as `CFBundleVersion`. Both About panels show the full version. Local `make app` uses the current UTC second and ad-hoc signing by default. Set `BUILD_NUMBER=20261220093015` for a fixed timestamp. Run `scripts/release.sh --dry-run` on macOS to build and check local packages in `build/release/<version>/` without credentials, notarization or publication.

## One-time setup

Add repository secrets under **Settings > Secrets and variables > Actions** in `hesennivas/browserer`. Keep the private keys and exports outside the checkout. Base64 is reversible. Pipe it directly to the secret setter or paste it from a secure clipboard. Never print it in a log.

### Signing

Use a [Developer ID Application certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates) with its private key. To create one, the Account Holder can use Keychain Access > Certificate Assistant to save a certificate signing request to disk. In Certificates, Identifiers & Profiles, add a Developer ID Application certificate, upload the request, download the certificate and import it on the Mac that created the request.

In Keychain Access > My Certificates, expand the identity and check that the private key is present. Export the certificate and private key together as a password-protected personal information exchange file.

| Required secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | Base64 of the exported `.p12`, including the private key |
| `DEVELOPER_ID_P12_PASSWORD` | Password chosen during export |
| `DEVELOPER_ID_IDENTITY` | Exact certificate common name, e.g. `Developer ID Application: Name (TEAMID)` |

The signing step imports the identity into a temporary keychain and removes it on exit, including on failure. It signs the Settings helper first, then the outer app, with the hardened runtime and secure timestamps. The entitlements stay empty. browserer receives open events and launches browsers through LaunchServices. It needs no automation, JIT or library validation exceptions.

### Notarization

In App Store Connect, an admin can open **Users and Access > Integrations > App Store Connect API > Team Keys** and [generate a team key](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api) with the Developer role for the signing team. Save the private key securely when prompted. It can only be downloaded once.

| Required secret | Value |
| --- | --- |
| `NOTARY_KEY_P8_BASE64` | Base64 of the downloaded `AuthKey_*.p8` |
| `NOTARY_KEY_ID` | Key ID next to that key |
| `NOTARY_ISSUER_ID` | Team's issuer UUID on the Team Keys page |

For example, from a trusted Mac with the GitHub CLI authenticated, substitute the two local paths below. Set the other four required values in the repository settings.

```sh
base64 -i /path/to/signing.p12 | gh secret set DEVELOPER_ID_P12_BASE64 -R hesennivas/browserer
base64 -i /path/to/AuthKey_ID.p8 | gh secret set NOTARY_KEY_P8_BASE64 -R hesennivas/browserer
```

The workflow [notarizes and staples](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) the app before making the final ZIP and DMG. It then signs, notarizes and staples the DMG separately. The release includes a separate dSYM archive for crash symbolication. The built-in workflow token needs contents write access to publish the tag and assets.

### Update signing

In-app updates use [Sparkle](https://sparkle-project.org) with an EdDSA key that belongs to the project, separate from the Developer ID. Every release signs its ZIP and its update feed with this key, and installed apps accept only updates that match the public key they shipped with. Releases refuse to build until it is set up.

On a trusted Mac, from the repository root, create the key in your login keychain and print its public half:

```sh
swift package resolve
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account browserer
```

Put the printed public key in `SUPublicEDKey` in [Config/Info.plist](../Config/Info.plist) and commit it. Then export the private key, store it as a secret and delete the export:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account browserer -x /path/to/update.key
gh secret set UPDATE_PRIVATE_KEY -R hesennivas/browserer < /path/to/update.key
rm /path/to/update.key
```

| Required secret | Value |
| --- | --- |
| `UPDATE_PRIVATE_KEY` | The exported private key, a single base64 line |

Back the key up, for example through an encrypted keychain backup. Installed apps check each update against this key before they unpack it. If the key is lost, the apps cannot verify any later update, and everyone has to download the next version by hand. If it leaks, anyone who can also get a feed in front of users can sign updates that the apps would install, so treat it like the Developer ID key. In either case, publish a release with a new key in `SUPublicEDKey`, signed with the old key while you still have it, and rotate `UPDATE_PRIVATE_KEY`.

### Update feed

`SUFeedURL` in [Config/Info.plist](../Config/Info.plist) points at `https://github.com/hesennivas/browserer/releases/latest/download/appcast.xml`. The release job uploads `appcast.xml` with the other assets. The feed lists only that release, with the commit subjects since the previous release tag as release notes. Installed apps need anonymous access to the feed and the ZIP, so updates only reach users once the repository and its releases are public.

`/releases/latest` skips drafts and pre-releases. To pull a bad release out of the feed, edit it on GitHub and mark it as a pre-release, or delete it. The feed then falls back to the previous release. Apps that already installed the bad version stay on it, because Sparkle never installs an older version. Fix forward with a new release.

### Site download link

The release job also uploads the disk image a second time as `Browserer.dmg`, so the site can link to `https://github.com/hesennivas/browserer/releases/latest/download/Browserer.dmg` and never needs a change for a new version. That link follows the same `/releases/latest` rules as the feed. `SHA256SUMS`, the feed and the Homebrew cask keep using the versioned names.

A push to `deploy` that only changes `site/` does not start a release. The site deploys from `develop` through Railway.

### Homebrew

Once `hesennivas/homebrew-tap` exists, create a [fine-grained personal access token](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens#creating-a-fine-grained-personal-access-token) under Developer settings. Choose the tap owner, set an expiration, select **Only select repositories** and choose only `homebrew-tap`. Grant repository **Contents: Read and write**. Save it as `HOMEBREW_TAP_TOKEN` in browserer. It needs to push to the tap's default branch.

Without this optional secret the workflow publishes the release and logs a notice. Public Homebrew installs require public access to the tap and release DMG. If a tap push fails after publication, download and verify the published DMG, run `scripts/render-cask.sh Browserer-<version>.dmg` from this repo and save its output to `Casks/browserer.rb` in the tap. Commit and push that file there. A new release run would create a different version.

The cask declares `auto_updates true`, so `brew upgrade` leaves updating to the app unless run with `--greedy`.

## Verify the published files

From an empty directory on a Mac with the command line tools, replace the example version with the one on the release. While the repository is private, use a GitHub CLI login with read access.

```sh
version=0.0.1-20261220093015
gh release download "v$version" -R hesennivas/browserer
shasum -a 256 -c SHA256SUMS
dmg="Browserer-$version.dmg"
codesign --verify --strict "$dmg"
xcrun stapler validate "$dmg"
spctl -a -vv -t open --context context:primary-signature "$dmg"
ditto -xk "Browserer-$version.zip" .
codesign --verify --deep --strict Browserer.app
xcrun stapler validate Browserer.app
spctl -a -vv -t exec Browserer.app
```

Check the update feed that installed apps read. Expect the new version, the ZIP's URL and an embedded signature:

```sh
curl -fsSL https://github.com/hesennivas/browserer/releases/latest/download/appcast.xml |
    grep -E 'sparkle:version|enclosure|sparkle-signatures'
```

Expect three matching checksums, valid tickets and two Gatekeeper acceptances from the intended Developer ID. Open the DMG and check that it contains Browserer.app and an Applications link. Confirm that the tag points to the deploy commit and the tap uses the DMG checksum from `SHA256SUMS`.
