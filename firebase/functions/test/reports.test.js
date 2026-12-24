// Runs the report builder against the Firestore emulator with seeded data.
//   npx firebase-tools emulators:exec --only firestore "npm --prefix firebase/functions test"
const {test} = require("node:test");
const assert = require("node:assert");
process.env.GCLOUD_PROJECT ||= "demo-studyguardian";
const fns = require("../lib/index.js");
const {getFirestore} = require("firebase-admin/firestore");
const db = getFirestore();

test("date helpers", () => {
  assert.strictEqual(fns.shiftKey("2026-03-01", -1), "2026-02-28");
  assert.strictEqual(fns.shiftKey("2026-12-31", 1), "2027-01-01");
  // 18:31 UTC on Dec 31 is already Jan 1 in India; single digits are padded.
  assert.strictEqual(fns.dateKey(new Date("2026-12-31T18:31:00Z")), "2027-01-01");
  assert.strictEqual(fns.dateKey(new Date("2026-03-04T06:00:00Z")), "2026-03-04");
});

test("daily + weekly reports aggregate synced data", async () => {
  await db.doc("families/f1").set({parentIds: ["p1"], childIds: ["c1"]});
  await db.doc("devices/d1").set({familyId: "f1", userId: "c1", deviceName: "Tab"});
  for (const [date, score, edu, total] of [["2026-12-20", 60, 90, 150], ["2026-12-19", 40, 30, 120]]) {
    await db.doc(`study_analytics/d1_${date}`).set({deviceId: "d1", date, studyScore: score,
      focusScore: 50, distractionScore: 20, educationTime: edu, totalScreenTime: total, aiSummary: `s-${date}`});
    await db.doc(`daily_usage/d1_${date}`).set({deviceId: "d1", date, totalScreenTime: total,
      apps: [{packageName: "a.edu", appName: "Edu", category: "education", foregroundTime: edu},
             {packageName: "b.game", appName: "Game", category: "games", foregroundTime: total - edu}]});
  }
  // 2026-12-21 is a Monday: yesterday's daily + last week's weekly.
  const made = await fns.generateReportsFor("2026-12-21");
  assert.strictEqual(made, 1);

  const daily = (await db.doc("reports/d1_daily_2026-12-20").get()).data();
  assert.strictEqual(daily.familyId, "f1");
  assert.strictEqual(daily.data.studyScore, 60);
  assert.strictEqual(daily.data.summary, "s-2026-12-20");
  assert.deepStrictEqual(daily.data.topApps.map((a) => a.packageName), ["a.edu", "b.game"]);

  const weekly = (await db.doc("reports/d1_weekly_2026-12-14").get()).data();
  assert.strictEqual(weekly.data.daysWithData, 2);
  assert.strictEqual(weekly.data.studyScore, 50);
  assert.strictEqual(weekly.data.totalScreenTime, 270);
  assert.deepStrictEqual(weekly.data.topApps.map((a) => [a.packageName, a.minutes]), [["b.game", 150], ["a.edu", 120]]);

  const notes = await db.collection("notifications").where("familyId", "==", "f1").get();
  assert.ok(notes.docs.some((d) => d.data().type === "dailyReportReady"));
});

test("re-running the job does not duplicate alerts; unpaired devices are skipped", async () => {
  await db.doc("devices/d2").set({familyId: "f1", userId: "c2", deviceName: "Old", unpaired: true});
  await db.doc("study_analytics/d2_2026-12-20").set({deviceId: "d2", date: "2026-12-20", studyScore: 9});
  await fns.generateReportsFor("2026-12-21"); // second run for the same day
  const notes = await db.collection("notifications").where("familyId", "==", "f1").get();
  assert.strictEqual(notes.docs.filter((d) => d.data().type === "dailyReportReady").length, 1);
  assert.strictEqual((await db.doc("reports/d2_daily_2026-12-20").get()).exists, false);
});

test("a malformed upload cannot stop other reports; late data refreshes the week", async () => {
  // d3: valid analytics but a malformed usage doc (apps is a map, null entry).
  await db.doc("devices/d3").set({familyId: "f1", userId: "c3", deviceName: "Bad"});
  await db.doc("study_analytics/d3_2026-12-21").set({deviceId: "d3", date: "2026-12-21", studyScore: "NaN-ish"});
  await db.doc("daily_usage/d3_2026-12-21").set({deviceId: "d3", date: "2026-12-21", apps: {x: 1}});
  await db.doc("study_analytics/d1_2026-12-21").set({deviceId: "d1", date: "2026-12-21", studyScore: 70, totalScreenTime: 10});
  await db.doc("daily_usage/d1_2026-12-21").set({deviceId: "d1", date: "2026-12-21", totalScreenTime: 10, apps: [null, {packageName: "a.edu", foregroundTime: 10}]});
  // Tuesday run: Monday's reports are built for both devices.
  await fns.generateReportsFor("2026-12-22");
  assert.strictEqual((await db.doc("reports/d1_daily_2026-12-21").get()).data().data.studyScore, 70);
  assert.strictEqual((await db.doc("reports/d3_daily_2026-12-21").get()).data().data.studyScore, 0);
  // Sunday's data arrives late and changes; the next run fixes the closed week.
  await db.doc("study_analytics/d1_2026-12-20").update({studyScore: 100});
  await fns.generateReportsFor("2026-12-23");
  assert.strictEqual((await db.doc("reports/d1_daily_2026-12-20").get()).data().data.studyScore, 100);
  assert.strictEqual((await db.doc("reports/d1_weekly_2026-12-14").get()).data().data.studyScore, 70);
});

test("summarize matches the shared vectors the parent app is tested on", () => {
  const cases = require("../../../packages/shared/test/fixtures/report_vectors.json");
  for (const c of cases) {
    assert.deepStrictEqual(fns.summarize(c.type, c.days, c.usage), c.expected, c.name);
  }
});

test("alert ids match the child app's", () => {
  assert.strictEqual(fns.alertIds.devicePaired("d1"), "device_d1");
  assert.strictEqual(fns.alertIds.batteryLow("d1", "2026-12-22"), "battery_d1_2026-12-22");
  assert.strictEqual(fns.alertIds.distraction("d1", "2026-12-22"), "distraction_d1_2026-12-22");
});
