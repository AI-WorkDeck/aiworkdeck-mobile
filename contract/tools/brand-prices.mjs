// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// contract/tools/brand-prices.mjs — what each phone app sells, from pricing.json of the brand. Absent there = not sold.

/** Product ids of a shop and the highest price of one product. The rule for ids is that of the kit (brand-schema.json). */
const ID = /^[a-z0-9][a-z0-9_.]{0,39}$/
const SHOPS = {
  appstore: { id: ID },
  wxvp: { id: /^[a-z0-9][a-z0-9_]{0,39}$/, max: 10000 }, // WeChat: no dots, 100 yuan at most for one item
  googleplay: { id: ID },
}

/** Our own apps sell all of this. A gap would take a shop away from our users without anyone noticing. */
const OURS = ['cn.pro.products.appstore', 'cn.topUp.amounts', 'cn.topUp.products.appstore', 'cn.topUp.products.wxvp', 'intl.pro', 'intl.topUp.products.googleplay']

export function mobilePrices({ isDefault, pricing, brand }) {
  const get = (path) => (brand.sites[path.split('.')[0]]?.enabled ? path.split('.').reduce((v, key) => v?.[key], pricing) : undefined)
  // The apps read amounts as whole numbers.
  const amount = (value, at) => {
    if (!Number.isInteger(value) || value < 1) throw new Error(`pricing.json ${at} must be a whole number of cents, not ${JSON.stringify(value)}`)
    return value
  }
  if (isDefault) {
    const missing = OURS.filter((path) => !get(path))
    if (missing.length) throw new Error(`pricing.json of the default brand lacks ${missing.join(', ')}`)
  }
  const products = (site, shop) => {
    const { id, max = Infinity } = SHOPS[shop]
    const items = get(`${site}.topUp.products.${shop}`)
    if (items && !Object.keys(items).length) throw new Error(`pricing.json ${site}.topUp.products.${shop} is empty; leave it out`)
    return Object.entries(items ?? {}).map(([productId, amountCents]) => {
      const at = `pricing.json ${site}.topUp.products.${shop}: ${productId}`
      if (!id.test(productId)) throw new Error(`${at} is no product id of this shop (${id.source})`)
      amount(amountCents, `${site}.topUp.products.${shop}: ${productId}`)
      if (amountCents > max) throw new Error(`${at} costs ${amountCents}, this shop takes ${max} at most`)
      return { productId, amountCents }
    }).sort((a, b) => a.amountCents - b.amountCents)
  }
  // features.mobileAssistantUpsell: false hides everything that sells, whatever the prices are.
  const on = brand.features.mobileAssistantUpsell !== false
  const list = (items) => (on ? items : [])
  const subscription = get('cn.pro.products.appstore')
  if (subscription && !SHOPS.appstore.id.test(subscription)) throw new Error(`pricing.json cn.pro.products.appstore: ${subscription} is no product id of this shop`)
  const shop = {
    appstoreSubscriptions: list(subscription ? [{ productId: subscription, amountCents: amount(get('cn.pro.monthly'), 'cn.pro.monthly') }] : []),
    appstore: list(products('cn', 'appstore')),
    wxvp: list(products('cn', 'wxvp')),
    wxpayApp: list((get('cn.topUp.amounts') ?? []).map((cents) => amount(cents, 'cn.topUp.amounts'))),
    googleplay: list(products('intl', 'googleplay')),
  }
  // The mini program sells top-ups only and shows the state of a plan bought elsewhere. HarmonyOS has no shop of its
  // own: it sends people to the mini program, so both show the same.
  const miniprogram = { plan: shop.wxvp.length > 0 && Boolean(get('cn.pro')), topUp: shop.wxvp.length > 0 }
  return {
    products: shop,
    sells: {
      ios: { plan: shop.appstoreSubscriptions.length > 0, topUp: shop.appstore.length > 0 },
      androidCn: { plan: on && Boolean(get('cn.pro')), topUp: shop.wxpayApp.length > 0 }, // the server quotes the plan
      androidIntl: { plan: false, topUp: shop.googleplay.length > 0 },
      miniprogram,
      harmony: miniprogram,
    },
    /** What an account site sells anywhere, also on its website. With the switch off the apps say nothing about it. */
    site: (id) => ({ plan: on && Boolean(get(`${id}.pro`)), topUp: on && Boolean(get(`${id}.topUp`)) }),
    planName: get('cn.pro.name') ?? get('intl.pro.name'),
  }
}
