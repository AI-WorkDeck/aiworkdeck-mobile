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
| `pricing.json` | only if you sell something in the apps, see below |

These switch things on; left out, the entry is not shown: `sites.<site>.hosts.caseLibrary`, `.firmPortals`,
`features.darkMode`, a second site (region choice).

**Prices.** Each app sells only what `pricing.json` names for its shop. What is not there is not shown and no shop is asked
for it; without the file no app has a balance, plan or top-up.

| App | Top-up | Plan |
|---|---|---|
| iPhone | `cn.topUp.products.appstore` | `cn.pro.products.appstore` |
| Android, mainland (WeChat Pay) | `cn.topUp.amounts`, no product ids | `cn.pro`; your server quotes the price |
| Android, Google Play | `intl.topUp.products.googleplay` | not sold |
| Mini program | `cn.topUp.products.wxvp`, at most 100 yuan each | shows its state when `cn.pro` is there |
| HarmonyOS | sends people to the mini program, so as there | as there |

Before every release compare each id and price by hand with the shop consoles (App Store Connect, Google Play Console, WeChat).
Nothing else does it: your server credits the amount in `pricing.json`, whatever the shop took. `npm run brand:check` prints
them all. An id has at most 40 small letters, digits, dots and underscores (WeChat: no dots, at most 100 yuan an item).
A purchase someone already paid is still collected and sent to your server after you change or remove a product. The phone apps
have no limits that an unlock would lift. `features.mobileAssistantUpsell: false` hides all of this even when there are prices,
and the apps then say only that a feature is not available for the account, without naming a plan or a way to pay.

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

## 4. Or let GitHub build it

Fork this repo, enable Actions in the repo that holds your brand folder, and add one file there,
`.github/workflows/phone-apps.yml`. Replace `YOUR-ORG`; use a release tag or commit of your fork instead of `main` to
stay on one version.

```yaml
name: phone-apps
on:
  workflow_dispatch:
    inputs:
      version: { description: "Version, for example 1.2.0", required: true }
permissions:
  contents: read
jobs:
  build:
    uses: YOUR-ORG/aiworkdeck-mobile/.github/workflows/brand-build.yml@main
    with:
      brand_repo: ${{ github.repository }}
      brand_ref: ${{ github.sha }}
      brand_path: .                      # folder that holds brand.json
      version: ${{ inputs.version }}
      # build_number: "1200"             # default: the run number; must grow with every store upload
    secrets:
      ANDROID_CN_KEYSTORE_B64: ${{ secrets.ANDROID_CN_KEYSTORE_B64 }}
      ANDROID_CN_STORE_PASSWORD: ${{ secrets.ANDROID_CN_STORE_PASSWORD }}
      ANDROID_CN_KEY_PASSWORD: ${{ secrets.ANDROID_CN_KEY_PASSWORD }}
      ANDROID_INTL_KEYSTORE_B64: ${{ secrets.ANDROID_INTL_KEYSTORE_B64 }}
      ANDROID_INTL_STORE_PASSWORD: ${{ secrets.ANDROID_INTL_STORE_PASSWORD }}
      ANDROID_INTL_KEY_PASSWORD: ${{ secrets.ANDROID_INTL_KEY_PASSWORD }}
      DIST_P12_B64: ${{ secrets.DIST_P12_B64 }}
      DIST_P12_PASSWORD: ${{ secrets.DIST_P12_PASSWORD }}
      APPSTORE_PROFILE_B64: ${{ secrets.APPSTORE_PROFILE_B64 }}
      LA_PROFILE_B64: ${{ secrets.LA_PROFILE_B64 }}
      WATCH_PROFILE_B64: ${{ secrets.WATCH_PROFILE_B64 }}
      # BRAND_REPO_TOKEN: ${{ secrets.BRAND_REPO_TOKEN }}   # only if the brand folder is in another private repo
```

The fork must be public, or in the same organisation with Actions access allowed for that repo and read access for the
token. Start without any secret: you get unsigned packages that prove the brand is right.

| Secret | Content |
|---|---|
| `ANDROID_CN_KEYSTORE_B64`, `ANDROID_INTL_KEYSTORE_B64` | keystore file of that edition as base64; key alias `<ids.android.signingKeyAlias>-cn` or `-intl` |
| `ANDROID_CN_STORE_PASSWORD`, `ANDROID_CN_KEY_PASSWORD`, `ANDROID_INTL_STORE_PASSWORD`, `ANDROID_INTL_KEY_PASSWORD` | their passwords |
| `DIST_P12_B64`, `DIST_P12_PASSWORD` | Apple Distribution certificate with its key as base64, and its password |
| `APPSTORE_PROFILE_B64`, `LA_PROFILE_B64`, `WATCH_PROFILE_B64` | the three App Store profiles from step 3 as base64 |

Make base64 with `base64 -i file | tr -d '\n'`. The run gives three downloads: `android` (.apk and .aab per edition), `ios`
(`App.xcarchive.zip`, and the .ipa when signed) and `miniprogram` (open it in WeChat DevTools). It checks every package for values of
our brand and never sends anything to a store; you upload it yourself.

## 5. Check before you publish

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
