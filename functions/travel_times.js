// 1日のスケジュール画面から呼ばれ、倉庫・会場どうしの車での移動時間を
// Google Maps の Routes API で求める。
//
// - クライアントからは会場のID（と倉庫を表す "depot"、地図で選んだ立ち寄りを表す
//   "xs_<立ち寄りのID>"）だけを受け取り、住所・位置は Firestore から読む。
//   任意の住所の計算には使えないようにしている。
// - 結果は travelTimeCache に保存し、同じ道のりは API を呼ばずに返す。

const crypto = require("node:crypto");
const logger = require("firebase-functions/logger");

const DEPOT_ID = "depot";
// 地図で選んだ立ち寄り。scheduleExtraStops/<ID> の lat・lng を使う。
const POINT_PREFIX = "xs_";
const EXTRA_STOPS_COLLECTION = "scheduleExtraStops";
const MAX_LEGS = 40;
const SETTINGS_DOC = "scheduleSettings/zaiki";
const CACHE_COLLECTION = "travelTimeCache";
const ROUTES_URL = "https://routes.googleapis.com/directions/v2:computeRoutes";
const PLACE_ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
const USAGE_COLLECTION = "travelTimeUsage";

// Routes API を1日に呼ぶ回数の上限（キャッシュから返す分は数えない）。
// 毎日使い切っても月4,500回ほどで、Google Maps Platform の無料枠に収まる。
const DAILY_API_CALL_LIMIT = 150;

// 渋滞を考えない結果は、道路事情の変化に備えて90日で計算し直す。
const STATIC_CACHE_MAX_AGE_MS = 90 * 24 * 60 * 60 * 1000;
// 渋滞予測は、これより先の出発には使わない（API の上限より短め）。
const TRAFFIC_HORIZON_MS = 30 * 24 * 60 * 60 * 1000;

class TravelTimeError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function parseDepartAt(value) {
  if (typeof value !== "string" || value.length > 40) return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
}

// 渋滞予測を使えるなら、出発時刻を日本時間の1時間単位にまとめたキーを返す。
// 過去や遠い先の出発なら null（渋滞を考えない）。
function trafficBucket(departAt, now) {
  if (!departAt) return null;
  const diff = departAt.getTime() - now.getTime();
  if (diff < 60 * 1000 || diff > TRAFFIC_HORIZON_MS) return null;
  const jst = new Date(departAt.getTime() + 9 * 60 * 60 * 1000);
  return jst.toISOString().slice(0, 13); // 2026-11-22T08
}

function cacheKey(originAddress, destinationAddress, bucket) {
  return crypto
    .createHash("sha256")
    .update(`${originAddress}\n${destinationAddress}\n${bucket || "static"}`)
    .digest("hex");
}

// 位置は "@緯度,経度" の形で持つ（住所と同じくキャッシュのキーにも使う）。
function toWaypoint(address) {
  if (address.startsWith("@")) {
    const [latitude, longitude] = address.slice(1).split(",").map(Number);
    return { location: { latLng: { latitude, longitude } } };
  }
  return { address };
}

function buildRouteRequest(originAddress, destinationAddress, departAt, bucket) {
  const body = {
    origin: toWaypoint(originAddress),
    destination: toWaypoint(destinationAddress),
    travelMode: "DRIVE",
    routingPreference: bucket ? "TRAFFIC_AWARE" : "TRAFFIC_UNAWARE",
    languageCode: "ja-JP",
    regionCode: "JP",
    units: "METRIC",
  };
  if (bucket) body.departureTime = departAt.toISOString();
  return body;
}

// Firestore の Timestamp と Date のどちらでもミリ秒にする。
function toMillis(value) {
  if (value && typeof value.toMillis === "function") return value.toMillis();
  if (value instanceof Date) return value.getTime();
  return 0;
}

function jstDateKey(now) {
  return new Date(now.getTime() + 9 * 60 * 60 * 1000).toISOString().slice(0, 10);
}

// その日の呼び出し回数を1つ増やす。上限に達していたら増やさずに false。
async function reserveApiCall(db, now, limit) {
  const ref = db.collection(USAGE_COLLECTION).doc(jstDateKey(now));
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const count = Number((snap.data() || {}).count || 0);
    if (count >= limit) return false;
    tx.set(ref, { count: count + 1 }, { merge: true });
    return true;
  });
}

function parseDurationSeconds(value) {
  const match = /^(\d+(?:\.\d+)?)s$/.exec(String(value || ""));
  return match ? Math.round(Number(match[1])) : null;
}

function normalizeLegs(rawLegs) {
  if (!Array.isArray(rawLegs) || rawLegs.length === 0) {
    throw new TravelTimeError("invalid-argument", "legs が空です");
  }
  if (rawLegs.length > MAX_LEGS) {
    throw new TravelTimeError(
      "invalid-argument",
      `一度に計算できるのは${MAX_LEGS}区間までです`,
    );
  }
  return rawLegs.map((leg) => {
    const from = leg && leg.from;
    const to = leg && leg.to;
    if (!PLACE_ID_PATTERN.test(from || "") || !PLACE_ID_PATTERN.test(to || "")) {
      throw new TravelTimeError("invalid-argument", "from / to が不正です");
    }
    return { from, to, departAt: parseDepartAt(leg.departAt) };
  });
}

async function loadAddresses(db, placeIds) {
  const addresses = new Map();
  const pointIds = placeIds.filter((id) => id.startsWith(POINT_PREFIX));
  const venueIds = placeIds.filter(
    (id) => id !== DEPOT_ID && !id.startsWith(POINT_PREFIX),
  );
  if (placeIds.includes(DEPOT_ID)) {
    const settings = await db.doc(SETTINGS_DOC).get();
    const address = ((settings.data() || {}).depotAddress || "").toString().trim();
    if (address) addresses.set(DEPOT_ID, address);
  }
  if (venueIds.length > 0) {
    const refs = venueIds.map((id) => db.collection("venues").doc(id));
    const docs = await db.getAll(...refs);
    for (const doc of docs) {
      const address = ((doc.data() || {}).address || "").toString().trim();
      if (address) addresses.set(doc.id, address);
    }
  }
  if (pointIds.length > 0) {
    const refs = pointIds.map((id) =>
      db.collection(EXTRA_STOPS_COLLECTION).doc(id.slice(POINT_PREFIX.length)));
    const docs = await db.getAll(...refs);
    docs.forEach((doc, i) => {
      const { lat, lng } = doc.data() || {};
      if (typeof lat === "number" && typeof lng === "number" &&
          Math.abs(lat) <= 90 && Math.abs(lng) <= 180) {
        addresses.set(pointIds[i], `@${lat.toFixed(6)},${lng.toFixed(6)}`);
      }
    });
  }
  return addresses;
}

async function fetchRoute({ apiKey, fetchImpl, body }) {
  const response = await fetchImpl(ROUTES_URL, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Goog-Api-Key": apiKey,
      "X-Goog-FieldMask": "routes.duration,routes.distanceMeters",
    },
    body: JSON.stringify(body),
  });
  if (!response.ok) {
    const text = await response.text();
    logger.warn("Routes API error", { status: response.status, body: text.slice(0, 500) });
    return { error: response.status === 403 ? "api-denied" : "api-error" };
  }
  const json = await response.json();
  const route = (json.routes || [])[0];
  const durationSeconds = route ? parseDurationSeconds(route.duration) : null;
  if (durationSeconds == null) return { error: "no-route" };
  return { durationSeconds, distanceMeters: route.distanceMeters || 0 };
}

/**
 * @param {{legs: Array<{from: string, to: string, departAt?: string}>}} data
 * @param {{db: FirebaseFirestore.Firestore, apiKey?: string, fetchImpl?: Function, now?: Date}} deps
 */
async function computeTravelTimes(data, deps) {
  const {
    db,
    apiKey,
    fetchImpl = fetch,
    now = new Date(),
    dailyLimit = DAILY_API_CALL_LIMIT,
  } = deps;
  if (!apiKey) {
    throw new TravelTimeError("failed-precondition", "Routes API のキーが設定されていません");
  }
  const legs = normalizeLegs(data && data.legs);
  const placeIds = [...new Set(legs.flatMap((leg) => [leg.from, leg.to]))];
  const addresses = await loadAddresses(db, placeIds);

  const pending = new Map(); // cacheKey -> Promise<result>
  const resolveRoute = (origin, destination, departAt, bucket) => {
    const key = cacheKey(origin, destination, bucket);
    if (!pending.has(key)) {
      pending.set(key, (async () => {
        const cacheRef = db.collection(CACHE_COLLECTION).doc(key);
        const cached = await cacheRef.get();
        if (cached.exists) {
          const c = cached.data();
          const computedAt = toMillis(c.computedAt);
          if (bucket || now.getTime() - computedAt < STATIC_CACHE_MAX_AGE_MS) {
            return { durationSeconds: c.durationSeconds, distanceMeters: c.distanceMeters };
          }
        }
        if (!(await reserveApiCall(db, now, dailyLimit))) {
          logger.warn("Routes API daily limit reached", { dailyLimit });
          return { error: "daily-limit" };
        }
        const body = buildRouteRequest(origin, destination, departAt, bucket);
        const result = await fetchRoute({ apiKey, fetchImpl, body });
        if (!result.error) {
          await cacheRef.set({
            durationSeconds: result.durationSeconds,
            distanceMeters: result.distanceMeters,
            trafficAware: Boolean(bucket),
            computedAt: new Date(now.getTime()),
          });
        }
        return result;
      })());
    }
    return pending.get(key);
  };

  const results = await Promise.all(legs.map(async (leg) => {
    const base = {
      from: leg.from,
      to: leg.to,
      departAt: leg.departAt ? leg.departAt.toISOString() : null,
    };
    const origin = addresses.get(leg.from);
    const destination = addresses.get(leg.to);
    if (!origin || !destination) {
      return {
        ...base,
        error: "no-address",
        missing: [!origin && leg.from, !destination && leg.to].filter(Boolean),
      };
    }
    if (origin === destination) {
      return { ...base, durationSeconds: 0, distanceMeters: 0, trafficAware: false };
    }
    const bucket = trafficBucket(leg.departAt, now);
    const route = await resolveRoute(origin, destination, leg.departAt, bucket);
    return { ...base, ...route, trafficAware: Boolean(bucket) && !route.error };
  }));
  return { results };
}

module.exports = {
  DAILY_API_CALL_LIMIT,
  DEPOT_ID,
  MAX_LEGS,
  TravelTimeError,
  buildRouteRequest,
  cacheKey,
  computeTravelTimes,
  parseDurationSeconds,
  trafficBucket,
};
