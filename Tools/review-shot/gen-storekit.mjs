// App Review screenshot rig: writes a local StoreKit test configuration for an app's Miller Suite paywall, incl. the Ultimate Lifetime.
// usage: node gen-storekit.mjs <bundleId> > file.storekit
// Prices are read at run time from the private prices file (MILLER_SUITE_PRICES, never committed); the output is a scratch file.
import fs from 'node:fs';
const [bundle] = process.argv.slice(2);
const file = process.env.MILLER_SUITE_PRICES || `${process.env.HOME}/Documents/mine/Personal/Apps/_private/miller-suite-prices.json`;
const prices = JSON.parse(fs.readFileSync(file, 'utf8'));
const safe = bundle.replaceAll('-', '_');
const loc = (n, d) => [{ description: d, displayName: n, locale: 'en_US' }];
let n = 100; const subs = [];
const sub = (id, name, desc, price, code, group) => ({ adHocOffers: [], codeOffers: [], displayPrice: price, familyShareable: false, groupNumber: group,
  internalID: String(++n), localizations: loc(name, desc), productID: id, recurringSubscriptionPeriod: code, referenceName: name, subscriptionGroupID: '21000001', type: 'RecurringSubscription' });
for (const tier of ['suite', 'ultimate']) for (const [per, code] of [['monthly', 'P1M'], ['yearly', 'P1Y']]) {
  const s = sub(`${safe}.suite.${tier}.${per}`, `${tier === 'suite' ? 'Miller Suite' : 'Miller Ultimate'} ${per === 'monthly' ? 'Monthly' : 'Yearly'}`, 'Every app, one subscription', prices[tier][per], code, tier === 'suite' ? 2 : 1);
  if (per === 'yearly') s.introductoryOffer = { internalID: String(++n), paymentMode: 'free', subscriptionPeriod: 'P1W' };
  subs.push(s);
}
subs.push(sub(`${bundle}.pro.monthly`, 'Pro Monthly', 'This app, one subscription', '4.99', 'P1M', 1));
subs.push(sub(`${bundle}.pro.yearly`, 'Pro Yearly', 'This app, one subscription', '39.99', 'P1Y', 1));
const nc = (id, name, desc, price) => ({ displayPrice: price, familyShareable: false, internalID: String(++n), localizations: loc(name, desc), productID: id, referenceName: name, type: 'NonConsumable' });
console.log(JSON.stringify({ identifier: 'CAP1', nonRenewingSubscriptions: [],
  products: [nc(`${safe}.suite.ultimate.lifetime`, 'Ultimate Lifetime', 'Unlocks every app and game for good', prices.lifetime), nc(`${bundle}.lifetime`, 'Lifetime unlock', 'One-time purchase', '79.99')],
  settings: {}, subscriptionGroups: [{ id: '21000001', localizations: [], name: 'Miller Suite', subscriptions: subs }], version: { major: 4, minor: 0 } }, null, 2));
