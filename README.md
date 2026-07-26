# Retail Tracking MVP

A camera-to-dashboard retail footfall system. The Python process detects and tracks people locally; the Nx/NestJS service validates lightweight JSON updates, persists operational data in PostgreSQL, and broadcasts store-isolated live updates over WebSocket.

```text
Camera -> Python / OpenCV / YOLO / ByteTrack -> REST ingestion API
       -> PostgreSQL -> WebSocket -> React Digital Twin dashboard
```

Video frames never leave the Python process.

## Architecture

- `people_counter.py` performs person tracking and line-crossing detection.
- `vision_publisher.py` publishes snapshots on a background thread with bounded event retries.
- `apps/vision-service` is an isolated Nx application built with NestJS and TypeScript.
- Prisma handles parameterized PostgreSQL access and transactional ingestion.
- Native WebSocket (`ws`) provides store-scoped subscriptions, ping/pong heartbeats, active-track updates, and camera status.
- Active coordinates are memory-only and expire after a configurable TTL.

The repository originally contained only the Python prototype, so there was no existing Nx API, ORM, authentication, or shared library to extend. The new application does not alter unrelated business applications.

## Prerequisites

- Node.js 20 or newer
- Python 3.10 or newer
- PostgreSQL 14 or newer, or Docker Desktop
- A webcam or USB camera for live tracking

## Environment setup

In PowerShell:

```powershell
Copy-Item .env.example .env
```

Change `CAMERA_API_KEY_PEPPER` and `DEMO_CAMERA_API_KEY` in `.env`. The demo camera and Python publisher must use the same demo key. Never commit `.env` or a production key.

Important variables:

| Variable | Purpose |
| --- | --- |
| `DATABASE_URL` | PostgreSQL connection string (the supplied container uses host port `5433`) |
| `PORT` | API port; defaults to `3333` |
| `CORS_ORIGINS` | Comma-separated dashboard origins |
| `CAMERA_API_KEY_PEPPER` | Secret used for HMAC hashing camera keys |
| `CAMERA_OFFLINE_AFTER_SECONDS` | Offline threshold for camera status |
| `TRACK_STATE_TTL_SECONDS` | In-memory coordinate retention |
| `MAX_TRACKS_PER_UPDATE` | Per-request track limit |
| `MAX_EVENTS_PER_UPDATE` | Per-request event limit |
| `INGEST_RATE_LIMIT_PER_MINUTE` | Per-IP/camera ingestion limit |
| `VISION_API_URL` | Base API URL used by Python |
| `CAMERA_API_KEY` | Plain key held only by the camera process |
| `STORE_ID` / `CAMERA_ID` | External store and camera identifiers |
| `PUBLISH_INTERVAL_MS` | Python aggregate publication interval |

## Install

```powershell
npm.cmd install
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
```

## Database setup

Start the supplied PostgreSQL container:

```powershell
docker compose up -d postgres
```

Generate the client, apply migrations, and seed idempotent demo data:

```powershell
npm.cmd run db:generate
npm.cmd run db:migrate
npm.cmd run db:seed
```

The seed creates:

- `store-01` — Demo Retail Store (`Africa/Cairo`)
- `store-01-entry` — Main Entrance Camera

If `DEMO_CAMERA_API_KEY` is absent, the seed prints a one-time generated development key. Only its HMAC hash is stored.

For schema development, use `npm.cmd run db:migrate:dev`.

## Run

Start the API through Nx:

```powershell
npm.cmd run serve
```

Then start the camera process in another terminal after exporting matching publisher values:

```powershell
$env:VISION_API_URL = "http://localhost:3333/api/v1"
$env:CAMERA_API_KEY = "change-me-for-local-development"
$env:STORE_ID = "store-01"
$env:CAMERA_ID = "store-01-entry"
$env:PUBLISH_INTERVAL_MS = "500"
python people_counter.py
```

Press `Q` to quit or `R` to reset the local camera counters. Set the
`CAMERA_INDEX` environment variable if the camera is not device `1`.

### One-command Windows launchers

Start Docker Desktop when needed, PostgreSQL, database setup, and the API:

```powershell
npm.cmd run start:backend
```

Database setup is safe to repeat. To skip it on later launches:

```powershell
.\scripts\start-backend.ps1 -SkipDatabaseSetup
```

In another PowerShell window, start every camera listed in
`scripts/cameras.json`:

```powershell
npm.cmd run start:cameras
```

The launcher opens one interactive window per camera and registers cameras that
do not exist yet. Add an object to `scripts/cameras.json` for each device,
giving each camera a unique `cameraId` and the correct OpenCV device `index`.
The API must already be running, and all locally launched cameras use the
`CAMERA_API_KEY` configured in `.env`.

## REST API

All REST endpoints use the `/api/v1` prefix.

| Method | Endpoint | Purpose |
| --- | --- | --- |
| `GET` | `/health` | API and database status |
| `GET` | `/stores` | Active stores |
| `GET` | `/stores/:storeId` | Store detail |
| `GET` | `/stores/:storeId/occupancy` | Latest store occupancy |
| `GET` | `/stores/:storeId/events` | Paginated crossing history |
| `GET` | `/stores/:storeId/hourly-footfall` | Timezone-aware hourly totals |
| `GET` | `/cameras` | Cameras |
| `GET` | `/cameras/:cameraId` | Camera detail |
| `GET` | `/cameras/:cameraId/latest` | Latest snapshot and live tracks |
| `POST` | `/cameras` | Register a camera and hash its API key |
| `PATCH` | `/cameras/:cameraId` | Configure, disable, or rotate a camera key |
| `POST` | `/tracking/updates` | Authenticated camera ingestion |
| `GET` | `/reports/footfall` | Aggregate report |

Historical endpoints accept `from`, `to`, `cameraId`, `direction`, `page`, and `pageSize` as applicable. Store parameters accept either the UUID or external code.

### Test ingestion from PowerShell

Update the example timestamp so it is not in the future, then run:

```powershell
$headers = @{ "X-Camera-Api-Key" = "change-me-for-local-development" }
Invoke-RestMethod -Method Post `
  -Uri "http://localhost:3333/api/v1/tracking/updates" `
  -Headers $headers `
  -ContentType "application/json" `
  -InFile ".\examples\tracking-update.json"
```

The full payload shape is in `examples/tracking-update.json`. Counters must be non-negative integers; timestamps must be ISO 8601; coordinates and confidence must be between zero and one. Duplicate `eventId` values are ignored transactionally.

### Query persisted data

```powershell
Invoke-RestMethod "http://localhost:3333/api/v1/stores/store-01/occupancy"
Invoke-RestMethod "http://localhost:3333/api/v1/stores/store-01/events?page=1&pageSize=25"
Invoke-RestMethod "http://localhost:3333/api/v1/reports/footfall?storeId=store-01&from=2026-07-22T00:00:00Z&to=2026-07-23T00:00:00Z"
```

You can also inspect PostgreSQL directly:

```powershell
docker compose exec postgres psql -U postgres -d retail_tracking -c 'SELECT * FROM "CameraSnapshot" ORDER BY "receivedAt" DESC LIMIT 5;'
```

## WebSocket protocol

Connect to:

```text
ws://localhost:3333/ws/retail-tracking
```

Subscribe and unsubscribe with validated messages:

```json
{ "type": "subscribe", "storeId": "store-01" }
```

```json
{ "type": "unsubscribe", "storeId": "store-01" }
```

Subscribers receive only matching-store messages:

- `occupancy.updated`
- `tracks.updated`
- `crossing.detected`
- `camera.status`

The server pings clients every 15 seconds and cleans up disconnected clients. Raw images and personally identifiable data are never emitted.

One quick browser-console verification:

```javascript
const socket = new WebSocket('ws://localhost:3333/ws/retail-tracking');
socket.onmessage = ({ data }) => console.log(JSON.parse(data));
socket.onopen = () => socket.send(JSON.stringify({ type: 'subscribe', storeId: 'store-01' }));
```

Run the PowerShell ingestion request after subscribing; occupancy, tracks, and new crossing events should appear immediately. Camera status changes to offline after the configured period without updates.

## Validation

```powershell
npm.cmd run lint
npm.cmd run typecheck
npm.cmd test
npm.cmd run build
npm.cmd run smoke
python -m py_compile people_counter.py vision_publisher.py test_camera.py tracking_test.py
```

Nx also exposes `migration` and `seed` targets on `vision-service`.

## Security notes

- Camera keys are HMAC-SHA256 hashed with a server-side pepper.
- Authentication is generic on failure and does not log secrets or headers.
- Camera identity is bound to the active store/camera record.
- Validation, body-size limits, ingestion rate limits, CORS, and parameterized ORM queries are enabled.
- This standalone repository had no user identity provider to reuse. Read/query and camera-management APIs, and dashboard WebSockets, therefore require deployment-level access control before public exposure.

## Troubleshooting

- **Camera does not open:** close other camera applications, try index `0`, `1`, or `2`, and run `python test_camera.py`.
- **macOS/Linux camera:** remove the Windows-only `cv2.CAP_DSHOW` argument from `VideoCapture`.
- **Camera receives 401:** re-run the seed after aligning `DEMO_CAMERA_API_KEY`, `CAMERA_API_KEY`, and `CAMERA_API_KEY_PEPPER`.
- **Camera receives 400:** verify store/camera IDs, timestamps, non-negative counters, and normalized coordinates.
- **Database health is down:** verify `docker compose ps`, `DATABASE_URL`, and that migrations ran.
- **No live messages:** subscribe to the external store code (`store-01`), then confirm ingestion returns `accepted: true`.
- **Direction is reversed:** camera orientation determines direction; adjust the crossing interpretation or `directionMode` configuration.

## MVP limitations

- Store occupancy follows the latest trusted camera aggregate; deployments with multiple entrances should add a store-level aggregation policy.
- Aggregate-only updates use safe positive counter deltas; unique crossing events remain the reliable historical source.
- Active tracks are process-local and disappear on restart by design.
- No Redis or message broker is used; horizontal scaling requires a shared realtime backplane.
- Dashboard user authentication/authorization is not included because no existing identity system was available to reuse.
