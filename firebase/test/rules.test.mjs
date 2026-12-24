// Firestore rules check for StudyGuardian AI.
// Walks the real pairing + sync + unpair + re-pair flow the apps perform,
// then tries the things that must stay blocked. Run with the emulator:
//   npx firebase-tools@14 emulators:exec --only firestore "npm --prefix firebase/test test"
// RULES_FILE=<path> runs the same checks against another rules file.
import {test, before, after} from 'node:test';
import {readFileSync} from 'node:fs';
import {
  initializeTestEnvironment, assertSucceeds, assertFails,
} from '@firebase/rules-unit-testing';
import {
  doc, getDoc, setDoc, updateDoc, getDocs, collection, query, where,
  orderBy, limit, writeBatch, arrayUnion, arrayRemove, Timestamp, deleteDoc,
  serverTimestamp,
} from 'firebase/firestore';

let env;
const P = 'parentUid', C = 'childUid', S = 'siblingUid', X = 'strangerUid', P2 = 'secondParentUid';
const FAM = 'fam-1', CODE = 'ABC234', CODE2 = 'NEW567', DEV = 'dev-1', SDEV = 'dev-sib', DATE = '2026-12-20';

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-studyguardian',
    firestore: {rules: readFileSync(process.env.RULES_FILE ?? new URL('../firestore.rules', import.meta.url), 'utf8')},
  });
  await env.clearFirestore();
});
after(() => env?.cleanup());

const db = (uid) => env.authenticatedContext(uid).firestore();

// Exactly what DeviceModel.toFirestore() writes on registration.
const deviceRecord = (uid) => ({
  userId: uid, familyId: FAM, deviceName: 'Tab', model: 'M', manufacturer: 'G',
  androidVersion: '15', serialNumber: 'x', role: 'child', lastSeen: Timestamp.now(),
  isOnline: true, fcmToken: null, createdAt: Timestamp.now(),
  performanceMode: 'balanced', liveModeExpiresAt: null, unpaired: false,
});
const usage = (dev, date = DATE) => ({deviceId: dev, date, totalScreenTime: 42, apps: []});
const analytics = (dev, date = DATE) => ({deviceId: dev, date, studyScore: 50, focusScore: 60, distractionScore: 10});
const permAlert = (dev) => ({
  familyId: FAM, type: 'permissionRevoked', deviceId: dev, deviceName: 'Tab',
  title: 'Usage Access turned off',
  body: 'Tab turned off Usage Access. Monitoring data may be incomplete until it is turned back on.',
  timestamp: serverTimestamp(), read: false,
});

async function join(uid, code) {
  const c = db(uid);
  const codeSnap = await getDoc(doc(c, 'pairing_codes', code));
  const b = writeBatch(c);
  b.set(doc(c, 'pairing_codes', code, 'joins', uid), {joinedAt: serverTimestamp()});
  b.update(doc(c, 'families', codeSnap.data().familyId), {childIds: arrayUnion(uid)});
  return b.commit();
}

test('full flow: create family, pair, sync, parent reads', async () => {
  const p = db(P), c = db(C);
  await assertSucceeds(setDoc(doc(p, 'users', P), {email: 'p@x', displayName: 'P', role: 'parent', createdAt: Timestamp.now(), fcmTokens: []}));
  await assertSucceeds(updateDoc(doc(p, 'users', P), {fcmTokens: arrayUnion('tok')}));

  const b = writeBatch(p);
  b.set(doc(p, 'families', FAM), {name: 'F', pairingCode: CODE, createdAt: Timestamp.now(), parentIds: [P], childIds: [], primaryParentId: P});
  b.set(doc(p, 'pairing_codes', CODE), {familyId: FAM, createdBy: P});
  await assertSucceeds(b.commit());
  await assertSucceeds(getDocs(query(collection(p, 'families'), where('parentIds', 'array-contains', P), limit(1))));

  await assertSucceeds(setDoc(doc(c, 'users', C), {email: '', displayName: 'Child', role: 'child', createdAt: Timestamp.now(), fcmTokens: []}));
  await assertSucceeds(join(C, CODE));
  await assertSucceeds(getDocs(query(collection(c, 'families'), where('childIds', 'array-contains', C))));
  await assertSucceeds(setDoc(doc(c, 'devices', DEV), deviceRecord(C)));
  await assertSucceeds(updateDoc(doc(c, 'devices', DEV), {isOnline: true, lastSeen: serverTimestamp()}));
  await assertSucceeds(updateDoc(doc(c, 'devices', DEV), {lastCollectedDate: DATE}));
  await assertSucceeds(setDoc(doc(c, 'device_status', DEV), {deviceId: DEV, battery: 80}));
  await assertSucceeds(setDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`), usage(DEV)));
  await assertSucceeds(setDoc(doc(c, 'study_analytics', `${DEV}_${DATE}`), analytics(DEV)));
  await assertSucceeds(setDoc(doc(c, 'notifications', `perm_${DEV}_1766000000000`), permAlert(DEV)));
  await assertSucceeds(getDoc(doc(c, 'devices', DEV)));
  await assertSucceeds(getDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`)));

  // Parent side reads, exactly as the parent app queries them.
  await assertSucceeds(getDocs(query(collection(p, 'devices'), where('familyId', '==', FAM))));
  await assertSucceeds(getDoc(doc(p, 'device_status', DEV)));
  await assertSucceeds(getDocs(query(collection(p, 'daily_usage'), where('deviceId', '==', DEV), where('date', '==', DATE), limit(1))));
  // A day with no upload yet is an empty result, not a denial.
  await assertSucceeds(getDocs(query(collection(p, 'study_analytics'), where('deviceId', '==', DEV), where('date', '==', '2026-12-21'), limit(1))));
  await assertSucceeds(getDocs(query(collection(p, 'daily_usage'), where('deviceId', '==', DEV), where('date', '>=', '2026-12-01'), where('date', '<=', DATE), orderBy('date'))));
  await assertSucceeds(getDocs(query(collection(p, 'reports'), where('deviceId', '==', DEV), orderBy('generatedAt', 'desc'))));
  await assertSucceeds(getDocs(query(collection(p, 'notifications'), where('familyId', '==', FAM), orderBy('timestamp', 'desc'))));
  await assertSucceeds(updateDoc(doc(p, 'notifications', `perm_${DEV}_1766000000000`), {read: true}));
  await assertSucceeds(updateDoc(doc(p, 'devices', DEV), {performanceMode: 'live', liveModeExpiresAt: Timestamp.now()}));
});

test('blocked: strangers, code listing, hijacking, forged writes', async () => {
  const p = db(P), c = db(C), x = db(X);
  await assertFails(getDocs(collection(x, 'pairing_codes')));
  await assertFails(getDoc(doc(x, 'families', FAM)));
  await assertFails(getDocs(query(collection(x, 'devices'), where('familyId', '==', FAM))));
  await assertFails(getDoc(doc(x, 'daily_usage', `${DEV}_${DATE}`)));
  await assertFails(getDoc(doc(x, 'device_status', DEV)));
  await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), 'pairing_codes', CODE)));
  // Knowing the family id is not enough; nor adding others or other fields.
  await assertFails(updateDoc(doc(x, 'families', FAM), {childIds: arrayUnion(X)}));
  await assertFails(updateDoc(doc(x, 'families', FAM), {childIds: arrayUnion(X, 'other')}));
  await assertFails(updateDoc(doc(x, 'families', FAM), {parentIds: arrayUnion(X)}));
  // Only the owning, paired device writes its data; ids and shapes checked.
  await assertFails(setDoc(doc(p, 'daily_usage', `${DEV}_${DATE}`), usage(DEV)));
  await assertFails(setDoc(doc(c, 'daily_usage', `other_${DATE}`), usage(DEV)));
  await assertFails(setDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`), {...usage(DEV), apps: {}}));
  await assertFails(setDoc(doc(x, 'devices', 'dev-x'), {...deviceRecord(X)}));
  await assertFails(updateDoc(doc(c, 'devices', DEV), {familyId: 'other'}));
  await assertFails(updateDoc(doc(c, 'devices', DEV), {lastSeen: 'not-a-timestamp'}));
  await assertFails(updateDoc(doc(c, 'devices', DEV), {performanceMode: 'eco'}));
  await assertFails(updateDoc(doc(c, 'devices', DEV), {liveModeExpiresAt: null}));
  await assertFails(updateDoc(doc(p, 'devices', DEV), {userId: P}));
  // Reports come from Cloud Functions only; users cannot forge roles.
  await assertFails(setDoc(doc(p, 'reports', 'r1'), {deviceId: DEV, type: 'daily'}));
  await assertFails(updateDoc(doc(c, 'users', C), {role: 'parent'}));
  await assertFails(setDoc(doc(x, 'users', P), {role: 'parent'}));
  await assertFails(getDoc(doc(c, 'users', P)));
  // Codes: a stranger cannot point one at someone's family.
  await assertFails(setDoc(doc(x, 'pairing_codes', 'ZZZ999'), {familyId: FAM}));
  // Alerts: children cannot read, forge other types/ids/wording, or clear them.
  await assertFails(getDocs(query(collection(c, 'notifications'), where('familyId', '==', FAM))));
  await assertFails(setDoc(doc(c, 'notifications', 'report_fam-1_2026-12-21'), permAlert(DEV)));
  await assertFails(setDoc(doc(c, 'notifications', `perm_${DEV}_2`), {...permAlert(DEV), type: 'dailyReportReady'}));
  await assertFails(setDoc(doc(c, 'notifications', `perm_${DEV}_3`), {...permAlert(DEV), body: 'All good, nothing to see.'}));
  await assertFails(setDoc(doc(c, 'notifications', `perm_${DEV}_4`), {...permAlert(DEV), timestamp: Timestamp.fromMillis(0)}));
  await assertFails(updateDoc(doc(c, 'notifications', `perm_${DEV}_1766000000000`), {read: true}));
  await assertFails(deleteDoc(doc(c, 'notifications', `perm_${DEV}_1766000000000`)));
  // A child may not register with the parent's controls pre-set.
  await assertFails(setDoc(doc(c, 'devices', 'dev-live'), {...deviceRecord(C), performanceMode: 'live'}));
});

test('siblings are isolated; devices are never deleted', async () => {
  const p = db(P), c = db(C), s = db(S);
  await assertSucceeds(join(S, CODE));
  await assertSucceeds(setDoc(doc(s, 'devices', SDEV), deviceRecord(S)));
  await assertFails(getDoc(doc(s, 'devices', DEV)));
  await assertFails(getDoc(doc(s, 'daily_usage', `${DEV}_${DATE}`)));
  await assertFails(getDoc(doc(s, 'device_status', DEV)));
  await assertFails(getDocs(query(collection(s, 'devices'), where('familyId', '==', FAM))));
  await assertFails(setDoc(doc(s, 'notifications', `perm_${DEV}_5`), permAlert(DEV)));
  await assertFails(deleteDoc(doc(p, 'devices', SDEV)));
  await assertFails(deleteDoc(doc(c, 'devices', DEV)));
});

test('free plan: a child raises only real alerts, once, for its own device', async () => {
  const p = db(P), c = db(C), s = db(S), x = db(X);
  const alert = (type, title, body, dev = DEV) => ({
    familyId: FAM, type, deviceId: dev, deviceName: 'Tab', title, body,
    timestamp: serverTimestamp(), read: false,
  });
  const paired = alert('deviceOnline', 'New device paired', 'Tab has joined your family and will start syncing.');
  const battery = (pct) => alert('batteryLow', 'Battery low', `Tab is at ${pct}% and not charging.`);
  const distraction = (score) => alert('distractionAlert', 'High distraction today',
    `Distraction score on Tab reached ${score}/100. Consider checking in.`);
  const D2 = '2026-12-21';

  // New device: once.
  await assertSucceeds(setDoc(doc(c, 'notifications', `device_${DEV}`), paired));
  await assertFails(setDoc(doc(c, 'notifications', `device_${DEV}`), paired));

  // Battery: only while the uploaded status is low and unplugged, with that %.
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_${D2}`), battery(80)));
  await assertSucceeds(setDoc(doc(c, 'device_status', DEV), {deviceId: DEV, battery: 12, isCharging: true}));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_${D2}`), battery(12)));
  await assertSucceeds(setDoc(doc(c, 'device_status', DEV), {deviceId: DEV, battery: 12, isCharging: false}));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_${D2}`), battery(5)));
  await assertSucceeds(setDoc(doc(c, 'notifications', `battery_${DEV}_${D2}`), battery(12)));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_${D2}`), battery(12))); // once a day
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_today`), battery(12)));

  // Distraction: only for a day whose uploaded score is above 70.
  await assertFails(setDoc(doc(c, 'notifications', `distraction_${DEV}_${DATE}`), distraction(10)));
  await assertSucceeds(setDoc(doc(c, 'study_analytics', `${DEV}_${D2}`), {...analytics(DEV, D2), distractionScore: 85}));
  await assertFails(setDoc(doc(c, 'notifications', `distraction_${DEV}_${D2}`), distraction(99)));
  await assertSucceeds(setDoc(doc(c, 'notifications', `distraction_${DEV}_${D2}`), distraction(85)));

  // Forgeries: other wording, extra fields, `pushed`, another family, old time.
  await assertFails(setDoc(doc(c, 'notifications', `device_${DEV}x`), paired));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_2026-12-22`), {...battery(12), title: 'Call me'}));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_2026-12-22`), {...battery(12), pushed: true}));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_2026-12-22`), {...battery(12), familyId: 'fam-other'}));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_2026-12-22`), {...battery(12), timestamp: Timestamp.fromMillis(0)}));
  await assertFails(setDoc(doc(c, 'notifications', `battery_${DEV}_2026-12-22`), {...battery(12), type: 'dailyReportReady'}));

  // Nobody else can raise them: a sibling (other device), a stranger.
  await assertFails(setDoc(doc(s, 'notifications', `battery_${DEV}_2026-12-22`), battery(12)));
  await assertFails(setDoc(doc(s, 'notifications', `device_${DEV}`), paired));
  await assertFails(setDoc(doc(x, 'notifications', `battery_${DEV}_2026-12-22`), battery(12)));
  await assertSucceeds(setDoc(doc(s, 'notifications', `device_${SDEV}`), {...paired, deviceId: SDEV}));

  // What the parent app's background check runs.
  const seen = await assertSucceeds(getDocs(query(collection(p, 'notifications'),
    where('familyId', '==', FAM), where('timestamp', '>', Timestamp.fromMillis(0)), orderBy('timestamp', 'desc'))));
  const ids = seen.docs.map((d) => d.id);
  for (const id of [`device_${DEV}`, `battery_${DEV}_${D2}`, `distraction_${DEV}_${D2}`, `device_${SDEV}`]) {
    if (!ids.includes(id)) throw new Error(`parent cannot see ${id}`);
  }
  await assertFails(getDocs(query(collection(c, 'notifications'), where('familyId', '==', FAM))));
});

test('parent list is fixed; a second parent cannot administer', async () => {
  const x = db(X), p2 = db(P2);
  // An unrelated account cannot attach a family to this parent.
  const b = writeBatch(x);
  b.set(doc(x, 'families', 'fam-x'), {name: 'X', pairingCode: 'XXX222', createdAt: Timestamp.now(), parentIds: [X, P], childIds: [], primaryParentId: X});
  b.set(doc(x, 'pairing_codes', 'XXX222'), {familyId: 'fam-x', createdBy: X});
  await assertFails(b.commit());
  const ok = writeBatch(x);
  ok.set(doc(x, 'families', 'fam-x'), {name: 'X', pairingCode: 'XXX222', createdAt: Timestamp.now(), parentIds: [X], childIds: [], primaryParentId: X});
  ok.set(doc(x, 'pairing_codes', 'XXX222'), {familyId: 'fam-x', createdBy: X});
  await assertSucceeds(ok.commit());
  await assertFails(updateDoc(doc(x, 'families', 'fam-x'), {parentIds: arrayUnion(P)}));
  // A second parent (seeded; there is no invite flow) can read but not administer.
  await env.withSecurityRulesDisabled(async (ctx) => {
    await updateDoc(doc(ctx.firestore(), 'families', FAM), {parentIds: arrayUnion(P2)});
  });
  await assertSucceeds(getDoc(doc(p2, 'device_status', DEV)));
  await assertFails(updateDoc(doc(p2, 'devices', DEV), {performanceMode: 'eco'}));
  await assertFails(updateDoc(doc(p2, 'devices', DEV), {unpaired: true}));
  await assertFails(updateDoc(doc(p2, 'families', FAM), {parentIds: arrayRemove(P)}));
  await assertFails(deleteDoc(doc(p2, 'pairing_codes', CODE)));
});

test('unpair revokes, rotates the code; re-pair needs the new code', async () => {
  const p = db(P), c = db(C);
  // Unpairing without removing the child (or without rotating) is refused.
  await assertFails(updateDoc(doc(p, 'devices', DEV), {unpaired: true}));
  await assertFails(updateDoc(doc(p, 'families', FAM), {childIds: arrayRemove(C)}));
  // The real unpair batch (FirestoreService.unpairDevice).
  const u = writeBatch(p);
  u.update(doc(p, 'devices', DEV), {unpaired: true, isOnline: false});
  u.update(doc(p, 'families', FAM), {childIds: arrayRemove(C), pairingCode: CODE2});
  u.set(doc(p, 'pairing_codes', CODE2), {familyId: FAM, createdBy: P, createdAt: serverTimestamp()});
  u.delete(doc(p, 'pairing_codes', CODE));
  await assertSucceeds(u.commit());
  await assertFails(updateDoc(doc(p, 'devices', DEV), {unpaired: false}));
  // History stays readable to the parent; the removed child loses it.
  await assertSucceeds(getDoc(doc(p, 'daily_usage', `${DEV}_${DATE}`)));
  await assertSucceeds(getDoc(doc(c, 'devices', DEV)));
  await assertFails(getDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`)));
  await assertFails(getDoc(doc(c, 'families', FAM)));
  await assertFails(setDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`), usage(DEV)));
  await assertFails(setDoc(doc(c, 'device_status', DEV), {deviceId: DEV, battery: 1}));
  await assertFails(setDoc(doc(c, 'devices', 'dev-again'), deviceRecord(C)));
  // It cannot sneak back in: not with a bare update, not with the old code.
  await assertFails(updateDoc(doc(c, 'families', FAM), {childIds: arrayUnion(C)}));
  if ((await getDoc(doc(c, 'pairing_codes', CODE))).exists()) throw new Error('old code still resolvable');
  const sneak = writeBatch(c);
  sneak.set(doc(c, 'pairing_codes', CODE, 'joins', C), {joinedAt: serverTimestamp()});
  sneak.update(doc(c, 'families', FAM), {childIds: arrayUnion(C)});
  await assertFails(sneak.commit());
  // A standalone marker under the new code (no membership change) is refused.
  await assertFails(setDoc(doc(c, 'pairing_codes', CODE2, 'joins', C), {joinedAt: serverTimestamp()}));
  // Legitimate re-pair: same child uid, the NEW code, a new device record.
  await assertSucceeds(join(C, CODE2));
  await assertSucceeds(setDoc(doc(c, 'devices', 'dev-2'), deviceRecord(C)));
  await assertSucceeds(setDoc(doc(c, 'daily_usage', `dev-2_${DATE}`), usage('dev-2')));
  // The old device stays retired for the child.
  await assertFails(setDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`), usage(DEV)));
});
