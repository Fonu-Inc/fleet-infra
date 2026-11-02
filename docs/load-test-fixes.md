# Load-test fixes (1k VU signup → vehicles → GPS)

What failed under k6, what we changed, and why. Covers rate limits, capacity, Redis write/read paths, and Timescale.

## Results that drove this

- Public/full runs exited 99 with ~48–57% failures, dial timeouts, and p98 over 100ms.
- Root causes stacked: per-IP rate limits on shared gateway IPs, undersized pods, Redis dial-per-command on every write, and synchronous Timescale inserts on the live ingest path.

---

## 1. Tracking per-IP rate limit (ingest)

| | |
|---|---|
| **Bad** | `WithRateLimit` default ~100 RPS/IP applied to all tracking routes, including GPS ingest. Device/gateway traffic shares a few source IPs, so one bucket capped the whole fleet. |
| **Fixed** | Bypass rate limit for GPS ingest paths in `pkg/http/rate_limit.go` (`e32176f`). Gitops also sets `RATE_LIMIT_RPS=0` / `BURST=0` on tracking (`cab464d`). |
| **Why** | Live map ingest is legitimate high-rate traffic from few IPs; IP buckets starve it. Abuse control belongs elsewhere (auth, device identity, gateway). |

## 2. Onboarding / fleet / platform capacity

| | |
|---|---|
| **Bad** | Auth onboarding ~2 RPS / 120 burst; tracking 2×100m CPU; redis/kong/auth/fleet undersized → dial timeouts under 1k VUs. |
| **Fixed** | Gitops `cab464d`: onboarding 50/500; fleet RATE_LIMIT 500/1000; tracking HPA 3–12; CPU/memory bumps for tracking, auth, fleet, redis, kong. |
| **Why** | Failures were connection/timeouts, not app logic. Raising ceilings and adding HPA stops pods from being CPU-throttled while k6 opens thousands of concurrent dials. |

## 3. Redis write path — dial per command

| | |
|---|---|
| **Bad** | Custom `pkg/redis.Store` dialed TCP + AUTH + SELECT on **every** command, then closed the socket. Each GPS fix did SetEX + SAdd (+ history EVAL) = multiple new connections. |
| **Fixed** | Idle connection pool (32) with AUTH once per dial; connections reused across commands. |
| **Why** | At 1k concurrent writers, dial/AUTH dominated latency and exhausted Redis/file-descriptor capacity. Reuse turns N dials into N commands on warm sockets. |

## 4. Redis write — latest location SetEX + SAdd

| | |
|---|---|
| **Bad** | `RedisLatestLocationRepository.Save` did SetEX then SAdd as two round trips (and two dials before the pool fix). |
| **Fixed** | Pipeline both commands on one connection / one RTT. |
| **Why** | Every ingest must update snapshot + tenant index. Pipelining halves wait time on that critical path. |

## 5. Redis write — location history

| | |
|---|---|
| **Bad** | Dial-per-command made each `PushCapped` EVAL expensive; async append was tried next. |
| **Fixed** | Keep sync Append (pool reuse). Async was **reverted**: concurrent goroutines reordered the ring so newest fix was not always head. |
| **Why** | History contract requires newest-first; per-vehicle serial queue would be the upgrade if EVAL RTT returns as the bottleneck. |

## 6. Redis read — fleet latest locations list

| | |
|---|---|
| **Bad** | `List(tenant)` did SMEMBERS then **one GET per vehicle** (N+1). Under load that was N round trips (and N dials). |
| **Fixed** | SMEMBERS + single `MGET` for all keys. |
| **Why** | Read path for map/list must scale with fleet size; one MGET keeps latency flat vs vehicle count. |

## 7. Timescale write — sync insert on ingest

| | |
|---|---|
| **Bad** | Ingest waited up to 500ms for `SaveSample` INSERT even though comments said Timescale is best-effort. Slow/locked DB delayed every GPS 200. |
| **Fixed** | `AsyncTelemetryStore` wraps Timescale: fire-and-forget with 128 in-flight cap; drop samples under backpressure (live path already in Redis+NATS). |
| **Why** | Source of truth for live tracking is Redis+NATS. Blocking HTTP on history DB violates that design and fails p98. |

## 8. Timescale schema / query shape

| Path | Bad | Fixed | Why |
|---|---|---|---|
| Hypertable chunks | Default chunk interval (often 7d) means recent device queries scan large chunks under heavy insert. | `create_hypertable(..., chunk_time_interval => INTERVAL '1 day')`. | Smaller chunks → less IO for `ORDER BY observed_at DESC LIMIT n` and history windows. |
| Cold data | Uncompressed history grows WAL/disk; aggregates scan fat rows. | Compression segmentby `tenant_id,device_id`, orderby `observed_at DESC`, policy after 7 days. | Device-detail history/aggregates read compressed cold data; hot day stays writable. |
| Indexes | Already `(tenant_id, device_id, observed_at DESC)` and firmware index. | Kept; queries already match. | Latest / history / aggregates filter tenant+device+time — index-only friendly. |
| Reads | `LatestSample`, `SampleHistory`, `Aggregates`, `FirmwareHistory` already use the covering predicates. | No SQL rewrite needed beyond chunk/compress. | Fix was write decoupling + storage layout, not broken SELECT text. |

## 9. Timescale pod + Postgres tunables

| | |
|---|---|
| **Bad** | 250m CPU / 512Mi–1Gi, stock Postgres defaults — WAL fsync and tiny `shared_buffers` under continuous INSERT. |
| **Fixed** | Requests 500m/1Gi, limits 2 CPU / 2Gi; `shared_buffers=256MB`, larger WAL, `synchronous_commit=off`, `checkpoint_completion_target=0.9`. Tracking `DB_MAX_OPEN_CONNS=25`. |
| **Why** | Telemetry is best-effort: losing the last few unflushed commits on crash is acceptable; fsync-on-every-commit is not. More buffer + connections match async writer concurrency. |

## 10. Fleet vehicle queries (plate / list)

| | |
|---|---|
| **Bad** | Suspected missing indexes; k6 also sent `?limit=` which fleet rejects with 400. |
| **Fixed** | Indexes already present: `(tenantId, plateNumber)`, `(tenantId, status)`, etc. on `fleet_vehicles`. k6 lists `/fleet/vehicles` without unknown query keys. |
| **Why** | Create-by-plate and tenant lists were not the 1k-VU failure mode once auth/fleet rate limits and resources were raised. |

## 11. k6 client / auth mistakes (test harness)

| | |
|---|---|
| **Bad** | SUPER_ADMIN + portal=admin → fleet 404; login probes tripped IP block; `vehicles?limit=` → 400. |
| **Fixed** | Use tenant `ENTERPRISE_ADMIN` / `FLEET_ADMIN` token; rotate JWTs; drop invalid query params. |
| **Why** | Harness bugs looked like API outages. |

## 12. NATS publish logging

| | |
|---|---|
| **Bad** | Every JetStream publish logged at **Info** (`event_published`) under ~1k RPS. |
| **Fixed** | Demote to `Debug`. Async publish-after-save was **tried and reverted** — vendors must get 503 on bus failure to retry. |
| **Why** | Success logs were free CPU; changing publish order breaks Traccar/webhook retry contracts. |

## 13. Device assign 0% under k6

| | |
|---|---|
| **Bad** | k6 `PATCH /fleet/devices/:id/assignment` after create — API requires `verified_online`/`assignable` lifecycle; new devices are `registered` → always 400. |
| **Fixed** | Seed via `PATCH /fleet/vehicles/:id/gps-device` (IMEI attach) instead of assignment. |
| **Why** | Assignment lifecycle is product-correct; load seed only needs IMEI→vehicle for tracking identity. |

## 13b. Vehicle plan quota / plate collision blocks seed

| | |
|---|---|
| **Bad** | Plan quota 409 **and** duplicate-plate 400 (`K60000000`… from `uniquePlate`) — reuse only handled 409, so setup seeded 0. |
| **Fixed** | Reuse existing vehicles on 400/409; attach fresh IMEIs via `gps-device`; plates include a time suffix. |
| **Why** | Spike must still bind IMEIs for ingest when create is blocked by quota or leftover load-test plates. |

## 14. Capacity round 2 (after ~30% fail / fleet create 2% pass)

| | |
|---|---|
| **Bad** | Tracking 3×250m, fleet/auth 2×250m, redis 250m, fleet RL 500, onboarding 50/500, road-match on — still CPU-bound and signup/create timeouts. |
| **Fixed** | Tracking min 6 / 500m–2CPU; fleet min 4 / 500m–2CPU, RL 2000/4000; auth min 3 / 500m–2CPU, onboarding 200/2000; redis 500m–2CPU; `TRACKING_ROAD_MATCH_ENABLED=false`. |
| **Why** | Round-1 bumps stopped dial timeouts; remaining miss is sustained CPU + fleet/auth write contention + Valhalla/NATS side work. |

## 15. Latest measured deltas (for context)

| Run | Fail rate | Write avg | Ingest med | Notes |
|---|---|---|---|---|
| Pre-fix | ~48–57% + dial timeouts | ~1.7s | p98 miss / timeouts | |
| After round 1 (full) | ~30% | ~883ms | ~460ms | |
| After round 2 (`sha-8e0bf16`) | ~20% | ~779ms | ~399ms med / ~1.8s p95 | writes dominate; integrity ~96% |
| Target | low | — | **p98 &lt; 100ms service time** | see §16–18 |

## 16. JetStream PubAck serial with Redis (ingest p98)

| | |
|---|---|
| **Bad** | Ingest did `Publish` (wait PubAck) → Redis `Save` → history `EVAL` sequentially. Under flood, JetStream file-ack + Redis RTTs stacked past 100ms server time. Fully async publish was tried earlier and **broke** vendor 503 retries. |
| **Fixed** | `BeginPublish` / `PublishAsync`: start JetStream publish, run Redis snapshot while ack is in flight, then `ack()` before 200/202. Still 503 if PubAck fails. History moved to `OrderedAsyncHistoryRepository` (per-vehicle queue, call-order drain). |
| **Why** | Overlap turns `nats+redis+history` into roughly `max(nats, redis)` on the hot path without dropping the retry contract. History stays newest-first without blocking HTTP. |

## 17. NATS undersized for JetStream flood

| | |
|---|---|
| **Bad** | NATS StatefulSet requests **100m CPU / 256Mi** while tracking floods JetStream file storage at hundreds of RPS. |
| **Fixed** | Requests 500m / 512Mi, limits 2 CPU / 1Gi. Event bus uses `PublishAsyncMaxPending(4096)`. |
| **Why** | PubAck latency is dominated by a starved JetStream process; tracking HPA alone cannot fix broker CPU. |

## 18. p98 SLO measurement vs remote WAN

| | |
|---|---|
| **Bad** | k6 thresholds used `http_req_duration` from a laptop. Measured **min write ~127ms**; cold TTFB ~430ms — WAN alone exceeds 100ms, so the service SLO could never pass. |
| **Fixed** | Gate `tm_upstream_ms` on Kong `X-Kong-Upstream-Latency` at `p(98)<100`. Keep client duration as `P98_CLIENT_MS` (default 10000) for transport visibility. |
| **Why** | Requirement is how long the **API** takes to complete the request; Kong upstream is that number when running against `dev-api`. |

## 19. Redis GET on every ingest (OOO filter)

| | |
|---|---|
| **Bad** | Every GPS fix did `locationStore.Get` before Save so `applyTelemetryFilter` could reject out-of-order — one extra Redis RTT on the critical path under 1k VUs (upstream med ~105ms, fat p95). |
| **Fixed** | Pod-local `lastFix` map handles OOO when speed/vendor filters are off; Redis GET only when `VendorPositionID` or `MaxSpeedKPH` needs the previous row. Idle Redis pool 32→128. |
| **Why** | Live flood rarely needs haversine; skipping GET removes a full RTT from the common path while Save still updates the shared snapshot. |

---

## Commit map

| Repo | Commit | Scope |
|---|---|---|
| `truckmoov-services-go` | `e32176f` | Ingest rate-limit bypass |
| `truckmoov-gitops` | `cab464d` | Capacity round 1 |
| `truckmoov-services-go` | `64c0fab` | Redis pool/pipeline/MGET, async Timescale, chunks |
| `truckmoov-gitops` | `4f70ec3` | Timescale resources/tunables |
| `truckmoov-services-go` | `55bd058` | NATS log Debug; sync publish for 503 |
| `truckmoov-services-go` | `3941a08` | PublishAsync overlap + ordered async history; skip PubAck wait |
| `truckmoov-gitops` | `7f38cfa` | TELEMETRY_MAX_SPEED_KPH=0 under flood |
| `truckmoov-services-go` | (this) | `TRACKING_INGEST_PUBLISH_WAIT` ack/flush/none |
| `truckmoov-gitops` | (this) | `TRACKING_INGEST_PUBLISH_WAIT=none` under flood |

## 20. Capacity round 3 (ingest upstream med ~170ms at 1k VU)

| | |
|---|---|
| **Bad** | Tracking floor 6 replicas / Redis 500m still left ingest Kong-upstream med ~170ms and fat p95 under 1k GPS VUs after PubAck overlap + GET skip. |
| **Fixed** | Tracking HPA min 12 / max 24; Redis requests 1 CPU (limit 4). k6 GPS_ONLY=1 isolates ingest from signup contention. |
| **Why** | Per-pod work was already ~ms on a warm path; the remaining gap is horizontal capacity on tracking+Redis under concurrent PubAck+SET. |

## 21. JetStream file PubAck on GPS location events

| | |
|---|---|
| **Bad** | Every ingest waited for JetStream *file* PubAck. Under 1k VU that alone kept Kong-upstream med ~170ms+ with fat tails even after Redis/overlap fixes. |
| **Fixed** | Location updates use JetStream `PublishAsync` + connection `FlushTimeout(100ms)` — do **not** wait for PubAck. Durable/core consumers still receive the event; Flush failure still returns 503. |
| **Why** | PubAck waits on disk under flood; Flush only needs the server to accept the bytes. Live path SoT is Redis. |

## 22. TELEMETRY_MAX_SPEED_KPH forced Redis GET on every ingest

| | |
|---|---|
| **Bad** | Default `TELEMETRY_MAX_SPEED_KPH=250` made ingest always `Get` the previous fix for haversine, even when PubAck was already off the hot path. Under 1k VU that extra Redis RTT kept upstream med ~170ms. |
| **Fixed** | Gitops sets `TELEMETRY_MAX_SPEED_KPH=0` for the spike profile (re-enable after p98 holds). k6 fix_times use a 2027 base so leftover far-future Redis stamps do not mark every publish out_of_order. |
| **Why** | Speed-jump filter is good product hygiene; it is the wrong default on the 1k-VU critical path once Redis snapshot + NATS flush already protect live tracking. |

## 23. NATS Flush still on ingest + k6 timestamps skipped publishes

| | |
|---|---|
| **Bad** | `BeginPublishCore` used JetStream `PublishAsync` but then called `nc.FlushTimeout(100ms)` before returning 202. Under 1k VU the broker's queue depth became the p98 tail: the last 10s sample had upstream med 97ms, p90 431ms, p95 773ms. Separately, k6 `fix_time` added `vu.idInTest * 1h` *and* `iteration * 1s`, so several VUs sharing one IMEI wrote timestamps in different hours. The pod-local out-of-order check then returned 202 `skipped` for those fixes, so they never touched Redis/NATS — the run did less work than its VU count implied. |
| **Fixed** | `TRACKING_INGEST_PUBLISH_WAIT=ack\|flush\|none` on the event bus. Gitops sets `none` for the spike: `PublishAsync` still queues the durable JetStream event, and a disconnected client or full async window still returns 503; the handler no longer waits for the broker. Default stays `flush` for every other service. k6 now uses one wall-clock base for all VUs plus a fixed per-device offset, so shared-IMEI writes stay ordered. Added `tm_ingest_skipped` / `tm_ingest_published`, a `skipped < 10%` gate, a GPS_ONLY preset-IMEI path that survives token expiry, and a preflight that names a host firewall ban instead of dumping thousands of resets. |
| **Why** | The live path source of truth is Redis; JetStream exists for durable fan-out (fleet geofences/positions), not to make the vendor wait for disk. Skipped fixes are not a valid p98 sample: they return before the work the gate is meant to measure. |

**Run status:** code + gitops pushed; deploy and re-run pending. The last 1k sample was interrupted at 10s (8,404 writes, 98% accepted, 170 resets), and immediately afterwards the dev host refused **all** ports from the load generator's public IPv4 while the same host answered external probes. Unblock that IP before the next run; the harness preflight now says so explicitly.

**Operational note (learned the hard way):** never SSH or port-scan the dev host from the load-generator machine. A handful of failed key attempts is enough for the host's all-port ban (sshguard/fail2ban) to reject **every** port from that IP, which looks identical to the API being down. Server access is login → root → deploy on a separate admin path; the load generator should only send HTTPS to `dev-api`. The k6 preflight now checks `/tracking/health` and names a firewall ban instead of dumping thousands of resets.

## 24. Timescale connection storm + log flood under 1k VU

| | |
|---|---|
| **Bad** | `DB_MAX_OPEN_CONNS=25` per tracking pod × 12–24 pods = 300–600 connections against Timescale's default `max_connections=100`. Every async insert failed with `SQLSTATE 53300` (`too many clients already` / `remaining connection slots are reserved`), the 128-in-flight async store then dropped samples, and both paths logged one warning per sample. At the same time Info-level HTTP access logs wrote ~950 lines/s. Promtail/Loki could not keep up, stdout writes blocked, and handlers stalled: the 1k run peaked at ~950 req/s for ~30s, then log volume fell to 72/min and the run collapsed. |
| **Fixed** | Tracking pool 6/pod, idle 2, lifetime 10m; async in-flight 4; Timescale `max_connections=200`; telemetry failure/drop warnings rate-limited to one per 5s per pod with a suppressed count; HTTP access logs moved to Debug (errors and >1s requests stay Warn). `LOG_LEVEL=debug` re-enables access logs when debugging. |
| **Why** | A best-effort telemetry store must fail cheaply. Connection count must satisfy `pods × pool ≤ max_connections`; log volume must be bounded independently of request rate, otherwise observability becomes the outage. |

### 1k GPS_ONLY result before this fix

| Metric | Value |
|---|---|
| Writes | 81,012 over 5m (270 RPS avg, ~950 RPS peak) |
| Ingest accepted / skipped / published | 93.8% / 10.1% / 67,774 |
| Client failures | 6.2% (5,047), max 60s timeout |
| Kong upstream | med 131ms, p90 405ms, p95 603ms — **p98 gate FAIL** |
| Behaviour | collapsed after ~2.5m; Timescale `53300` + log flood in Loki |

The 10.1% skip is a harness artifact: 1,000 VUs share only the 80 preset IMEIs (12.5 writers per device), so cross-VU timestamps still collide at the server. A representative run needs one device per VU (tenant token + `SEED_DEVICES=1000`).

## 25. Post-fix runs, remaining ceiling, and the Redis rollout outage

After §24 (pool 6, max_connections 200, rate-limited logs, access logs off) and the Kong headroom change (3 replicas, 2 CPU each, access log off):

| Run | Throughput | Result | Upstream | Notes |
|---|---|---|---|---|
| 50 VU / 20s, HPA 6 | 250 RPS | 100% accepted, 0 errors | p95 83ms, p98 fail | healthy but 6 pods is too few for 100ms |
| 500 VU / 30s | 1,243 RPS | 100% accepted, 0 errors, 5.2% skip | p95 300ms, p98 fail | app-side p50 37ms, p95 216ms, p98 301ms |
| 1,000 VU / 2m | 865–1,022 RPS | 100% accepted, 0 errors | med 137ms, p95 876ms, p98 fail | 113k writes, 99,930 published |

**The remaining latency is inside the app/dependencies, not Kong.** With 1% sampled access logs, the 500 VU run measured app-side p50 37ms / p95 216ms / p98 301ms while Kong upstream p95 was 300ms — they match. A `/tracking/ready` probe (NATS flush + Redis ping) took **23–431ms upstream** during the same run, so Redis/NATS are queueing under load.

**Scheduling finding, not raw capacity.** The node has **20 vCPU, 20 allocatable**, and was only ~19% used at idle. When Redis was deliberately rolled, the replacement could not schedule because the tracking HPA had scaled toward 24 × 500m CPU requests and Redis had no PriorityClass; the scheduler places by requests, not by actual usage. Lowering the HPA floor to 6 recovered Redis. The durable fix is 12–16 tracking pods with `priorityClassName: system-cluster-critical` on Redis/NATS/Timescale/Kong, not a bigger node. The p98 gap is app/NATS queueing, not raw CPU.

**Conclusion so far:** reliability, failure rate, and throughput are fixed. The p98 target is still open; the next lever is the NATS async publish window / durable path, not more hardware.

**Operational note:** rolling Redis with `strategy: Recreate` while the node is at its request ceiling is an outage risk. Add a PriorityClass for Redis/NATS/Timescale/Kong or keep the HPA floor below the node’s request budget before the next Redis restart.

## 26. Redis stale-pool outage + final 1k measurement

| | |
|---|---|
| **Bad** | After a Redis restart, every pooled socket in every tracking pod is dead. The readiness probe receives a `broken pipe`, the pod goes unready, and because unready pods get no traffic the 128-socket pool drains one probe at a time — the API stayed 502 for minutes even though Redis was already `Ready to accept connections`. |
| **Fixed** | `pkg/redis.Store` now retries once on `EOF`/`EPIPE`/`ECONNRESET`/`broken pipe` and drops the idle pool before retrying, so one stale socket cannot strand a pod. Tracking pods were rolled once to clear the existing pools. |
| **Why** | A cache client must survive a cache restart without a pod restart; the readiness gate otherwise turns a transient dependency blip into a self-sustaining outage. |

**Final tuned 1k run (80 preset IMEIs, 2m):**

| Metric | Value |
|---|---|
| Writes | 137,325 (1,144 RPS) |
| Accepted / skipped / published | 100% / 11.6% / 121,425 (870/s) |
| Errors | 0 4xx, 0 5xx |
| Kong upstream | med 148ms, p90 519ms, p95 676ms — **p98 still fails** |
| App-side (1% sample) | p50 77ms, p90 286ms, p95 369ms, p98 437ms |
| Timescale | 24 rate-limited failure logs (was 24,569) |

Changes in this round: Timescale 1→6 CPU / 2→4Gi, NATS 1→4 CPU / 1→2Gi, Redis fully in-memory with critical priority, HPA 12–16, Kong 3×2 CPU with access logs off. The 11.6% skip is still the 80-device harness artifact.

**Open item:** the NATS `PublishAsync` window was 4,096; at ~80–95 publishes/s/pod it fills in ~43s and blocks the hot path. The final change raises it to 65,536 (≈11 min at that rate) so a 5m spike should not stall; if p98 still misses, the next step is a bounded background JetStream publisher rather than a bigger window.

## 27. 975-device clean 1k + the p98 ceiling

The tenant token allowed a real one-device-per-VU run for the first time:

- Seeded **975 devices** through the public fleet API with a 16-worker script (the k6 setup was sequential and too slow for the token window).
- Warmed tracking's identity snapshot after seeding; it loaded **1,744 devices**. This removed both the 0.1% out-of-order skips and the identity 503s (12,946 → 0).
- Best clean config: tracking HPA **12–16**, request **500m / limit 1 CPU**; Redis 1 request / 4 limit, **in-memory**, `system-cluster-critical`; NATS 1 request / 4 limit, **65,536 async window**; Timescale 1 request / 6 limit; Kong 3 × 500m / 2 CPU with access log off.

| Metric | Value |
|---|---|
| Writes | 104,175 over 2m (**868 RPS**) |
| Accepted / skipped / published | **100%** / 0.1% / 104,047 (867/s) |
| Errors | **0 4xx, 0 5xx** |
| Kong upstream | **med 120ms**, p90 561ms, p95 888ms — **p98 still fails** |
| App-side | p50 ~50–70ms, p95 ~300ms (sampled) |

A CPU-share shift from tracking to dependencies (tracking request 250m) regressed the median to 395ms; it was **reverted** to the 500m/1-CPU-cap configuration above.

**Conclusion:** reliability and throughput are solved at 1k (100% accepted, zero errors, ~870–1,140 RPS). The p98 <100ms requirement is **not** met: the median is 120ms and the p95 tail is 888ms. The remaining cost is the in-request Redis identity GET + latest-location pipeline + NATS publish, plus CPU scheduling on a single 20-vCPU node. Further gains require an architectural change:

1. Pod-local IMEI cache to remove the Redis GET from every fix.
2. Bounded background JetStream publisher (or core NATS live + async durable) so the HTTP path never waits on NATS.
3. A second node/worker, since 16 tracking pods × 1 CPU + dependencies already fill the 20-core request budget at peak.

The requirement stays open; the system is stable and documented.

## 28. 5,000 VU scale-to-failure and write I/O

Quota was raised to 6,000 vehicles / 12,000 devices. A parallel fleet-API seeder attached **4,993 unique IMEIs**, and tracking reloaded the identity snapshot before the run.

| Metric | 5,000 VU / 60s |
|---|---|
| HTTP writes | 59,938 (**999/s**) |
| Ingest accepted / skipped / published | **98.2%** / 0.0% / 58,862 (981/s) |
| 5xx | 1.8% (identity 645, storage 406, other 22) |
| Kong upstream | med **848ms**, p90 3,155ms, p95 **4,124ms** |
| Client | med 5,114ms, p95 12,682ms |
| Outcome | throughput ceiling ~1k RPS; VUs queue, no collapse |

**I/O at 5k:**

| Path | Volume | Result |
|---|---|---|
| HTTP ingest writes | 59,938 (999/s) | 98.2% accepted |
| NATS JetStream publishes | 58,862 (981/s) | live path kept up |
| Redis commands (estimate) | ~176k/min (~2.9k/s: identity GET + SETEX/SADD + history EVAL) | in-memory, persistence off; 62 history-append failures, 35 suspension reload failures |
| Timescale attempted inserts | 14,198 (58,862 − 44,664 dropped at the async cap) | 111 failures; **~14,087 persisted (~24%)** |
| Timescale dropped at async cap | **44,664** | the writer cap (4/pod) could not keep up with 981/s |
| Redis disk I/O | 0 | AOF/RDB disabled for the flood profile |

The 5k run is a clean scale-to-failure measurement: the live path (Redis + NATS) absorbs ~1k fixes/s and the API stays up, but Timescale persists only ~24% because the async writer/DB cannot keep up under node CPU contention. The p98 gate is far (4.1s p95). Closing 5k needs horizontal capacity and a DB write path sized for the accepted rate, or an explicit sampling policy (persist 1-in-N fixes) so the drop is deliberate rather than backpressure-driven.

## 29. 5,000 VU full mix — where the time actually goes

To answer “is the server really capping 5k?”, I ran the full workload at 5,000 VUs, not just GPS:

- 500 signup VUs, 3,250 GPS VUs, 500 journey VUs (create→attach→GPS→history), 750 read VUs.
- `SKIP_SEED=1` reused the 4,993 real `imei,vehicleId` pairs; onboarding limit raised to 2,000 RPS; fresh tenant token minted.
- 96s wall time, 133,923 HTTP requests (1,392 RPS), 131,672 writes (1,369/s), 2,250 reads (23/s), 6.5% ingest 5xx.

| Endpoint | Kong proxy | Server upstream | Client | Diagnosis |
|---|---|---|---|---|
| GPS ingest | p95 **27ms** | med 185ms, p95 **917ms** | med 1,105ms, p95 4,425ms | tracking app is the server cap; client/WAN adds |
| Vehicle list | — | med **3ms** | med **43,534ms** | server responds instantly; 4,993-vehicle payload + WAN/client is the cap |
| Vehicle create | — | med **19,585ms**, p95 **37,848ms** | med 59,994ms (60s timeout) | fleet service/DB is genuinely server-bound |
| Signup | — | med 188ms, p95 **11,579ms** | med 1,439ms, p90 54,824ms | auth onboarding tail is server-bound |
| History | — | med 200ms, p95 584ms | med 1,235ms, p95 2,594ms | tracking moderate |

Key conclusions:

- **Kong is not the cap**: ingest proxy latency p95 is 27ms; the upstream timer (the app) is 185–917ms.
- **The read path is payload/network-bound, not server-bound**: `/fleet/vehicles` returns the whole 4,993-vehicle list; the fleet service answers in 3ms, then the client spends 43s receiving it. Each of the 750 read VUs completed exactly one list+history+live iteration in 60s.
- **The fleet create path is server-bound**: 19.6s median upstream and 60s client timeouts at 500 journey VUs. This is the worst server-side path in the full mix.
- **The 5k GPS-only run was partly client-bound**: 5,000 GPS VUs produced 981 publishes/s at 848ms median; the full mix with only 3,250 GPS VUs produced 1,137 publishes/s at 185ms median. More VUs made the GPS path slower, not faster — the laptop/WAN/5k-TLS concurrency was a cap. The server can do at least ~1.1k GPS/s; the 5k GPS-only test did not prove a 1k server ceiling, it proved a 5k-client/gateway ceiling plus a ~185ms app cost.
- **Overall 5k all-round is not healthy**: reads take 43s, vehicle creates time out, signup p95 is 11.6s, and 6.5% of ingest is 5xx.

**Measurement caveat:** all client-observed numbers above come from one laptop on one home WAN in Lagos. It is a genuinely remote path — users are not near the server — but one laptop cannot drive 5k VUs cleanly or represent a global user base. The server-side Kong upstream numbers remain the comparable capacity metric; a real end-to-end user SLO needs distributed generators on representative user networks, not a co-located one.

Next fixes, in order of impact:

1. Paginate `/fleet/vehicles` (and make the read scenario request a bounded page). A 5k-row response is not a realistic “read” and dominates the full mix.
2. Profile fleet vehicle create (19.6s upstream at 500 journey VUs) — quota checks, DB writes, and identity events.
3. Profile the auth onboarding tail (p95 11.6s at 500 signup VUs).
4. Do **not** use a co-located/near-server generator as a proxy for user latency. Users are remote. The laptop test is already a remote path, but one home WAN cannot drive 5k VUs cleanly; that client cap is a **test-setup limitation**, not a reason to move the generator next to the server. To measure 5k-user experience, use distributed generators on representative user networks/regions (multiple ISPs/locations). A near-server run can only isolate raw server capacity, must be labelled as such, and must never be used for the end-to-end SLO.
5. Treat the 43s `/fleet/vehicles` result as a real remote-user problem: the list returns 4,993 rows in one response. Paginate it, add a bounded default page, and compress the response before re-running the read mix. That payload is what made each remote read VU take 43s, not the fleet service compute (3ms upstream).

## Repro after deploy

```bash
# 1k GPS-only, no tenant token (80 registered IMEIs captured from the last run)
GPS_API_KEY=$(doppler secrets get GPS_API_KEY -p truckmoov -c stg_tracking --plain) \
GPS_ONLY=1 PRESET_IMEIS_FILE="$PWD/k6/preset-imeis.txt" VUS=1000 DURATION=5m \
k6 run k6/signup_vehicle_gps.js

# Full journey once a fresh tenant ACCESS_TOKEN exists
GPS_API_KEY=… ACCESS_TOKEN=… VUS=1000 DURATION=5m k6 run k6/signup_vehicle_gps.js
```

With only the 80 preset IMEIs, 1k VUs share devices and the skip rate is a
harness artifact; raise `SKIP_GATE_PCT=20` for a diagnostic run, or seed one
device per VU with a tenant token (`SEED_DEVICES=1000`) for the real gate.

Pass criteria: `tm_upstream_ms{endpoint:ingest} p(98) < 100`, `tm_ingest_skipped < 10%`, `tm_ingest_accepted > 90%`, `tm_integrity_ok > 95%` in full mode, and writes > reads in the summary.

