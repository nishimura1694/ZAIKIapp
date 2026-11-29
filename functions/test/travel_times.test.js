const test = require("node:test");
const assert = require("node:assert/strict");
const {
  cacheKey,
  computeTravelTimes,
  parseDurationSeconds,
  trafficBucket,
  TravelTimeError,
} = require("../travel_times");

// Firestore の必要な部分だけを真似る。
function fakeDb(initial) {
  const store = new Map(Object.entries(initial));
  let txQueue = Promise.resolve();
  const snap = (path) => {
    const value = store.get(path);
    return {
      id: path.split("/").pop(),
      exists: value !== undefined,
      data: () => value,
    };
  };
  const ref = (path) => ({
    path,
    id: path.split("/").pop(),
    get: async () => snap(path),
    set: async (value) => store.set(path, value),
  });
  return {
    store,
    doc: (path) => ref(path),
    collection: (name) => ({ doc: (id) => ref(`${name}/${id}`) }),
    getAll: async (...refs) => refs.map((r) => snap(r.path)),
    // 本物のトランザクションは競合すると再実行される。ここでは1つずつ順に実行する。
    runTransaction: (fn) => {
      const run = txQueue.then(() =>
        fn({
          get: async (r) => snap(r.path),
          set: (r, value, options) =>
            store.set(r.path, options && options.merge
              ? { ...(store.get(r.path) || {}), ...value }
              : value),
        }));
      txQueue = run.catch(() => {});
      return run;
    },
  };
}

function fakeFetch(durationSeconds = 1800) {
  const calls = [];
  const impl = async (url, options) => {
    calls.push(JSON.parse(options.body));
    return {
      ok: true,
      json: async () => ({
        routes: [{ duration: `${durationSeconds}s`, distanceMeters: 15000 }],
      }),
    };
  };
  return { calls, impl };
}

const now = new Date("2026-11-21T03:00:00Z");
const baseDb = () =>
  fakeDb({
    "scheduleSettings/zaiki": { depotAddress: "大阪市倉庫1-1" },
    "venues/hattori": { name: "服部緑地", address: "豊中市服部緑地1-1" },
    "venues/conrad": { name: "コンラッド大阪", address: "大阪市北区中之島3-2-4" },
    "venues/noaddr": { name: "住所なし", address: "" },
    "scheduleExtraStops/stop1": { placeId: "xs_stop1", lat: 34.7, lng: 135.5 },
  });

test("parseDurationSeconds", () => {
  assert.equal(parseDurationSeconds("1234s"), 1234);
  assert.equal(parseDurationSeconds("12.6s"), 13);
  assert.equal(parseDurationSeconds(undefined), null);
});

test("trafficBucket は近い未来の出発だけ日本時間の時単位にまとめる", () => {
  assert.equal(trafficBucket(new Date("2026-11-22T00:20:00+09:00"), now), "2026-11-22T00");
  assert.equal(trafficBucket(new Date("2026-11-20T08:00:00+09:00"), now), null);
  assert.equal(trafficBucket(new Date("2027-03-01T08:00:00+09:00"), now), null);
  assert.equal(trafficBucket(null, now), null);
});

test("住所を Firestore から読み、結果をキャッシュする", async () => {
  const db = baseDb();
  const fetch = fakeFetch(2400);
  const data = {
    legs: [
      { from: "depot", to: "hattori", departAt: "2026-11-22T08:00:00+09:00" },
      { from: "hattori", to: "conrad", departAt: "2026-11-20T09:00:00+09:00" },
      { from: "depot", to: "hattori", departAt: "2026-11-22T08:30:00+09:00" },
    ],
  };
  const { results } = await computeTravelTimes(data, {
    db, apiKey: "k", fetchImpl: fetch.impl, now,
  });

  assert.equal(results.length, 3);
  assert.equal(results[0].durationSeconds, 2400);
  assert.equal(results[0].trafficAware, true);
  assert.equal(results[1].trafficAware, false); // 過去の出発
  // 同じ時間帯の同じ道のりは1回だけ API を呼ぶ。
  assert.equal(fetch.calls.length, 2);
  assert.equal(fetch.calls[0].origin.address, "大阪市倉庫1-1");
  assert.equal(fetch.calls[0].routingPreference, "TRAFFIC_AWARE");
  assert.equal(fetch.calls[1].routingPreference, "TRAFFIC_UNAWARE");
  assert.equal(fetch.calls[1].departureTime, undefined);

  // 2回目はキャッシュから返す。
  const again = fakeFetch(9999);
  const second = await computeTravelTimes(data, {
    db, apiKey: "k", fetchImpl: again.impl, now,
  });
  assert.equal(again.calls.length, 0);
  assert.equal(second.results[0].durationSeconds, 2400);
  assert.ok(db.store.has(`travelTimeCache/${cacheKey("大阪市倉庫1-1", "豊中市服部緑地1-1", "2026-11-22T08")}`));
});

test("住所のない場所は API を呼ばずに知らせる", async () => {
  const fetch = fakeFetch();
  const { results } = await computeTravelTimes(
    { legs: [{ from: "depot", to: "noaddr" }, { from: "nope", to: "hattori" }] },
    { db: baseDb(), apiKey: "k", fetchImpl: fetch.impl, now },
  );
  assert.deepEqual(results[0].missing, ["noaddr"]);
  assert.deepEqual(results[1].missing, ["nope"]);
  assert.equal(fetch.calls.length, 0);
});

test("不正な入力とキー未設定を断る", async () => {
  const deps = { db: baseDb(), apiKey: "k", fetchImpl: fakeFetch().impl, now };
  await assert.rejects(computeTravelTimes({ legs: [] }, deps), TravelTimeError);
  await assert.rejects(
    computeTravelTimes({ legs: [{ from: "../x", to: "depot" }] }, deps),
    TravelTimeError,
  );
  await assert.rejects(
    computeTravelTimes({ legs: Array(41).fill({ from: "depot", to: "hattori" }) }, deps),
    TravelTimeError,
  );
  await assert.rejects(
    computeTravelTimes({ legs: [{ from: "depot", to: "hattori" }] }, { ...deps, apiKey: "" }),
    (e) => e.code === "failed-precondition",
  );
});

test("1日の呼び出し上限を超えたら API を呼ばない", async () => {
  const db = baseDb();
  const fetch = fakeFetch();
  const { results } = await computeTravelTimes(
    {
      legs: [
        { from: "depot", to: "hattori" },
        { from: "depot", to: "conrad" },
        { from: "hattori", to: "conrad" },
      ],
    },
    { db, apiKey: "k", fetchImpl: fetch.impl, now, dailyLimit: 2 },
  );
  assert.equal(fetch.calls.length, 2);
  assert.equal(results.filter((r) => r.error === "daily-limit").length, 1);
  assert.equal(db.store.get("travelTimeUsage/2026-11-21").count, 2);

  // キャッシュ済みの区間は上限に関係なく返す。
  const again = await computeTravelTimes(
    { legs: [{ from: "depot", to: "hattori" }] },
    { db, apiKey: "k", fetchImpl: fakeFetch().impl, now, dailyLimit: 2 },
  );
  assert.equal(again.results[0].error, undefined);
});

test("地図で選んだ立ち寄りは、保存された緯度・経度で計算する", async () => {
  const db = baseDb();
  const fetch = fakeFetch(600);
  const { results } = await computeTravelTimes(
    { legs: [{ from: "depot", to: "xs_stop1" }, { from: "xs_none", to: "depot" }] },
    { db, apiKey: "k", fetchImpl: fetch.impl, now },
  );
  assert.equal(results[0].durationSeconds, 600);
  assert.deepEqual(fetch.calls[0].destination, {
    location: { latLng: { latitude: 34.7, longitude: 135.5 } },
  });
  assert.equal(results[1].error, "no-address");
});
