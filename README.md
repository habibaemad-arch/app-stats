# App Stats

A private iPhone app (TestFlight only) that shows Emad's downloads, active users and AdMob earnings.

* `job/` – Python job run by `.github/workflows/stats.yml` every 6 hours on GitHub Actions. It reads
  App Store Connect, the Google Play reports bucket and the AdMob API, **encrypts** the result
  (AES-256-GCM, key from the `STATS_PASSPHRASE` secret) and publishes it to this repo's GitHub
  Pages as `stats.json`. Without the passphrase the file is unreadable.
* `ios/` – SwiftUI app + Home Screen widget, built by `.github/workflows/ios.yml` (XcodeGen, cloud Mac,
  Apple cloud signing, TestFlight). The app asks for the passphrase once and keeps it in the Keychain.

No key or password is stored in this repository or in the app. They are repository secrets:

| Secret | What |
|---|---|
| `STATS_PASSPHRASE` | Passphrase (12+ characters) the iPhone app uses to unlock the data |
| `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` | App Store Connect API key (Admin) |
| `ASC_VENDOR_NUMBER` | Payments and Financial Reports vendor number |
| `PLAY_BUCKET` | Play Console > Download reports > "Copy Cloud Storage URI" (gs://pubsite_prod_...) |
| `PLAY_SERVICE_ACCOUNT_JSON` | JSON key of a service account invited in Play Console with "View app information and download bulk reports" |
| `ADMOB_CLIENT_ID`, `ADMOB_CLIENT_SECRET`, `ADMOB_REFRESH_TOKEN` | OAuth client + read-only refresh token for the AdMob API |

Optional variable `PLAY_APP_NAMES`: JSON map of package name to display name.
