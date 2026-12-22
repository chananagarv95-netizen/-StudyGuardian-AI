import {initializeApp} from "firebase-admin/app";
import {getFirestore, Timestamp, FieldValue} from "firebase-admin/firestore";
import {getMessaging} from "firebase-admin/messaging";
import {
  onDocumentCreated,
  onDocumentWritten,
} from "firebase-functions/v2/firestore";
import {onSchedule} from "firebase-functions/v2/scheduler";
import {setGlobalOptions} from "firebase-functions/v2";
import {logger} from "firebase-functions";

initializeApp();
// Same region as the Firestore database (Mumbai).
setGlobalOptions({region: "asia-south1"});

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
//
// Without Cloud Functions (free plan) the child app writes the same alerts
// itself, with the same ids and wording (packages/shared alert_ids.dart, and
// the notifications rules check them), and the parent app shows them as local
// notifications. Documents written here carry `pushed`, which tells the
// parent app that FCM already delivers them. Same id = never two alerts.
// ═════════════════════════════════════════════════════════════════════════════

/** Alert ids shared with the child app (keep in step with alert_ids.dart). */
export const alertIds = {
  devicePaired: (deviceId: string) => `device_${deviceId}`,
  batteryLow: (deviceId: string, day: string) => `battery_${deviceId}_${day}`,
  distraction: (deviceId: string, day: string) => `distraction_${deviceId}_${day}`,
};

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
  // create() makes a retried event reuse the same alert. The push is tracked
  // separately (`pushed`), so a retry still delivers it if an earlier attempt
  // failed after the alert was saved.
  const ref = db.collection("notifications").doc(id);
  try {
    await ref.create({
      familyId: alert.familyId,
      type: alert.type,
      title: alert.title,
      body: alert.body,
      deviceId: alert.deviceId ?? "",
      deviceName: alert.deviceName ?? "",
      timestamp: Timestamp.now(),
      read: false,
      pushed: false,
    });
  } catch (e) {
    if ((e as {code?: number}).code !== 6) throw e; // 6 = ALREADY_EXISTS
    if ((await ref.get()).data()?.pushed === true) return;
  }

  const family = (await db.collection("families").doc(alert.familyId).get()).data();
  const parentIds = strings(family?.parentIds);
  let allDelivered = true;
  for (const parentId of parentIds) {
    // One parent's failure must not stop the others.
    try {
      await pushToUser(parentId, alert);
    } catch (e) {
      allDelivered = false;
      logger.error(`Push to ${parentId} failed`, e);
    }
  }
  if (allDelivered) await ref.update({pushed: true});
}

/** The string entries of [v], or [] when it is not an array. */
function strings(v: unknown): string[] {
  return Array.isArray(v) ? v.filter((x): x is string => typeof x === "string" && x.length > 0) : [];
}

async function pushToUser(uid: string, alert: Alert): Promise<void> {
  const userRef = db.collection("users").doc(uid);
  const tokens = strings((await userRef.get()).data()?.fcmTokens);
  const dead: string[] = [];
  // FCM accepts at most 500 tokens per multicast.
  for (let i = 0; i < tokens.length; i += 500) {
    const batch = tokens.slice(i, i + 500);
    const res = await getMessaging().sendEachForMulticast({
      tokens: batch,
      notification: {title: alert.title, body: alert.body},
      data: {type: alert.type, familyId: alert.familyId, deviceId: alert.deviceId ?? ""},
      android: {priority: "high", notification: {channelId: "studyguardian_alerts"}},
    });
    res.responses.forEach((r, j) => {
      const code = r.error?.code;
      if (code === "messaging/registration-token-not-registered" ||
          code === "messaging/invalid-registration-token") dead.push(batch[j]);
    });
    logger.info(`Push to ${uid}: ${res.successCount} sent, ${res.failureCount} failed`);
  }
  if (dead.length > 0) {
    await userRef.update({fcmTokens: FieldValue.arrayRemove(...dead)});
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
    await notifyParents({
      familyId: d.familyId,
      type: "deviceOnline",
      title: "New device paired",
      body: `${d.deviceName} has joined your family and will start syncing.`,
      deviceId: event.params.deviceId,
      deviceName: d.deviceName,
    }, alertIds.devicePaired(event.params.deviceId));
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
    if (!after || !isDateKey(after.date)) return;
    // Catch-up uploads of older days must not raise a "today" warning.
    if (after.date < shiftKey(dateKey(new Date()), -1)) return;
    const now = Number(after.distractionScore);
    const was = Number(before?.distractionScore ?? 0);
    if (!Number.isFinite(now)) return;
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
    }, alertIds.distraction(after.deviceId, after.date));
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
    if (!after) return;
    const low = (d: Record<string, unknown> | undefined) => !!d &&
      Number.isFinite(Number(d.battery)) &&
      Number(d.battery) < LOW_BATTERY_THRESHOLD && d.isCharging !== true;
    // Alert when the device becomes "low and unplugged" (e.g. unplugged at
    // 12%), not on every sync while it stays that way.
    if (!low(after) || low(before)) return;
    const now = Number(after.battery);

    const dev = await deviceInfo(event.params.deviceId);
    if (!dev) return;
    await notifyParents({
      familyId: dev.familyId,
      type: "batteryLow",
      title: "Battery low",
      body: `${dev.deviceName} is at ${now}% and not charging.`,
      deviceId: event.params.deviceId,
      deviceName: dev.deviceName,
    }, alertIds.batteryLow(event.params.deviceId, dateKey(new Date())));
  }
);

// ═════════════════════════════════════════════════════════════════════════════
// 4. Scheduled reports, built from the synced study_analytics / daily_usage
// ═════════════════════════════════════════════════════════════════════════════

/** `yyyy-MM-dd` for [d] in REPORT_TIMEZONE. */
export function dateKey(d: Date): string {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: REPORT_TIMEZONE, year: "numeric", month: "2-digit", day: "2-digit",
  }).formatToParts(d);
  const get = (t: string) => parts.find((p) => p.type === t)?.value ?? "";
  return `${get("year")}-${get("month")}-${get("day")}`;
}

export function isDateKey(v: unknown): v is string {
  return typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v);
}

/** Returns the `yyyy-MM-dd` key [days] before [key]. */
export function shiftKey(key: string, days: number): string {
  const d = new Date(`${key}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}

/** A finite number, else 0. */
const num = (v: unknown) => (Number.isFinite(Number(v)) ? Number(v) : 0);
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
  const data = summarize(type,
    analyticsSnap.docs.map((d) => d.data()), usageSnap.docs.map((d) => d.data()));
  if (!data) return false;

  const reportId = `${deviceId}_${type}_${start}`;
  await db.collection("reports").doc(reportId).set({
    deviceId,
    familyId,
    type,
    startDate: Timestamp.fromDate(new Date(`${start}T00:00:00Z`)),
    endDate: Timestamp.fromDate(new Date(`${end}T00:00:00Z`)),
    generatedAt: Timestamp.now(),
    data,
  });
  return true;
}

/**
 * The report `data` for the study_analytics docs [days] (oldest first) and
 * daily_usage docs [usage] of one period, or null when [days] is empty.
 * The parent app builds the same thing on the free plan
 * (packages/shared/lib/utils/report_builder.dart); both are tested against
 * packages/shared/test/fixtures/report_vectors.json.
 */
export function summarize(
  type: "daily" | "weekly" | "monthly",
  days: Array<Record<string, unknown>>,
  usage: Array<Record<string, unknown>>
): Record<string, unknown> | null {
  if (days.length === 0) return null;

  const appTotals = new Map<string, {appName: string; category: string; minutes: number}>();
  for (const u of usage) {
    // Skip malformed uploads instead of failing the whole job.
    if (!Array.isArray(u.apps)) continue;
    for (const app of u.apps as Array<Record<string, unknown> | null>) {
      if (!app || typeof app !== "object") continue;
      const key = String(app.packageName ?? "");
      const prev = appTotals.get(key) ?? {
        appName: String(app.appName ?? key), category: String(app.category ?? "others"), minutes: 0,
      };
      prev.minutes += num(app.foregroundTime);
      appTotals.set(key, prev);
    }
  }
  const topApps = [...appTotals.entries()]
    .sort((a, b) => b[1].minutes - a[1].minutes)
    .slice(0, 5)
    .map(([packageName, v]) => ({packageName, ...v}));

  const n = (f: string) => days.map((d) => num(d[f]));
  const studyScore = avg(n("studyScore"));
  const totalScreenTime = sum(n("totalScreenTime"));
  const educationTime = sum(n("educationTime"));
  const summary = type === "daily" ?
    String(days[0].aiSummary ?? "") :
    `Across ${days.length} day(s) with data: average study score ${studyScore}/100, ` +
      `${Math.round(educationTime / 60 * 10) / 10}h of study out of ` +
      `${Math.round(totalScreenTime / 60 * 10) / 10}h screen time.`;

  return {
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
  };
}

/**
 * Generates yesterday's daily report for every device, plus the weekly
 * report on Mondays and the monthly report on the 1st. [today] is a
 * `yyyy-MM-dd` key in REPORT_TIMEZONE.
 */
export async function generateReportsFor(today: string): Promise<number> {
  const yesterday = shiftKey(today, -1);
  // The child finishes missed days up to a week late, so refresh that whole
  // window, the last closed week and (early in a month) the last month.
  const weekday = (new Date(`${today}T12:00:00Z`).getUTCDay() + 6) % 7; // Mon=0
  const thisMonday = shiftKey(today, -weekday);
  const lastWeek: [string, string] = [shiftKey(thisMonday, -7), shiftKey(thisMonday, -1)];
  const monthStart = `${today.slice(0, 8)}01`;
  const lastMonthEnd = shiftKey(monthStart, -1);
  const lastMonth: [string, string] = [`${lastMonthEnd.slice(0, 8)}01`, lastMonthEnd];
  const earlyInMonth = Number(today.slice(8, 10)) <= 8;

  let made = 0;
  const devices = await db.collection("devices").get();
  const familiesNotified = new Set<string>();
  for (const dev of devices.docs) {
    const {familyId, unpaired} = dev.data();
    if (typeof familyId !== "string" || !familyId || unpaired) continue;
    // One device's bad data must not stop reports for everyone else.
    try {
      const ok = await buildReport(dev.id, familyId, "daily", yesterday, yesterday);
      for (let back = 2; back <= 7; back++) {
        const day = shiftKey(today, -back);
        await buildReport(dev.id, familyId, "daily", day, day);
      }
      await buildReport(dev.id, familyId, "weekly", ...lastWeek);
      if (earlyInMonth) await buildReport(dev.id, familyId, "monthly", ...lastMonth);
      if (ok) {
        made++;
        familiesNotified.add(familyId);
      }
    } catch (e) {
      logger.error(`Reports for device ${dev.id} failed`, e);
    }
  }
  for (const familyId of familiesNotified) {
    try {
      await notifyParents({
        familyId,
        type: "dailyReportReady",
        title: "Daily report ready",
        body: `The report for ${yesterday} is ready to view.`,
      }, `report_${familyId}_${yesterday}`);
    } catch (e) {
      logger.error(`Report alert for family ${familyId} failed`, e);
    }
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
