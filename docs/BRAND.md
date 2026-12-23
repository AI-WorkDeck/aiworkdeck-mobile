<!-- SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->

# Build the phone apps under your own brand

Everything that makes the apps a brand (names, ids, addresses, colours, icons, legal and store texts) is in one folder
that you keep in your own repo. You change no file here, so our updates merge without conflicts.

## 1. Make the brand folder

Copy `brand/fixtures/acme/` of the main repo and change every value; its `brand/README.md` explains the files. The phone
apps need, on top of the common part:

| Value | For |
|---|---|
| `sites.<site>.hosts.cloudBackend`, `sites.<site>.web.origin` | all apps |
| `palette.json` `mobile`: groups `L`, `D`, `S`, `AvL`, `AvD` | all apps |
| `assets.appIcon.mobile` | iPhone, Watch, HarmonyOS |
| `ids.ios.teamId`, `.bundleId` | iPhone. Leave `ids.ios` out to ship without it |
| `ids.android.applicationIdCn` (mainland) and/or `.applicationIdIntl` (Google Play), `.signingKeyAlias`; `assets.appIcon.androidForeground`, `.androidBackground` | Android. An edition without its id is not built |
| `ids.miniprogram.appId`, `legal/<site>/<lang>/terms.md` and `mobile-privacy.md` (or `privacy.md`) | mini program |
| `ids.harmony.bundleName` | HarmonyOS |
| `store/<channel>/<locale>/*.txt` | store listings |

These switch things on; left out, the entry is not shown: `sites.<site>.hosts.caseLibrary`, `.firmPortals`,
`features.mobileAssistantUpsell` (balance, recharge, subscription), `features.darkMode`, a second site (region choice).

## 2. Choose it

```bash
export AWD_BRAND_DIR=/absolute/path/to/your-brand     # in every shell and CI step
npm ci
npm run brand:check                                    # names every missing or wrong value
```

For a trial build with open values (`"TODO ..."`) also set `AWD_BRAND_DRAFT=1`.

## 3. Build

| App | Command | Result |
|---|---|---|
| iPhone, Watch | `cd ios && xcodegen generate`, then Xcode or `fastlane ios beta` | needs three App Store profiles named `<English name> AppStore`, `<English name> LiveActivity AppStore`, `<English name> Watch AppStore` |
| Android | `cd android && ./gradlew :app:assembleCnRelease` or `:app:bundleIntlRelease` | signing: `android/README.md` |
| Mini program | `npm run brand:gen`, then open the folder in WeChat DevTools, or `node scripts/mp-upload.js <version>` | upload key: `~/<ids.dataDirName>/mp-upload-key.pem` or `MP_UPLOAD_KEY` |
| HarmonyOS | `harmony/README.md`, `hvigorw assembleHap` | |

Version numbers are yours and are passed in, never edited: Android `-PversionName=… -PversionCode=…`; iPhone
`export AWD_IOS_VERSION=1.2.0` before fastlane and `scripts/asc-listing.py`, so that the package and the store record match
(with plain xcodebuild: `MARKETING_VERSION=… CURRENT_PROJECT_VERSION=…`).

App Store Connect scripts need your app record: `ASC_APP_ID`.

## 4. Check before you publish

```bash
node .brand-kit/brand/tools/check-output.mjs path/to/your.apk path/to/your.ipa miniprogram
git status --porcelain                                 # prints nothing
```

The first command must report 0 values of the default brand.

## Good to know

- A session is stored under `ids.ios.keychainService` and the application ids. Change them after release and every user is
  signed out or has to install a second app.
- Your WeChat Pay app needs the application id and signature registered with WeChat. The callback name follows your id.
- Phone apps use the system fonts; `fonts.files` is not read here.
- "What's new" texts go into your store folder as `release_notes.txt`.
