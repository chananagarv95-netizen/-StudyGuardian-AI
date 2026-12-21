import {initializeApp} from "firebase-admin/app";
import {getFirestore, Timestamp, FieldValue} from "firebase-admin/firestore";
import {getMessaging} from "firebase-admin/messaging";
import {
  onDocumentCreated,
  onDocumentWritten,
} from "firebase-functions/v2/firestore";
import {onSchedule} from "firebase-functions/v2/scheduler";
import {logger} from "firebase-functions";

initializeApp();

const db = getFirestore();

/**
 * Reports are cut on calendar days in this zone. The child app stores
 * `date` keys in the device's local time, so this must match the families'
 * time zone.
 */
export const REPORT_TIMEZONE = "Asia/Kolkata";

/** A study_analytics doc above this distraction score raises an alert. */
const DISTRACTION_THRESHOLD = 70;

/** A device_status battery level below this raises an alert. */
const LOW_BATTERY_THRESHOLD = 15;

// ═════════════════════════════════════════════════════════════════════════════
// Notifications: one in-app document per alert + an FCM push to each parent
// ═════════════════════════════════════════════════════════════════════════════

interface Alert {
  familyId: string;
  /** Must be a NotificationType name from packages/shared. */
  type: string;
  title: string;
  body: string;
  deviceId?: string;
  deviceName?: string;
}

/**
 * Writes the alert to `notifications` (what the parent app lists) and pushes
 * it to every token in the parents' `fcmTokens`. Tokens FCM reports as dead
 * are removed so they are not retried forever.
 */
export async function notifyParents(alert: Alert, id: string): Promise<void> {
  // Firestore triggers are delivered at least once: a deterministic id plus
  // create() makes a retried event a no-op instead of a second alert/push.
  try {
    await db.collection("notifications").doc(id).create({
    familyId: alert.familyId,
    type: alert.type,
    title: alert.title,
    body: alert.body,
    deviceId: alert.deviceId ?? "",
    deviceName: alert.deviceName ?? "",
    timestamp: Timestamp.now(),
    read: false,
    });
  } catch (e) {
    if ((e as {code?: number}).code === 6) return; // ALREADY_EXISTS: retry
    throw e;
  }

  const family = (await db.collection("families").doc(alert.familyId).get()).data();
  const parentIds: string[] = family?.parentIds ?? [];
  for (const parentId of parentIds) {
    const userRef = db.collection("users").doc(parentId);
    const tokens: string[] = (await userRef.get()).data()?.fcmTokens ?? [];
    if (tokens.length === 0) continue;

    const res = await getMessaging().sendEachForMulticast({
      tokens,
      notification: {title: alert.title, body: alert.body},
      data: {type: alert.type, familyId: alert.familyId, deviceId: alert.deviceId ?? ""},
      android: {priority: "high", notification: {channelId: "studyguardian_alerts"}},
    });

    const dead = tokens.filter((_, i) => {
      const code = res.responses[i].error?.code;
      return code === "messaging/registration-token-not-registered" ||
        code === "messaging/invalid-registration-token";
    });
    if (dead.length > 0) {
      await userRef.update({fcmTokens: FieldValue.arrayRemove(...dead)});
    }
    logger.info(`Push to ${parentId}: ${res.successCount} sent, ${res.failureCount} failed`);
  }
}

async function deviceInfo(deviceId: string):
    Promise<{familyId: string; deviceName: string} | null> {
  const d = (await db.collection("devices").doc(deviceId).get()).data();
  if (!d?.familyId || d.unpaired) return null;
  return {familyId: d.familyId, deviceName: d.deviceName ?? "Child device"};
}

// ═════════════════════════════════════════════════════════════════════════════
// 1. A child device was paired
// ═════════════════════════════════════════════════════════════════════════════

export const onNewDeviceRegistered = onDocumentCreated(
  "devices/{deviceId}",
  async (event) => {
    const d = event.data?.data();
    if (!d?.familyId) return;
    const name = [d.manufacturer, d.deviceName].filter(Boolean).join(" ") || "A new device";
    await notifyParents({
      familyId: d.familyId,
      type: "deviceOnline",
      title: "New device paired",
      body: `${name} has joined your family and will start syncing.`,
      deviceId: event.params.deviceId,
      deviceName: d.deviceName,
    }, event.id);
  }
);

// ═════════════════════════════════════════════════════════════════════════════
// 2. Distraction score crossed the threshold (once per crossing, not per sync)
// ═════════════════════════════════════════════════════════════════════════════

export const onHighDistractionAlert = onDocumentWritten(
  "study_analytics/{docId}",
  async (event) => {
    const after = event.data?.after?.data();
    const before = event.data?.before?.data();
    if (!after) return;
    const now = Number(after.distractionScore ?? 0);
    const was = Number(before?.distractionScore ?? 0);
    if (now <= DISTRACTION_THRESHOLD || was > DISTRACTION_THRESHOLD) return;

    const dev = await deviceInfo(after.deviceId);
    if (!dev) return;
    await notifyParents({
      familyId: dev.familyId,
      type: "distractionAlert",
      title: "High distraction today",
      body: `Distraction score on ${dev.deviceName} reached ${now}/100. Consider checking in.`,
      deviceId: after.deviceId,
      deviceName: dev.deviceName,
    }, event.id);
  }
);

// ═════════════════════════════════════════════════════════════════════════════
// 3. Battery fell below the threshold
// ═════════════════════════════════════════════════════════════════════════════

export const onLowBattery = onDocumentWritten(
  "device_status/{deviceId}",
  async (event) => {
    const after = event.data?.after?.data();
    const before = event.data?.before?.data();
    if (!after || after.isCharging) return;
    const now = Number(after.battery ?? 100);
    const was = Number(before?.battery ?? 100);
    if (now >= LOW_BATTERY_THRESHOLD || was < LOW_BATTERY_THRESHOLD) return;

    const dev = await deviceInfo(event.params.deviceId);
    if (!dev) return;
    await notifyParents({
      familyId: dev.familyId,
      type: "batteryLow",
      title: "Battery low",
      body: `${dev.deviceName} is at ${now}% and not charging.`,
      deviceId: event.params.deviceId,
      deviceName: dev.deviceName,
    }, event.id);
  }
);

// ═════════════════════════════════════════════════════════════════════════════
// 4. Scheduled reports, built from the synced study_analytics / daily_usage
// ═════════════════════════════════════════════════════════════════════════════

/** `yyyy-MM-dd` for [d] in REPORT_TIMEZONE. */
export function dateKey(d: Date): string {
  return d.toLocaleDateString("en-CA", {timeZone: REPORT_TIMEZONE});
}

/** Returns the `yyyy-MM-dd` key [days] before [key]. */
export function shiftKey(key: string, days: number): string {
  const d = new Date(`${key}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}

const avg = (xs: number[]) => xs.length ? Math.round(xs.reduce((a, b) => a + b, 0) / xs.length) : 0;
const sum = (xs: number[]) => xs.reduce((a, b) => a + b, 0);

/**
 * Builds and saves a report of [type] for [deviceId] covering the inclusive
 * date range [start]..[end]. Days without synced data are skipped; returns
 * false (and saves nothing) when there is no data at all.
 */
export async function buildReport(
  deviceId: string, familyId: string,
  type: "daily" | "weekly" | "monthly", start: string, end: string
): Promise<boolean> {
  const inRange = (col: string) => db.collection(col)
    .where("deviceId", "==", deviceId)
    .where("date", ">=", start)
    .where("date", "<=", end)
    .get();
  const [analyticsSnap, usageSnap] = await Promise.all([
    inRange("study_analytics"), inRange("daily_usage"),
  ]);
  const days = analyticsSnap.docs.map((d) => d.data());
  if (days.length === 0) return false;

  const appTotals = new Map<string, {appName: string; category: string; minutes: number}>();
  for (const u of usageSnap.docs.map((d) => d.data())) {
    for (const app of (u.apps ?? []) as Array<Record<string, unknown>>) {
      const key = String(app.packageName ?? "");
      const prev = appTotals.get(key) ?? {
        appName: String(app.appName ?? key), category: String(app.category ?? "others"), minutes: 0,
      };
      prev.minutes += Number(app.foregroundTime ?? 0);
      appTotals.set(key, prev);
    }
  }
  const topApps = [...appTotals.entries()]
    .sort((a, b) => b[1].minutes - a[1].minutes)
    .slice(0, 5)
    .map(([packageName, v]) => ({packageName, ...v}));

  const n = (f: string) => days.map((d) => Number(d[f] ?? 0));
  const studyScore = avg(n("studyScore"));
  const totalScreenTime = sum(n("totalScreenTime"));
  const educationTime = sum(n("educationTime"));
  const summary = type === "daily" ?
    String(days[0].aiSummary ?? "") :
    `Across ${days.length} day(s) with data: average study score ${studyScore}/100, ` +
      `${Math.round(educationTime / 60 * 10) / 10}h of study out of ` +
      `${Math.round(totalScreenTime / 60 * 10) / 10}h screen time.`;

  const reportId = `${deviceId}_${type}_${start}`;
  await db.collection("reports").doc(reportId).set({
    deviceId,
    familyId,
    type,
    startDate: Timestamp.fromDate(new Date(`${start}T00:00:00Z`)),
    endDate: Timestamp.fromDate(new Date(`${end}T00:00:00Z`)),
    generatedAt: Timestamp.now(),
    data: {
      daysWithData: days.length,
      studyScore,
      focusScore: avg(n("focusScore")),
      distractionScore: avg(n("distractionScore")),
      productivityPercent: avg(n("productivityPercent")),
      totalScreenTime,
      studyHours: Math.round(educationTime / 60 * 10) / 10,
      entertainmentHours: Math.round(sum(n("entertainmentHours")) * 10) / 10,
      educationTime,
      socialMediaTime: sum(n("socialMediaTime")),
      gameTime: sum(n("gameTime")),
      topApps,
      summary,
    },
  });
  return true;
}

/**
 * Generates yesterday's daily report for every device, plus the weekly
 * report on Mondays and the monthly report on the 1st. [today] is a
 * `yyyy-MM-dd` key in REPORT_TIMEZONE.
 */
export async function generateReportsFor(today: string): Promise<number> {
  const yesterday = shiftKey(today, -1);
  const isMonday = new Date(`${today}T12:00:00Z`).getUTCDay() === 1;
  const isFirst = today.endsWith("-01");
  const monthStart = `${yesterday.slice(0, 8)}01`;

  let made = 0;
  const devices = await db.collection("devices").get();
  const familiesNotified = new Set<string>();
  for (const dev of devices.docs) {
    const {familyId, unpaired} = dev.data();
    if (!familyId || unpaired) continue;
    const ok = await buildReport(dev.id, familyId, "daily", yesterday, yesterday);
    // Refresh the day before too: a device that was offline at midnight
    // syncs the rest of that day later (no new notification for it).
    await buildReport(dev.id, familyId, "daily", shiftKey(yesterday, -1), shiftKey(yesterday, -1));
    if (isMonday) await buildReport(dev.id, familyId, "weekly", shiftKey(today, -7), yesterday);
    if (isFirst) await buildReport(dev.id, familyId, "monthly", monthStart, yesterday);
    if (ok) {
      made++;
      familiesNotified.add(familyId);
    }
  }
  for (const familyId of familiesNotified) {
    await notifyParents({
      familyId,
      type: "dailyReportReady",
      title: "Daily report ready",
      body: `The report for ${yesterday} is ready to view.`,
    }, `report_${familyId}_${yesterday}`);
  }
  logger.info(`Generated ${made} daily report(s) for ${yesterday}`);
  return made;
}

export const generateScheduledReport = onSchedule(
  {schedule: "30 0 * * *", timeZone: REPORT_TIMEZONE},
  async () => {
    await generateReportsFor(dateKey(new Date()));
  }
);
