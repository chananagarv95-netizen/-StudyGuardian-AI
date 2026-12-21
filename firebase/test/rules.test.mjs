// Firestore rules check for StudyGuardian AI.
// Walks the real pairing + sync flow the apps perform, then tries the things
// that must stay blocked. Run with the Firestore emulator:
//   npx firebase-tools emulators:exec --only firestore "npm --prefix firebase/test test"
import {test, before, after} from 'node:test';
import {readFileSync} from 'node:fs';
import {
  initializeTestEnvironment, assertSucceeds, assertFails,
} from '@firebase/rules-unit-testing';
import {
  doc, getDoc, setDoc, updateDoc, getDocs, collection, query, where,
  orderBy, limit, writeBatch, arrayUnion, arrayRemove, Timestamp, deleteDoc,
} from 'firebase/firestore';

let env;
const P = 'parentUid', C = 'childUid', X = 'strangerUid';
const FAM = 'fam-1', CODE = 'ABC234', DEV = 'dev-1', DATE = '2026-12-20';

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-studyguardian',
    firestore: {rules: readFileSync(process.env.RULES_FILE ?? new URL('../firestore.rules', import.meta.url), 'utf8')},
  });
  await env.clearFirestore();
});
after(() => env?.cleanup());

const db = (uid) => env.authenticatedContext(uid).firestore();

test('full pairing and sync flow is allowed', async () => {
  const p = db(P), c = db(C);
  await assertSucceeds(setDoc(doc(p, 'users', P), {email: 'p@x', displayName: 'P', role: 'parent', createdAt: Timestamp.now(), fcmTokens: []}));
  await assertSucceeds(updateDoc(doc(p, 'users', P), {fcmTokens: arrayUnion('tok')}));

  const b = writeBatch(p);
  b.set(doc(p, 'families', FAM), {name: 'F', pairingCode: CODE, createdAt: Timestamp.now(), parentIds: [P], childIds: [], primaryParentId: P});
  b.set(doc(p, 'pairing_codes', CODE), {familyId: FAM, createdBy: P});
  await assertSucceeds(b.commit());
  await assertSucceeds(getDocs(query(collection(p, 'families'), where('parentIds', 'array-contains', P), limit(1))));

  await assertSucceeds(setDoc(doc(c, 'users', C), {email: '', displayName: 'Child', role: 'child', createdAt: Timestamp.now(), fcmTokens: []}));
  const code = await assertSucceeds(getDoc(doc(c, 'pairing_codes', CODE)));
  const join = writeBatch(c);
  join.set(doc(c, 'pairing_codes', CODE, 'joins', C), {at: Timestamp.now()});
  join.update(doc(c, 'families', code.data().familyId), {childIds: arrayUnion(C)});
  await assertSucceeds(join.commit());
  await assertSucceeds(getDocs(query(collection(c, 'families'), where('childIds', 'array-contains', C))));

  await assertSucceeds(setDoc(doc(c, 'devices', DEV), {userId: C, familyId: FAM, deviceName: 'Tab', createdAt: Timestamp.now(), isOnline: true, performanceMode: 'balanced', liveModeExpiresAt: null, unpaired: false}));
  await assertSucceeds(updateDoc(doc(c, 'devices', DEV), {isOnline: true, lastSeen: Timestamp.now()}));
  await assertSucceeds(setDoc(doc(c, 'device_status', DEV), {deviceId: DEV, battery: 80}));
  await assertSucceeds(setDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`), {deviceId: DEV, date: DATE, totalScreenTime: 42}));
  await assertSucceeds(setDoc(doc(c, 'study_analytics', `${DEV}_${DATE}`), {deviceId: DEV, date: DATE, studyScore: 50}));
  await assertSucceeds(setDoc(doc(c, 'notifications', 'n1'), {familyId: FAM, type: 'permissionRevoked', deviceId: DEV, title: 't', body: 'b', timestamp: Timestamp.now(), read: false}));
  await assertSucceeds(getDoc(doc(c, 'devices', DEV)));
  await assertSucceeds(getDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`)));

  // Parent side reads, exactly as the parent app queries them.
  await assertSucceeds(getDocs(query(collection(p, 'devices'), where('familyId', '==', FAM))));
  await assertSucceeds(getDoc(doc(p, 'device_status', DEV)));
  await assertSucceeds(getDoc(doc(p, 'daily_usage', `${DEV}_${DATE}`)));
  await assertSucceeds(getDocs(query(collection(p, 'daily_usage'), where('deviceId', '==', DEV), where('date', '>=', '2026-12-01'), where('date', '<=', DATE), orderBy('date'))));
  await assertSucceeds(getDocs(query(collection(p, 'study_analytics'), where('deviceId', '==', DEV), where('date', '>=', '2026-12-01'), where('date', '<=', DATE), orderBy('date'))));
  await assertSucceeds(getDocs(query(collection(p, 'reports'), where('deviceId', '==', DEV), orderBy('generatedAt', 'desc'))));
  await assertSucceeds(getDocs(query(collection(p, 'notifications'), where('familyId', '==', FAM), orderBy('timestamp', 'desc'))));
  await assertSucceeds(updateDoc(doc(p, 'notifications', 'n1'), {read: true}));
  await assertSucceeds(updateDoc(doc(p, 'devices', DEV), {performanceMode: 'live', liveModeExpiresAt: null}));
});

test('blocked: strangers, code listing, hijacking, forged writes', async () => {
  const p = db(P), c = db(C), x = db(X);
  await assertFails(getDocs(collection(x, 'pairing_codes')));
  await assertFails(getDoc(doc(x, 'families', FAM)));
  await assertFails(getDocs(query(collection(x, 'devices'), where('familyId', '==', FAM))));
  await assertFails(getDoc(doc(x, 'daily_usage', `${DEV}_${DATE}`)));
  await assertFails(getDoc(doc(x, 'device_status', DEV)));
  await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), 'pairing_codes', CODE)));
  // A joining device may add only itself, and may not touch other fields.
  await assertFails(updateDoc(doc(x, 'families', FAM), {childIds: arrayUnion(X, 'other')}));
  await assertFails(updateDoc(doc(x, 'families', FAM), {childIds: arrayUnion(X), name: 'pwned'}));
  await assertFails(updateDoc(doc(x, 'families', FAM), {parentIds: arrayUnion(X)}));
  // Only the owning device writes its data; the doc id must match.
  await assertFails(setDoc(doc(p, 'daily_usage', `${DEV}_${DATE}`), {deviceId: DEV, date: DATE}));
  await assertFails(setDoc(doc(c, 'daily_usage', `other_${DATE}`), {deviceId: DEV, date: DATE}));
  await assertFails(setDoc(doc(x, 'devices', 'dev-x'), {userId: X, familyId: FAM, deviceName: 'x', createdAt: Timestamp.now()}));
  await assertFails(updateDoc(doc(c, 'devices', DEV), {familyId: 'other'}));
  await assertFails(updateDoc(doc(p, 'devices', DEV), {userId: P}));
  // Reports come from Cloud Functions only; users cannot forge roles.
  await assertFails(setDoc(doc(p, 'reports', 'r1'), {deviceId: DEV, type: 'daily'}));
  await assertFails(updateDoc(doc(c, 'users', C), {role: 'parent'}));
  await assertFails(setDoc(doc(x, 'users', P), {role: 'parent'}));
  await assertFails(getDoc(doc(c, 'users', P)));
  // A stranger cannot create a pairing code that points at someone's family.
  await assertFails(setDoc(doc(x, 'pairing_codes', 'ZZZ999'), {familyId: FAM}));
  await assertFails(deleteDoc(doc(c, 'notifications', 'n1')));
});

test('review fixes: code proof, siblings, sync mode, alerts, unpair', async () => {
  const p = db(P), c = db(C), s2 = db('siblingUid'), x = db(X);
  // Knowing the family id is not enough: a join without the code marker fails.
  await assertFails(updateDoc(doc(x, 'families', FAM), {childIds: arrayUnion(X)}));
  // A second child joins properly and gets its own device.
  const j = writeBatch(s2);
  j.set(doc(s2, 'pairing_codes', CODE, 'joins', 'siblingUid'), {at: Timestamp.now()});
  j.update(doc(s2, 'families', FAM), {childIds: arrayUnion('siblingUid')});
  await assertSucceeds(j.commit());
  // Siblings cannot see each other's device or data.
  await assertFails(getDoc(doc(s2, 'devices', DEV)));
  await assertFails(getDoc(doc(s2, 'daily_usage', `${DEV}_${DATE}`)));
  await assertFails(getDoc(doc(s2, 'device_status', DEV)));
  await assertFails(getDocs(query(collection(s2, 'devices'), where('familyId', '==', FAM))));
  // The child cannot override the parent's controls or unpair/delete itself.
  await assertFails(updateDoc(doc(c, 'devices', DEV), {performanceMode: 'eco'}));
  await assertFails(updateDoc(doc(c, 'devices', DEV), {liveModeExpiresAt: Timestamp.now()}));
  await assertFails(deleteDoc(doc(c, 'devices', DEV)));
  // Children cannot read alerts, forge other alert types, or clear them.
  await assertFails(getDocs(query(collection(c, 'notifications'), where('familyId', '==', FAM))));
  await assertFails(setDoc(doc(c, 'notifications', 'fake'), {familyId: FAM, type: 'dailyReportReady', deviceId: DEV, title: 't', body: 'b', timestamp: Timestamp.now(), read: false}));
  await assertFails(setDoc(doc(s2, 'notifications', 'fake2'), {familyId: FAM, type: 'permissionRevoked', deviceId: DEV, title: 't', body: 'b', timestamp: Timestamp.now(), read: false}));
  await assertFails(updateDoc(doc(c, 'notifications', 'n1'), {read: true}));
  // Parent unpairs: device kept (history), child removed from the family.
  const u = writeBatch(p);
  u.update(doc(p, 'devices', DEV), {unpaired: true, isOnline: false});
  u.update(doc(p, 'families', FAM), {childIds: arrayRemove(C)});
  await assertSucceeds(u.commit());
  await assertSucceeds(getDoc(doc(p, 'daily_usage', `${DEV}_${DATE}`)));
  await assertSucceeds(getDoc(doc(c, 'devices', DEV)));   // child can see it was unpaired
  await assertFails(setDoc(doc(c, 'daily_usage', `${DEV}_${DATE}`), {deviceId: DEV, date: DATE, totalScreenTime: 1}));
  await assertFails(setDoc(doc(c, 'device_status', DEV), {deviceId: DEV, battery: 1}));
  await assertFails(setDoc(doc(c, 'devices', 'dev-again'), {userId: C, familyId: FAM, deviceName: 'x', createdAt: Timestamp.now()}));
  await assertFails(getDoc(doc(c, 'families', FAM)));
});
