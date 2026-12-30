// Local StoreKit test file for App Review pictures. usage: node gen-storekit.mjs <bundleId> <monthly> <yearly> <lifetime>
import fs from 'node:fs';
const [bundle, mo, yr, life] = process.argv.slice(2);
const prices = JSON.parse(fs.readFileSync(`${process.env.HOME}/Documents/mine/Personal/Apps/_private/miller-suite-prices.json`, 'utf8'));
const safe = bundle.replaceAll('-', '_');
const app = { 'com.blainemiller.Sami': 'Sami', 'com.blainemiller.Luma': 'Luma', 'com.blaineam.Ari': 'Ari' }[bundle];
const loc = (n, d) => [{ description: d, displayName: n, locale: 'en_US' }];
let n = 100; const subs = [];
const sub = (id, name, price, code, group) => ({ adHocOffers: [], codeOffers: [], displayPrice: price, familyShareable: false, groupNumber: group,
  internalID: String(++n), localizations: loc(name, name), productID: id, recurringSubscriptionPeriod: code, referenceName: name, subscriptionGroupID: '21000001', type: 'RecurringSubscription' });
const trial = (s) => { s.introductoryOffer = { internalID: String(++n), paymentMode: 'free', subscriptionPeriod: 'P1W' }; return s; };
for (const tier of ['suite', 'ultimate']) for (const [per, code] of [['monthly', 'P1M'], ['yearly', 'P1Y']]) {
  const s = sub(`${safe}.suite.${tier}.${per}`, `${tier === 'suite' ? 'Miller Suite' : 'Ultimate'} ${per}`, prices[tier][per], code, tier === 'suite' ? 2 : 1);
  subs.push(per === 'yearly' ? trial(s) : s);
}
subs.push(sub(`${bundle}.pro.monthly`, `${app} Pro Monthly`, mo, 'P1M', 3));
subs.push(trial(sub(`${bundle}.pro.yearly`, `${app} Pro Yearly`, yr, 'P1Y', 3)));
const nc = (id, name, price) => ({ displayPrice: price, familyShareable: false, internalID: String(++n), localizations: loc(name, name), productID: id, referenceName: name, type: 'NonConsumable' });
console.log(JSON.stringify({ identifier: 'CAP1', nonRenewingSubscriptions: [],
  products: [nc(`${safe}.suite.ultimate.lifetime`, 'Ultimate Lifetime', prices.lifetime), nc(`${bundle}.lifetime`, `${app} Lifetime`, life)],
  settings: {}, subscriptionGroups: [{ id: '21000001', localizations: [], name: 'Plans', subscriptions: subs }], version: { major: 4, minor: 0 } }, null, 2));
