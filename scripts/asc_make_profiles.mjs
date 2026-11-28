#!/usr/bin/env node
//
// Regenerates Sami's manually-managed App Store provisioning profiles through
// the App Store Connect API and installs them where xcodebuild -exportArchive
// looks. Profiles embed the App ID's capabilities when they are created, so any
// capability or App Group change (the upload-ledger group, 2.2.0) needs fresh
// ones: a stale profile fails the export with "doesn't support the group … App
// Group". Same pattern as Enter Space's Scripts/asc_make_profiles.mjs.
//
// Requires: ASC_API_KEY_ID, ASC_API_ISSUER_ID, AuthKey_<id>.p8
// Usage: node scripts/asc_make_profiles.mjs

import { homedir } from 'node:os';
import { join } from 'node:path';
import { writeFile, mkdir } from 'node:fs/promises';
import { makeToken, asc } from '../../../_shared/rocket/lib/asc.mjs';

const PROFILES = [
  // [bundle id, profile name, profile type]
  ['com.blainemiller.Sami', 'Sami App Store iOS', 'IOS_APP_STORE'],
  ['com.blainemiller.Sami.ShareExtension', 'Sami Share App Store iOS', 'IOS_APP_STORE'],
  ['com.blainemiller.Sami', 'Sami App Store macOS', 'MAC_APP_STORE'],
];

function env(n) {
  const v = process.env[n];
  if (!v) { console.error(`✗ Missing ${n}`); process.exit(2); }
  return v;
}

async function main() {
  const keyId = env('ASC_API_KEY_ID');
  const issuerId = env('ASC_API_ISSUER_ID');
  const keyPath = process.env.ASC_API_KEY_PATH
    || join(homedir(), '.appstoreconnect', 'private_keys', `AuthKey_${keyId}.p8`);
  const api = asc(await makeToken({ keyPath, keyId, issuerId }));

  const certs = await api.get('/v1/certificates?limit=200');
  const dist = (certs.data || []).filter((c) => c.attributes.certificateType === 'DISTRIBUTION');
  if (!dist.length) { console.error('✗ no Apple Distribution certificate found'); process.exit(1); }

  const dir = join(homedir(), 'Library', 'MobileDevice', 'Provisioning Profiles');
  await mkdir(dir, { recursive: true });

  for (const [bundleId, name, type] of PROFILES) {
    const bundle = await api.get(`/v1/bundleIds?filter[identifier]=${encodeURIComponent(bundleId)}&limit=20`);
    const bundleRes = (bundle.data || []).find((b) => b.attributes.identifier === bundleId);
    if (!bundleRes) { console.error(`✗ bundle id not registered: ${bundleId}`); process.exit(1); }

    const existing = await api.get(`/v1/profiles?filter[name]=${encodeURIComponent(name)}&limit=1`);
    if (existing.data?.length) {
      await api.del(`/v1/profiles/${existing.data[0].id}`).catch(() => {});
      console.log(`• replaced existing "${name}"`);
    }

    const created = await api.post('/v1/profiles', {
      data: {
        type: 'profiles',
        attributes: { name, profileType: type },
        relationships: {
          bundleId: { data: { type: 'bundleIds', id: bundleRes.id } },
          certificates: { data: dist.map((c) => ({ type: 'certificates', id: c.id })) },
        },
      },
    });

    const { uuid, profileContent } = created.data.attributes;
    const ext = type === 'MAC_APP_STORE' ? 'provisionprofile' : 'mobileprovision';
    const dest = join(dir, `${uuid}.${ext}`);
    await writeFile(dest, Buffer.from(profileContent, 'base64'));
    console.log(`✓ installed "${name}" (${type}) → ${dest}`);
  }
}

main().catch((e) => { console.error(`✗ ${e.message}`); process.exit(1); });
