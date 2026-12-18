# Sillage Rails application

Rails 8 application using ERB, Turbo, Stimulus, PostgreSQL, Active Storage, and
Solid Queue.

## Flight Live Activities

Set `APNS_TEAM_ID`, `APNS_KEY_ID` and `APNS_PRIVATE_KEY_BASE64` (single-line base64 of the APNs signing key in .p8 format) for both the app and queue workers. Use a key authorized for `com.exopter.mobile`. Delivery requires both credentials and an explicit `FLIGHT_LIVE_ACTIVITIES_ENABLED=true`. Production enables campaign delivery. Set the switch to false and redeploy to pause it. The iOS app registers ActivityKit tokens separately from Expo push tokens. Verify start, checklist updates and cancellation on a signed device after a new native build.

## Mobile firmware catalog

The authenticated app endpoint `GET /api/app/v1/firmware/latest` looks up `model` and `current` in the private `storage/firmware/<model>/` directory. Supported models are `lite`, `v2-seat`, `v2-central`, `v2-airspeed` and `v2-display`. Each directory holds `<major>.<minor>.<patch>.json` and immutable `<sha256>.bin` files staged with the FDR release signer's `--catalog-dir` option. Install the binary before the manifest and grant the Rails process read access. Sillage returns 204 for an empty or current catalog. For a newer release it issues a model- and digest-bound download URL valid for 15 minutes. The app checks size and digest and the recorder verifies the signature.

## Forge firmware distribution

Forge > Firmware accepts the signed manifest and application binary produced by the FDR release signer. Administrators publish or suspend a version for a V2 module and its PCB revision. Configure the matching Ed25519 **public** key as `storage/firmware/release-public.pem` (OpenSSL SubjectPublicKeyInfo PEM) or `FDR_OTA_PUBLIC_KEY` (base64url of the raw 32-byte key). The Rails process needs write access to the firmware volume. The signing private key stays with the release tooling. After the first Forge publication for a model, its active publication also selects the mobile release.

In a powered maintenance boot, a provisioned board posts its authenticated firmware status to the Sillage heartbeat endpoint. The response offers a signed image over HTTPS. Forge relays the same check-in over an authenticated Web Serial connection when USB is used. The board owns the resume offset and first-boot self-test. Its Device page and History record confirmation or rollback against the ECU identity. Suspending a publication stops new offers and downloads, including outstanding tickets. A device already holding the complete image can finish its installation.

## Setup

### Windows with Docker Compose Watch

Keep this checkout under the Windows `work` directory. Docker Desktop must run
Linux containers; PowerShell 7.2 or newer and Compose with Watch support are
required. Keep sibling `../design-system`, `../flight-data-recorder` and
`../mobile-app` checkouts available for canonical contract checks.

```powershell
.\script\dev.ps1 up
.\script\dev.ps1 status
.\script\dev.ps1 logs
```

Open `http://localhost:3000`. Set `SILLAGE_DEV_PORT` before `up` to use another
port. Source changes sync into the Linux application with normal Rails reloading.
Configuration changes sync and restart Rails; Gemfile and npm manifest changes
rebuild the image. Rerun `up` after changing Docker or Compose configuration.
The launcher keeps Watch running in the background; its logs and process identity
are stored under ignored `tmp/docker-dev/`.

Run source-writing commands through the tools container so their output lands
directly in the Windows checkout and Watch picks it up:

```powershell
.\script\dev.ps1 generate migration AddExampleToFlights example:string
.\script\dev.ps1 rails db:migrate
.\script\dev.ps1 rails db:rollback
.\script\dev.ps1 destroy migration AddExampleToFlights
.\script\dev.ps1 bundle update
.\script\dev.ps1 npm run typecheck
.\script\dev.ps1 test
.\script\dev.ps1 ci
.\script\dev.ps1 down
```

Roll back an applied migration before destroying it. The tools container mounts
the Windows source directly; application execution, Ruby gems, npm dependencies,
logs and caches stay in Linux. Do not generate source with `docker compose exec
app`: Watch synchronizes toward Linux only. `test` and `ci` build a fresh source
snapshot and use disposable containers, separate from the running server's files.
`shell` opens a tools container for interactive commands.

The dedicated PostgreSQL volume holds `sillage_docker_development` and
`sillage_docker_test`. `down` preserves database and upload volumes. This setup
does not import the native development database. Optional `.env.local` runtime
values are loaded, with email, backups and monitoring disabled locally.

### Native setup

```sh
bin/setup
bin/dev
```

`bin/setup` starts the pinned PostgreSQL container from `compose.yml` unless
`POSTGRES_HOST` points to an existing server.

Rails commands load ignored local runtime values from `.env.local`. If
`CESIUM_ION_TOKEN` is not already supplied there or by the shell, local startup
falls back to that browser-safe value from `.env.deploy.local`; other deployment
secrets are not imported into the application process.

Open `http://localhost:3000`.

For acceptance testing on slow host-mounted filesystems, start Rails with
`SILLAGE_FAST_PREVIEW=1 bin/rails server`. This eagerly loads the application and
disables development code/asset reloading and per-request migration scans, and logs
warnings and errors. Run `bin/rails db:prepare` before starting; restart the server
after code or asset changes.
Omit the variable for normal development with automatic reloading.

Folder previews use the pinned local Leaflet distribution at
`/vendor/leaflet/1.9.4/`, with OpenStreetMap tiles and attribution. Preview requests
only read the selected flight's GPS geometry and cache its bounded route; they
never load sensor streams or run phase analysis. The replay page caches derived
telemetry with flight and telemetry versions; authorization is checked on every
request. Conservative SQL bounds avoid loading pressure streams when GPS is
sufficient; ambiguous readings and degraded GPS retain full-resolution pressure
analysis. Chart sampling loads bounded rows while retaining stream endpoints.

GPS quality checks run on the full track before phase detection and display
sampling. Invalid fixes and excessive reported uncertainty are excluded from
derived results. GPS discontinuities remain separate segments in charts, maps,
distance calculations and replay interpolation. Original source files and stored
telemetry rows are not rewritten. Older ExoFDR validity flags are read from the
retained binary source and cached.

To refresh only the derived summary and phase columns of an existing flight:

```sh
bin/rails 'flights:refresh_analysis[40]'
```

This operation leaves raw telemetry unchanged. Production execution requires
explicit approval under the [workspace rules](../../AGENTS.md).

Cesium's pinned npm distribution is served from `/vendor/cesium/<version>/`.
`bin/setup` and the Docker build copy its browser assets and license locally;
run `npm ci && npm run assets:prepare` to refresh them after a dependency update.
The 3D flight trajectory works without an ion token. Terrain, imagery, and
buildings load independently when configured; unavailable map data leaves the
3D viewer usable. A native 2D profile handles engine/WebGL initialization failure.

## Signal ground radio

Open `/signal` in desktop Chrome or Edge. Signal is one screen with three states.

- **Standby.** Choose the link in the top bar (SiK radio, USB-C, Bluetooth or
  Wi-Fi via Sillage) and select **Connect**; the choice is remembered on that
  computer and an authorized radio reopens by itself. The dashboard shows the
  received telemetry without creating a flight, a local capture or a batch. A
  connected USB radio or SiK report alone never marks the aircraft as heard;
  received FDR traffic expires after 1.5 seconds. The line under the command bar
  states why **Start flight** is or is not available. A recorder Hangar does not
  know can be recorded; a notice offers to add it and never blocks the flight.
- **Recording.** **Start flight** records a new flight or a prepared one. The
  link stays open across the change of state: the open port and its cross-tab
  lock are handed to the next screen through a Turbo visit, and a hand-off nobody
  claims within 15 seconds is closed. A full page reload falls back to reopening
  the remembered radio. **End flight** saves and returns to standby the same way.
- **Watch live.** The computer that started a flight is the only one recording
  it (signed `signal_station_flight` cookie). Any other device opening `/signal`
  follows the flight, can end it, and can close it if that computer stops
  answering.

For the SiK radio, choose the Holybro USB radio, not the recorder's USB port.
Web Serial uses 57,600 baud and requires HTTPS or localhost. Both radios must
already share the same SiK configuration. The current
recorder-to-assembly-to-aircraft installation chain determines the displayed
aircraft name and registration.

A computer in standby starts and ends the flights asked from `/remote` as soon
as it hears an aircraft; there is no switch. It checks in every two seconds
(`POST /remote/station`, table `signal_stations`, fresh for 10 seconds) with
what it hears, so the phone states before a flight whether a ground station
will record it. A start request is handed only to a station that hears an
aircraft; without one the flight is timed on the phone and can still be
debriefed. The standby bar shows **Phone remote ready** while the computer
would record.

Saving an unassigned session commits its flight and a Solid Queue job together.
The imports worker materializes retained batches using bounded bulk inserts and
transactional checkpoints. Retries resume after the last committed batch without
duplicating samples. The flight stays in Processing until completion, and recording
reconciliation runs only afterward. Signal history exposes processing state and a
retry action; raw batches and operator events remain available throughout.

The worker supports the FDR radio messages, including truncated MAVLink 2
payloads and HIGHRES_IMU. Sensor values expire independently after 1.5 seconds.
FDR `/55` declares native BNO085 payloads through heartbeat custom mode
`0x46445200`. Signal preserves received samples and derives instrument axes from the assembly
mount profile. Native axes remain the default; each recorded interpretation
retains its profile for historical replay. Mounting interpretation
belongs here; it must not rotate the firmware's authoritative SD/radio samples.
Unmarked legacy radio traffic retains its existing interpretation.
The GPS panel uses the shared Cesium engine for live satellite imagery, terrain,
buildings and a trailing GPS path. Camera tracking can be toggled with **Follow GPS**.
`CESIUM_ION_TOKEN` enables detailed geography; bundled world imagery and the local
grid remain fallbacks when online geography or WebGL is unavailable. The visual
marker is kept above terrain; numeric altitude remains the received AMSL value.
IAS is estimated at standard density from signed pitot pressure smoothed with
a 250 ms time constant, using acquisition timestamps. Display hysteresis returns
to zero at 0.5 Pa and leaves zero above 1 Pa. Gaps, invalid pressure, source changes
and reconnects reset the filter. Instruments and charts share this derived IAS;
the raw pressure strip, synchronized readings, MAVLink capture and authoritative
microSD recording remain unchanged. Run `bin/ci` to validate the parser,
captured-payload regression fixture, workspace, and synchronization lifecycle.
The instrument and telemetry-strip `G load` readouts show the received three-axis
accelerometer magnitude divided by 9.80665 m/s²: about 1 g at rest and 0 g in free
fall, regardless of mounting orientation. This unsigned total load is derived
only for display; stale or invalid acceleration shows no value.

Signal's top-bar module icons display Main (the tunnel prototype's Seat), Central,
AirSpeed and Display independently: source identity, sensor readiness, storage,
recording and status age. `FDR_MODULE_STATUS` (MAVLink 42002) is emitted at 1 Hz
per role by the distributed target. Status expires after three seconds, including
its age before forwarding; heartbeat and another module cannot refresh it.
The executable wire layout is `protocol/fdr.xml` in the FDR repository. Existing
firmware without that message and the unimplemented Display remain Unknown.
The compatible distributed firmware must be installed separately; local parser
and rendering checks do not qualify radio operation on the boards.

## Flight operations

Open `/operations` to prepare, follow and debrief test flights. An operation
(`FlightOperation`) holds its days, crew, approved procedures, preparation
signatures, wing releases and test flights. Every signature is its own row;
taking one back sets `removed_at` and keeps the record.

- **The phone runs the flight.** The mobile app signs the check-list in flight,
  with or without a network. The web never signs a block of a running flight:
  it prepares, follows live, and debriefs.
- **A test flight is a Sillage flight.** Starting one creates an ordinary
  `Flight` in preparation, which waits for its recording once the flight ends.
  A flight that already received data is left alone.
- **Synchronization.** `/api/app/v1/flight-operations` exposes an operation as
  the log document of the mobile app, with a `revision`. A write names the
  revision it was based on; a stale one answers 409 with the current log and the
  phone merges. `FlightOperations::Log` converts between document and records.
- **Procedures.** The check-list, emergency procedures and preparation lists come
  from `../mobile-app/src/flight-tests/content`. After a change there, run
  `ruby script/sync_flight_procedures --write`; CI runs `--check`.

Operations need the admin or operator role, on the web and from the phone.
The team of a campaign is the exception: any account added to it reads that
campaign on the web and in the app, and signs or edits nothing.

## Controller identity maintenance

Firmware `/57` uses `ECU-` plus all 12 hexadecimal MAC digits. Deploy compatible
Sillage code before upgrading controllers. Legacy six-digit identities remain
readable but are never automatic aliases: the old ID can belong to multiple
boards. Register additional boards separately.

For a verified existing board, `bin/rails fdr:correct_identity` requires
`RECORDER_ID`, `HARDWARE_MAC` (colon-separated), `OPERATOR_EMAIL`, `EVIDENCE`
(physical verification reference), and `APPLY=true`. Verify the full MAC and
the inventory/history association first. The task rejects an occupied target,
retains the controller row, authentication key and history, records the old ID,
and invalidates earlier IMU checks. It does not merge colliding histories or
rewrite source recordings. Run a new reference after the firmware update.

## Validation

Run the checks locally before committing or deploying. GitHub Actions is disabled.
Keep the sibling `../flight-data-recorder` and `../design-system` checkouts available, or set
`EXOPTER_FDR_PATH` and `EXOPTER_DESIGN_SYSTEM_PATH` to their local paths.

```sh
bin/ci
```

The suite checks Ruby style, canonical design-system synchronization,
design-system usage, unused CSS selectors, the documentation boundary,
JavaScript workers, dependency security, Rails tests, and seeds.

## Design implementation

The public landing at `http://landing.localhost:3000` loads a separate import map
and a local Three.js scene, with the canonical Exowing model, suited pilot, offline airflow and SVG fallback.
`npm run assets:prepare` installs the pinned renderer and loader dependencies in
`public/vendor/three/`. The Docker frontend stage prepares the same assets.
The scene pauses offscreen, in hidden tabs, or through its pause control; reduced
motion starts with a still frame. Run `node test/javascript/landing_scene_test.mjs`
to verify the vendor module graph, model and animation resource lifecycle.

- Shared design assets: [Exopter/design-system](https://github.com/Exopter/design-system)
- Canonical tokens: `../design-system/tokens/exopter-tokens.css` (or `EXOPTER_DESIGN_SYSTEM_PATH`)
- Rails consumer copy: `app/assets/stylesheets/exopter_design_system.css`

Check or refresh the consumer copy from a sibling checkout. Canonical text is
normalized to LF when read so Windows line endings do not hide real content
differences; binary assets remain byte-for-byte copies:

```sh
ruby script/sync_design_system_tokens --check
ruby script/sync_design_system_tokens --write
```

- Canonical semantic aliases: `app/assets/stylesheets/exopter_semantics.css`.
  The synchronization command also exports all retained shared component styles.
  Product interaction styles use the canonical accent, selection, focus and neutral
  control roles; telemetry, status and chart series retain their signal colours.
- Shared form primitives: `button.css`, `icon_button.css`, `input.css` and `select.css` in `app/assets/stylesheets/`, exported verbatim from the design system. The Flights header uses their public classes.
- Every stylesheet is exported from the shared `templates/rails/stylesheets.json` manifest. Sillage has no independently authored stylesheet. Shared Rails templates retain screen composition and compatibility hooks; shared primitives own buttons and form controls. Edit the design-system source and synchronize exports; local validation rejects drift and unregistered stylesheets.

Design decisions and governance live in the
[Exopter Design System in Notion](https://app.notion.com/p/3abe497e504f81c8a557e1f1a26e09ae).

## Flight Club onboarding

A user with a `membership_tier` (`pioneer`, `explorer`, `pathfinder`,
`trailblazer` or `core_team`) is a Flight Club member. Core invites members with a first name,
a last name and a tier; the permanent member number comes from the
`flight_club_member` identifier sequence. Accounts without a tier keep the
standard invitation and never see Flight Club.

Flight Club members with the `user` role can read Flights and manage their
profile and membership card. Signal navigation, direct pages, live subscriptions,
radio history and raw Signal captures are unavailable. Administrators retain
operational access regardless of membership tier; non-member read-only accounts
retain their existing Signal access.

1. `UserMailer#invitation` sends the member invitation (HTML and text) with the
   rank card render, the member identity and the expiry date of the 14 day token.
2. `invitations#edit` presents the invitation on the dark Flight Club layout and
   sets the password.
3. `GET /flight-club/welcome` plays the card reveal. Until the member confirms it
   (`PATCH /flight-club/welcome`), every HTML page redirects there
   (`MembershipWelcome`), after two-factor verification when it applies.
4. The confirmation sends `UserMailer#membership_confirmation` once and opens
   Sillage. `GET /profile` keeps the card with the member profile; the confirmation
   email links directly to that section. `GET /flight-club` remains available.

All accounts can edit their own name and profile photo at `/profile`. Photos use
Active Storage, accept JPEG, PNG and WebP up to 5 MB, and are served through
authenticated attachment URLs. The profile form frames the chosen photo in the
avatar circle (`avatar_crop`) and uploads that square as a JPEG of at most
512 px; avatars always render round. Multipart uploads are inspected by content; signed
blob IDs are rejected. Initials remain the fallback. The shared avatar overlays
the member insignia in the account menu, profile and flight comments. Insignia SVGs
are generated from the card ranks by the design system
(`node scripts/export-flight-club-insignia.mjs`) and synchronized with
`script/sync_landing_assets`.

`app/javascript/lib/membership_card.js` is a byte-for-byte copy of
`ui_kits/flightclub/membership-card.js` from the design system; change it there
first. Mail views carry inline rules because mail clients ignore stylesheets;
their images (`app/assets/images/flight_club/`) are renders of the same card and
are served from `config.action_mailer.asset_host`. Preview both messages at
`/rails/mailers/user_mailer` (`?tier=explorer` selects another rank).

## Configuration

Use `.env.deploy.local.example` as the repository-safe reference for deployment
variables. Keep real secrets out of Git.

Kamal is configured in `config/deploy.yml`. Copy
`.env.deploy.local.example` to `.env.deploy.local`, then use `bin/kamal` for
deployment commands from the application root.

Production backup, monitoring, restore, and recovery procedures are in
[`RUNBOOK_OPERATIONS.md`](RUNBOOK_OPERATIONS.md).

Imported flights with a valid GPS landing point are reverse geocoded through a
configurable Nominatim-compatible endpoints. A named aerodrome within 3 km is
preferred before falling back to the address at the landing point.
`NOMINATIM_URL`, `NOMINATIM_SEARCH_URL`, `NOMINATIM_USER_AGENT`, and
`NOMINATIM_LANGUAGE` override the safe defaults. The dedicated geocoding worker
is single-threaded and results are cached before being persisted on the flight.

## Planned flight weather

Dated campaign flights still on the ground show the surface forecast at their
local time, or from 07:00 to 19:00 when they have none. The campaign form
suggests towns and airfields from Photon (OpenStreetMap data) and stores the
coordinates of the one picked. A location typed without picking is searched by
name through the Nominatim endpoint above. Campaigns created before the link are
matched once by a migration when a single place fits their location; `bin/rails weather:link_places` retries the rest. `WeatherForecastJob` then reads MET Norway Locationforecast (CC BY 4.0, credited on screen, no key)
and the altitude of the 0 °C isotherm from the NOAA GFS model (public domain, every
three hours, through the Unidata THREDDS server, no key). Without it the rest of the
forecast is still shown. Pages
only read `Rails.cache`. `CampaignForecastsJob` runs every five minutes and asks
again for any forecast older than 30 minutes, with no page open; an open campaign
page updates in place. Forecasts reach nine days ahead and exclude gusts and
winds aloft.

## Flight notifications

`CampaignNoticesJob` runs every minute, day and night. `FlightOperations::Notices`
reads the state of each open campaign and lists what each person should hear now;
`flight_notifications` keeps one row per person and key, so nothing is sent twice.
`PushNotificationJob` checks that the notice still holds, then sends it through the
Expo push service to the phones registered with `PUT /api/app/v1/push-device`.
Nothing is sent from the first boarding signature to the last Taxi one, or for six
hours after the last signature when the Taxi list stays open. Sillage only knows the
signatures it received: a phone without network delays both ends of that silence.
Notices are not a safety system and never say that a flight may go.

Delivery needs an APNs key and FCM V1 credentials in the Expo project.
`EXPO_ACCESS_TOKEN` is only needed if enhanced push security is enabled there.


## Tunnel media synchronization

`TunnelMediaSyncJob` runs hourly in production and stays inert until
`TUNNEL_MEDIA_URL` (the portal's `/proflyer` page), `TUNNEL_MEDIA_LOGIN`,
`TUNNEL_MEDIA_PASSWORD` and `TUNNEL_MEDIA_LOCATION` (the flight location of
that tunnel) are set. It only reaches the portal while a flight in Tunnel mode
at that location from the last three days has no clip. Run it on demand with:

```sh
bin/rails tunnel_media:sync
```

The portal has no API: the client signs in, reads each 30-minute timeslot page
and catalogues every clip by its media token. File names such as
`#2_20261117_103824_Side.mp4` carry the recording start in portal local time
(`TUNNEL_MEDIA_TIME_ZONE`, default `Europe/Ljubljana`). A clip is attached to
the flight whose interval contains its start, with a five-second allowance for
a camera starting just before a unique normal flight. The median delay between clip
start and flight end within the timeslot then recovers flights whose recorded
start is wrong. For a recording of at most ten seconds with a pilot debrief,
the matcher checks the immediately preceding unassigned take. One camera's
measured duration must place the end within three minutes before the marker
(or five seconds after it). Ambiguous takes stay in the catalog. The player
opens post-flight footage independently of the marker clock. Candidates
are flights in Tunnel mode at `TUNNEL_MEDIA_LOCATION` only.

In production the optimized clips are stored under `tunnel-videos/` in the
private Sillage object storage bucket (Hetzner Object Storage), through the
`tunnel_videos` Active Storage service. `OBJECT_STORAGE_BUCKET` selects it,
with `OBJECT_STORAGE_ENDPOINT`, `OBJECT_STORAGE_REGION` and the
`OBJECT_STORAGE_*` key. Deployment refuses a portal URL without that bucket,
because the VPS volume cannot hold the clips. Without a bucket, as in
development, clips use the default service. Playback stays proxied through the
application, which checks flight visibility on every request.

Only the cameras in `TUNNEL_MEDIA_CAMERAS` (default `Side,Top`) are downloaded,
one clip at a time, through the web optimizer. Clips shorter than 10 seconds
are ignored. The flight page switches cameras on the synced video stage and
lets an administrator remove a clip filmed outside the flight; removed clips
are not downloaded again.

## Recording imports

After migrating an existing installation, classify retained ExoFDR sources with
`bin/rails runner 'puts ExoFdr::BackfillActivity.new.call.to_json'`.
This idempotent backfill changes classification metadata only; existing flights,
samples and attachments remain intact. Missing sources stay visible for review.
It does not run from page reads. Related recording boundaries can then be reconciled
with `bin/rails runner 'FlightImport.where(activity_classification: "moving").find_each { |entry| FdrRecordingActivityJob.perform_later(entry) }'`.

Automatic imports use the dedicated `imports` queue. Explicit FDR selections use
`priority_imports`, with a separate worker in `config/queue.yml`; deploy both the
import-command migration and worker configuration before enabling firmware `/59`.
USB synchronization first stores a
SHA-256-verified source and a queued receipt; the browser polls that receipt and
acknowledges the recorder only after successful validation/import. Wi-Fi
finalization uses the corresponding automatic or priority queue. Failed imports retain their
source attachments and roll back partial flight data.

There are no application quotas on recording size, sample count, source file
count, or expanded ZIP volume. Format and integrity checks remain: CRC/SHA-256,
manifest sizes, CSV lines of at most 16 KiB, V2 metadata of at most 256 lines/64 KiB,
and ZIP paths of at most 1 KiB. ZIP64 and multi-volume archives are unsupported.

Decoding uses 64 KiB reads, temporary JSON sample buffers, a paged sparse sequence
bitmap, and 1,000-row inserts. GPS and pressure analysis stays in memory to
prioritize execution speed; its memory use grows with those streams. Already
ordered samples bypass sorting, and equal timestamps retain their input order.
Other sensor streams contribute only timeline endpoints. Decoding buffers are
removed on success and failure. Analysis has no size-based disk fallback or quota.

Local JavaScript validation checks every application module, all Stimulus
controllers and the serial worker in strict mode. Domain declarations cover
flight analysis, EXS1, HTTP receipts, worker messages and the local outbox.
Unknown errors and nullable DOM resources are checked without suppressions.
No browser bundle or runtime transpilation is added.

Only FDR file format 3 and record version 2 are imported. Device identifiers use
`ECU-` followed by 12 hexadecimal digits; legacy six-digit IDs remain readable.
Sillage displays the final six digits as a short label, never as a matching key.
MAVLink source addresses use `mavlink_system_id`. The previous aliases and
recording variants are retired. For an external historical recording, use the
archive decoder command in the FDR repository README; existing source files are
preserved.

`fdr_integrated/54` used body FRD axes and magnetic NED attitude (sensor +Y
forward). From `/55`, microSD and radio retain native sensor axes. The IMU payload frame field is retained in sample
readings as `frame_id` and `coordinate_frame`: `0` is `sensor_native`, `1` is
`body_frd_ned`; unknown IDs remain unknown. Import preserves stored values
without another rotation. Historical files and previously imported samples
are not rewritten. See the FDR firmware README for the binary field contract.

## Security maintenance

Use Ruby 4.0.9 and the committed dependency lockfile. Rack must remain at least
3.2.8 on the 3.2 release line. Rebuild the production image after OS or gem
security updates; host package upgrades do not update existing image layers.

The 2026-11-02 infrastructure security image tags retain the existing database/cache major versions and update operating-system packages. Native database backups and stopped rollback containers are retained on the production host. Existing storage mounts were verified unchanged.

The final 2026-11-02 dependency refresh includes Nokogiri 1.19.6 and rails-html-sanitizer 1.7.2, addressing the serializer, concurrent scrubber and regular-expression security advisories published during the maintenance.

## Shared live flights and audio debriefs

Signal creates a Flight immediately. Starts are serialized with a PostgreSQL
transaction advisory lock across this Sillage instance. Existing active sessions
are joined, subject to flight visibility. The acquisition browser claims a persistent
gateway token before opening its serial port. Remote stop requests are acknowledged
only when that browser flushes its capture and completes the session. A disconnected
gateway retains ownership so queued samples cannot collide with another producer.
An explicit disconnected close ends the logical flight without claiming that the
radio stopped. Late batches remain stored; samples before the closing timestamp
can be materialized until an authoritative recording is attached.

Join links use `?session=<uuid>&join=1`. Phone participants poll shared status every
three seconds. Operation permissions remain administrator-only; flight visibility
still governs access. The acquisition device must remain open and connected.

Audio debriefs use browser MediaRecorder and IndexedDB recovery, Active Storage for
the original audio, and an Active Job for transcription and summarization. Configure
`OPENAI_API_KEY` in the application environment and Kamal secret bridge. Standard
credentials never reach the browser: live transcription uses a short-lived client
secret. Models are `gpt-live-transcribe`, `gpt-transcribe` for recovery, and
`gpt-6-luna` for summaries. No API call is made until recording is requested.

Reserve a debrief online before recording. Network loss during recording retains
local audio; use Recover / retry saved audio after reconnecting. Mobile recording
requires a foreground HTTPS page and microphone permission. Browser suspension may
interrupt capture. A failed live transcript is regenerated from the original audio.
Review the summary before publishing. Publishing is idempotent and retains the audio
and transcript alongside the comment. The existing storage backup scope includes
these Active Storage objects.

For isolated validation, set `POSTGRES_DB=sillage_debrief_development` and
`POSTGRES_TEST_DB=sillage_debrief_test`; never point test preparation at production.
