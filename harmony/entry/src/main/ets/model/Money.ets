/** Integer cents as money: symbol, two decimals, no grouping (contract/schema/billing.schema.json). */
export function formatMoney(cents: number, currency: string): string {
  const symbol: string = currency === 'USD' ? '$' : '¥'
  return symbol + (cents / 100).toFixed(2)
}

/** One price as shown: `below` means "less than `amount`". */
export interface QuoteAmount {
  amount: string
  below: boolean
}

/**
 * 下载报价的金额：exactCents 与 credits 都是「分」，不是积分（dev-board#2824）。
 * 口径与用例见 contract/schema/billing.schema.json「下载报价」；没有合法价钱 → null。
 */
export function quoteAmount(credits: number | undefined, exactCents: number | undefined, currency: string): QuoteAmount | null {
  const cents: number | undefined = exactCents ?? credits
  if (cents === undefined || !(cents >= 0 && cents <= 1e11)) return null
  const symbol: string = currency === 'USD' ? '$' : '¥'
  if (cents > 0 && cents < 1) return { amount: symbol + '0.01', below: true }
  const tenths: number = Math.round(cents * 10)
  if (cents < 10 && tenths % 10 !== 0) return { amount: symbol + (tenths / 1000).toFixed(3), below: false }
  return { amount: formatMoney(Math.round(cents), currency), below: false }
}
