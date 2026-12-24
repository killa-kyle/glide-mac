# Publishing Glide for Mac

Use the official release script for every public build. Plain `build.sh` produces a development build. Keep Apple credentials in Xcode and Keychain on the release Mac.

1. In Xcode, sign in to the individual developer team. Check that Xcode can manage Developer ID signing and that the local Apple Development identity is valid. The official script pins team `ZABZ6T3ZCL` and rejects a different team at archive, upload and verification. No API key or Apple password goes into GitHub.
2. On a clean main checkout, run `git submodule update --init --recursive`. Bump both version strings in Info.plist, put the new section first in CHANGELOG.md, test, commit and push. Confirm that the release tag is unused.
3. Choose a new output directory outside the repository on the build volume. Run the following command with the new version in the directory name.

```bash
python3 -B scripts/release.py /Volumes/SSD/Builds/Glide/release-0.5.13 --publish
```

Omit `--publish` for a notarized candidate. Reuse the same directory and commit to resume an accepted upload or publish the candidate. The command builds for Apple silicon with Hardened Runtime, asks Xcode to sign and upload for Developer ID distribution, then exports the notarized app. It verifies the identity, secure timestamp, staple, Gatekeeper acceptance and MCP startup after extracting the ZIP. A missing ticket or failed check stops publication.

Publication creates the version tag and GitHub release with the ZIP and SHA256SUMS. It downloads the public asset, compares the checksum, then commits and pushes the README and GitHub Pages links. Confirm the Pages deployment before clearing the staging folder. If GitHub already published the version and a later step failed, inspect the existing assets and finish the links manually. Never replace a published ZIP in place.

The release script checks the extracted ZIP on every run, including resumed releases. It verifies the Finder label, both bundle names, icon reference and all ten icon renditions against the source artwork. It tests registration retries without granting Accessibility and unregisters only the temporary smoke-test app when the macOS registration utility is available. On a clean Mac and an upgrade, confirm Privacy & Security → Accessibility shows Glide with its parachute icon. Reopen System Settings if it was open during installation.

The Cloudflare Worker at glide.krose.work serves the public GitHub Pages files through HTTPS. Pages updates follow pushes to main. Only changes to site/index.js or the domain configuration need a separate deployment with `wrangler deploy --config site/wrangler.jsonc` from the repository root using the account that owns krose.work.

## In-app updates

Increment both version fields. The release host needs the existing Sparkle signing key in the login Keychain under account `org.glideapp.mac`. Use the pinned Sparkle tools from `scripts/sparkle.sh`. To check the public key run `bin/generate_keys --account org.glideapp.mac -p` and compare with `SUPublicEDKey`. Never regenerate it during a release. Restore the original key securely when moving to a new host.

The publish step signs and verifies the notarized ZIP and feed, then checks the public download before pushing `docs/appcast.xml` and the landing page. Keep the feed byte-for-byte intact. Verify the served XML with `bin/sign_update --account org.glideapp.mac --verify appcast.xml`. Keep the bundle ID, signing team, ChatGPT defaults and Keychain service stable across updates.
