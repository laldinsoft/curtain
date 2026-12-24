# Releasing Curtain

A release is a notarized `Curtain.dmg` attached to a GitHub Release. The
README's download link points at `releases/latest/download/Curtain.dmg`,
so publishing a release is all it takes for new downloads to get it.

Signing uses the **Laldinsoft Ltd** team (`A8F2K75G7M`) and its
**Developer ID Application** certificate, the same one DayScribe and Trading Clock use.

## Publishing a release

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in
   `Resources/Info.plist`.
2. In `CHANGELOG.md`, rename `## Unreleased` to `## X.Y.Z — YYYY-MM-DD`. That
   section becomes the release notes.
3. Commit, then tag and push:

   ```sh
   git tag vX.Y.Z
   git push origin main vX.Y.Z
   ```

The **Release** workflow checks the tag matches `Info.plist`, runs
`scripts/release.sh`, and publishes the release. Notarization uploads the app
twice (the app, then the disk image), so expect 10–20 minutes.

## What the in-app updater relies on

From the release after 0.3.0, the app updates itself from
`api.github.com/repos/laldinsoft/curtain/releases/latest`.

**How to publish (the rule for us).** Tag `vX.Y.Z`, equal to
`CFBundleShortVersionString` (the Release workflow checks this), and attach
`Curtain.dmg` and `Curtain.dmg.sha256` as `scripts/release.sh` makes them: the
app signed with the Developer ID of team `A8F2K75G7M`, bundle id
`com.laldinsoft.curtain`, notarized and stapled, the image signed and
notarized. A pre-release is the way to publish a build the updater must not
offer. The bundle id and the team must never change: they are also what macOS
ties the app's Accessibility access to.

**What every installed copy checks (the code).** It reads `releases/latest`
(GitHub leaves out drafts and pre-releases, and the app refuses them too) and
acts only if:

- the tag is `v` and one to four numbers (`v1.2` is read as 1.2.0; anything
  with a suffix is refused), and newer than the running copy;
- the assets are named exactly `Curtain.dmg` and `Curtain.dmg.sha256`, over
  `https`, within the size caps in `UpdateLimits`;
- the image matches the published SHA-256 and is signed by the team;
- the app inside meets the Developer ID requirement for this bundle id and
  team and is notarized (the code requirement's `notarized`; the app doesn't
  separately check that the ticket is stapled), Gatekeeper accepts it, and its
  version equals the tag;
- the copy that is running is still at its path (same folder entry, bundle id
  and version as at launch; its contents aren't fingerprinted), its folder is
  writable, and its disk can swap two folders in one step.

A release that misses any of these is refused, and nothing is replaced. After a
swap the old copy goes to the Trash; nothing is ever deleted.

**When it reaches users.** A running copy with both switches on reads the feed
about 30 seconds after it starts and then about once a day. It downloads the
release then, and installs it once that Mac's curtain has been open for a
minute. Copies that aren't running, are asleep or have checking off get it
later or not at all.

A debug build (`swift build`, not `make build`) takes `--update-feed <file>`, a
local JSON file in the shape of GitHub's `releases/latest` whose asset links
may be `file:` URLs, for trying the updater against a local image.

## Releasing from a Mac instead

With the Developer ID certificate in your keychain and notary credentials
stored once:

```sh
xcrun notarytool store-credentials laldinsoft-notary \
  --key AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <issuer id>
make release
gh release create vX.Y.Z dist/Curtain.dmg dist/Curtain.dmg.sha256 \
  --title "Curtain X.Y.Z" --notes-file <(awk '/^## /{n++} n==1' CHANGELOG.md | tail -n +2)
```

`CURTAIN_NOTARY_PROFILE` selects a different profile name.

## Repository secrets

The same five secrets as DayScribe, on this repository or the organisation.
`scripts/set-release-secrets.sh` sets all five from the `.p12` and `.p8` in
`~/keys`, asking only for the `.p12` password and the Issuer ID:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | The Developer ID certificate and key exported from Keychain Access as `.p12`, base64-encoded |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen when exporting the `.p12` |
| `NOTARY_KEY_P8` | The full text of the App Store Connect API key, `AuthKey_XXXXXXXXXX.p8` |
| `NOTARY_KEY_ID` | That key's Key ID |
| `NOTARY_ISSUER_ID` | The Issuer ID shown above the keys list in App Store Connect |
