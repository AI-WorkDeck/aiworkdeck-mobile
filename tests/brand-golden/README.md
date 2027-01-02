<!-- SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->

# Recorded texts and values of the default brand

CI compares the app with these files, so that the default brand does not change by accident. After a wanted change run
`node .brand-kit/brand/tools/snapshot.mjs --record --golden "$PWD/tests/brand-golden"` and give the reason in the PR.
Ids and names of real builds are checked separately, against `tests/fixtures/identity-default.json`.

First recorded from be050b2, the last commit before the brand work. Accepted changes since then:

| Differences | What | Seen by a user |
|---|---|---|
| 6 | Turkish texts: straight instead of curly apostrophe after the name (approved 2026-12-22): `guest.projects`, `login.accountHelp.register`, `login.accountHelp.reset`, `assistants.offline`, `assistants.noDesktop`, `assistants.updateDesktop` | yes |
| 20 | `login.region.intlHint` removed in all 20 languages; no screen used it | no |
| 5 | support address and album folder are read from the brand, no longer written in the code | no, same values |
| 5 | generated `Capabilities.*` and the HarmonyOS index: case library, firm portals and filing number moved to the brand file | no, same values |
| 1 | keychain name of the firm trial code is made from the session name | no, same value; `testSessionKeychainNameNeverChanges` |
| 3 | the product ids and amounts moved from `contract/products.json` to `pricing.json` of the brand, so the three generated `Products` files are no longer tracked | no, same values; `tests/fixtures/products-default.json` |
| 40 new | `personal.assistantConsent.processor.cn` and `.intl` in all 20 languages: who processes the content, shown before the Assistant is turned on (dev-board#3076) | yes |
| 4 | generated `Capabilities.*`: assistant notice `2026-12-29` is separate from calendar sync `2026-10-27` (dev-board#3088) | yes, only the assistant notice version changes |

Ids, names, team, hosts, colours and the mini program project file: no difference.
