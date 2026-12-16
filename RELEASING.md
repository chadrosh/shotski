# Releasing Shotski

A release is one signed, notarized `Shotski-<version>.dmg` attached to a GitHub release.
People download it, drag it to Applications, and it opens with no warnings.

## One-time setup (on the Mac and Apple account that will sign releases)

1. **Get the repo onto that Mac.** Clone it: `git clone https://github.com/chadrosh/shotski.git`
2. **Install the build tools** if they're missing: `xcode-select --install`.
3. **Create a Developer ID certificate** (needs a paid Apple Developer account).
   - With Xcode: Settings → Accounts → your team → Manage Certificates → **+** → *Developer ID Application*.
   - Without Xcode: Keychain Access → Certificate Assistant → *Request a Certificate From a Certificate Authority*
     (save to disk), upload it at developer.apple.com → Certificates → **+** → *Developer ID Application*,
     then download the certificate and double-click it.
   - Check it: `security find-identity -v -p codesigning` should list
     `Developer ID Application: Your Name (TEAMID)`.
4. **Save notarization credentials once.** Make an app-specific password at account.apple.com
   (Sign-In and Security → App-Specific Passwords), then:
   ```sh
   xcrun notarytool store-credentials shotski-notary --apple-id you@example.com --team-id TEAMID
   ```
5. **Create `.release.env`** in the repo (git ignores it):
   ```sh
   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"
   BUNDLE_ID=com.yourname.shotski
   ```
   Pick the bundle ID once and keep it forever. macOS ties permissions and settings to it.

## Every release

1. Bump `VERSION` (for example `1.0.1`), add a dated entry to `VERSIONS.md`, run `scripts/check.sh`, and commit.
2. Run `scripts/release.sh`. It stops if there are uncommitted changes, runs the tests, builds a universal app (ignoring `.local.env`), notarizes it, builds the DMG, notarizes and staples the DMG,
   and checks it the way Gatekeeper will. Apple usually takes 2 to 10 minutes per notarization.
3. Push `main`, then tag the commit the DMG was built from and publish. Each step runs only if the one before it worked:
   ```sh
   V=$(cat VERSION) && DMG=dist/Shotski-$V.dmg &&
   git tag v$V $(cat $DMG.commit) && git push origin v$V &&
   gh release create v$V $DMG --verify-tag --title "Shotski $V" --notes "What changed..."
   ```

## Before the repo goes public (first time)

- `git log --stat` shows no keys, `.env` files or personal captures. The repo started clean, so this is a quick look.
- Search GitHub and the App Store for "Shotski" to avoid a name clash.
- After it's public: turn on private vulnerability reporting (SECURITY.md points people to it):
  `gh api -X PUT repos/chadrosh/shotski/private-vulnerability-reporting`
- Once the first release is up, remove the "first signed release is on its way" note from the README's Download section.

## Optional: `brew install --cask shotski`

Create a public repo named `homebrew-shotski` with `Casks/shotski.rb`:

```ruby
cask "shotski" do
  version "1.0.0"
  sha256 "<shasum -a 256 printed by release.sh>"
  url "https://github.com/chadrosh/shotski/releases/download/v#{version}/Shotski-#{version}.dmg"
  name "Shotski"
  desc "Menu-bar screenshots, recordings and a searchable capture library"
  homepage "https://github.com/chadrosh/shotski"
  depends_on macos: ">= :sequoia"
  app "Shotski.app"
  # Not ~/Library/Application Support/Shotski: that's people's library, notes and unsaved recordings.
  zap trash: "~/Library/Preferences/com.yourname.shotski.plist"
end
```

People then run `brew install --cask chadrosh/shotski/shotski`.
