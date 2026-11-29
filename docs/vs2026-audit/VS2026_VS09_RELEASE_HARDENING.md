# VS-09.1 — Docker build recovery and release verification

Verdict: **READY FOR CONTROLLED PILOT WITH DOCUMENTED LIMITATIONS**.

This is a private, single-instance pilot decision. It is not a general production certification and not permission to publish the service on the internet.

## A. Release verdict

`READY FOR CONTROLLED PILOT WITH DOCUMENTED LIMITATIONS`

The production image builds, starts, migrates a fresh database, and completes a first-year Option A report through finalisation and JSON, Excel, and PDF download. No P0 defect remained in that journey. The limitations in section L are part of the decision.

## B. Build failure diagnosis

The earlier `docker build -t librevs:vs09 .` exited 102. Prisma Client generation was not the defect.

Evidence:

- The build log reached `Generated Prisma Client (v6.19.3)` and was cut off on the next success line. There was no Prisma stack trace.
- At the same time, the development database container `librevs-db` logged `could not write lock file "postmaster.pid": No space left on device`, then `Read-only file system`.
- The filesystem that filled was `/dev/sda4`, the root filesystem. Docker's data root is `/var/lib/docker` on that same filesystem.
- Inodes were about 21% used. This was not inode exhaustion.
- The build context was 21.96 MB. `.dockerignore` already excluded `node_modules`, `.next`, `.git`, and database dumps.
- The Dockerfile at that time installed dependencies twice, in parallel (`npm ci` and `npm ci --omit=dev`). Each tree is about 1 GB. The host had roughly 3.3 GB free after a previous cache prune, which was not enough for those layers plus the Next.js build and image export.

Exit 102 is the build ending when the disk was full, during the layer commit that followed a successful generate.

## C. Storage resolution

Nothing that could not be shown to be disposable was deleted.

Preserved:

- Volumes `librevs_librevs_pgdata` and `nordtier_postgres_data`
- Images `nordtier-app`, `librevs-app`, `postgres:16-alpine`, and `alpine`
- The running `librevs-app` container and the development database `librevs-db`

Freed:

- The npm download cache, `npm cache clean --force`. It was `/home/mvp/.npm/_cacache`, 2.8 GB, and is recreated by later installs. Free space rose from 3.3 GB to 5.8 GB.
- After the new image existed, `docker builder prune -af` removed only build cache and reclaimed 4.671 GB. The tagged image remained.

The Dockerfile was also changed so the build installs dependencies once, installs OpenSSL before `prisma generate`, and derives the runtime tree with `npm prune --omit=dev`. Prisma Client is generated once. That is the Dockerfile that produced `librevs:vs09`. It is in the working tree and is not yet committed.

## D. Docker image

Command:

```bash
docker build -t librevs:vs09 .
```

- Started: 2026-11-28T11:36:13Z
- Finished: 2026-11-28T12:09:59Z
- Duration: 2,026,888 ms
- Exit status: 0
- Image: `sha256:f8ff028cf23f84be63bb676a35d65393b328498875393b8e8932bb09503b56e0`
- Size: 2.83 GB
- User: `librevs`
- Runtime environment does not contain `BETTER_AUTH_SECRET` or a `.env` file
- Fonts present: `assets/fonts/NotoSans-Regular.ttf`, `NotoSans-Bold.ttf`, and `OFL.txt`
- Prisma CLI, generated client, and `provision-auth-user.cjs` are present

Free space after the cache prune was 3.2 GB. It was about 3.0 GB after the pilot database was running.

The image is large because the runtime stage contains the production `node_modules` needed for `prisma migrate deploy`. BuildKit warned that the builder stage sets `BETTER_AUTH_SECRET`. That value is the known build placeholder and is not in the final image configuration. The entrypoint rejects it if it is supplied at runtime.

## E. Production startup

Compose project `librevs-vs09`, image `librevs:vs09`, host port 3010 because port 3000 is already used by the older `librevs-app` container. PostgreSQL 16 is on the Compose network only. Its host port is not published. The application waits for the database health check, applies migrations, and does not seed.

`/api/system-health` returned `status: ok` and `databaseReachable: true`. The body does not contain a connection string or a secret.

Twenty migrations were applied, including the VS 2026 snapshot migrations. An application restart ran migrations again and came back healthy. Sign-in and the earlier PDF download still worked (44,297 bytes).

## F. Database

Fresh database volume: `librevs-vs09_librevs_pgdata`. Restarting `librevs-vs09-db-1` without removing that volume left the reporting period and the finalised snapshot in place. The snapshot content hash after the restart was unchanged:

`99421adf9297f6ec4d46c16ddce0d262f5787d925c6fdcedad98c5a5b4d73927`

Backup command:

```bash
COMPOSE_PROJECT_NAME=librevs-vs09 ./scripts/backup-database.sh /tmp/librevs-vs09/pilot.dump
```

The dump is custom format, mode 600, 47,630 bytes. It was restored into a new container, `librevs-vs09-restore`, which is not `librevs-db` and had no published port.

Restored counts: 3 users, 3 organisations, 2 reporting periods, 43 facts, 4 repeating rows, 1 snapshot. The extra user is `demo@librevs.local`, inserted by migration `20260521140000_add_org_user_portfolio_views`. That user has no credential account and no password. The two provisioned operators each have one password account.

The restored snapshot row verified under integrity scheme 2. Rendering that row produced JSON containing the undertaking name and Option A, a PDF of 44,297 bytes that embeds Noto Sans, and an Excel file of 23,536 bytes. Those sizes match the downloads taken from the running application. The restore container was removed after the check. The development volume was not restored over and was not deleted.

## G. Tests

Both runs were after the Docker build had finished, with `librevs-db` accepting connections.

```bash
npx tsx --env-file=.env --test lib/vsme/vs2026/*.test.ts lib/vsme/vs2026/registry/*.test.ts
```

- Run 1: 175 passed, 0 failed, 130,316 ms
- Run 2: 175 passed, 0 failed, 130,562 ms

```bash
npx prisma validate
npx tsx --env-file=.env --test lib/auth.security.test.ts
```

Prisma schema is valid. Authentication tests: 3 passed, 0 failed.

No transaction timeout occurred in these runs. The earlier timeouts happened while a Docker build was filling the disk.

## H. PDF Unicode

The renderer embeds Noto Sans Regular and Bold from `assets/fonts`, under the SIL Open Font License in `assets/fonts/OFL.txt`. The font is in the image. Characters the font cannot encode still fall back to a `U+` code point. That is not a claim of universal coverage.

The automated render suite, including the European sample, passed inside the 175 tests. The production report for `Ångström Pilot AB`, with site city `Göteborg`, produced a PDF that contains the Noto Sans font name and the glyphs for U+00C5 and U+00F6, and does not contain the `U+00C5` placeholder.

## I. Security

Checked against the running container:

- Public sign-up returned HTTP 400.
- Company and period requests without a session returned HTTP 401, including requests that sent forged `x-user-id` and `x-organization-id` headers.
- A second organisation could sign in and received HTTP 404 for the first organisation's snapshot and reporting period, even with forged identity headers.
- An unknown snapshot id returned HTTP 404.
- Legacy JSON export and the legacy data-point write returned HTTP 410 for an owned period.
- The sign-in response set a `Secure` cookie. `BETTER_AUTH_URL` was `https://127.0.0.1:8443`.
- Health and the downloaded report did not contain `postgres://`, `password`, `secret`, or `session`.
- The image has no `.env` and the runtime environment has no authentication secret.

Trusted origins are the origin of `BETTER_AUTH_URL`. `LIBREVS_TRUSTED_PROXIES` was empty, so the application does not use a client-supplied `X-Forwarded-For`. The test proxy replaced `Host` with the public origin and set `X-Forwarded-Host` and `X-Forwarded-Proto` itself. A direct HTTP sign-in to port 3010 does not match that origin.

The sign-in limiter is in-process. With no trusted proxy it cannot see a distinct client address, so it uses one shared bucket. That matches a single application container. It is not a shared limit across replicas.

Production `npm audit --omit=dev`: 14 findings (3 moderate, 10 high, 1 critical). The critical rollup is Next.js 16.2.6, which is inside the published range through 16.4.4. The app has `proxy.ts` and server actions, so the Next.js items are not obviously irrelevant. No Next.js upgrade was applied: it was not verified, and another image build on this disk was not safe. The community `xlsx` package still has high findings and is not the VS 2026 Excel path; that path uses ExcelJS. `npm audit fix --force` was not run.

An old migration inserts a passwordless `demo@librevs.local` user. The container entrypoint does not run the development seed and does not create a usable demo password.

## J. End-to-end test

The journey used the production container, not the development database.

1. Provisioned organisation "Pilot Manufacturing" and `pilot.operator@example.test` with `provision-auth-user.cjs`. The password was read from a file and was not printed by the provision command.
2. Signed in over HTTPS. The session cookie was `Secure`.
3. Created undertaking `Ångström Pilot AB`, currency EUR.
4. Created reporting period 2026.
5. Selected Option A through the production server action.
6. Recorded 48 employees, category `EMPLOYEES_GT_10`, and an explicit first-year basis.
7. Saved B1–B11 gate values, including boolean `false`, through the same actions.
8. Added a B1 site in Göteborg and a B5 site assessment that references that site.
9. Recorded dimensioned electricity and fuels, including renewable electricity 12.5 MWh and non-renewable electricity 0.
10. Filled the remaining required facts until the editor page said "Ready for internal review". Readiness was not written directly in the database.
11. Confirmed the undertaking declaration and finalised revision 1, snapshot `cmx0e40td003np5014725g760`.
12. Changed `B1_LEGAL_FORM` after finalisation. The snapshot JSON stayed byte-for-byte identical and still contained `Aktiebolag`, not the later value.

The editor page after save contained `Aktiebolag` and `Göteborg`.

## K. Export verification

All three downloads were HTTP 200 for that snapshot:

| Format | Bytes | Checked |
| --- | ---: | --- |
| JSON | 64,184 | Option A, year 2026, `EU-2026/1560`, undertaking name, Göteborg, 12.5, conformity text, first-year basis |
| XLSX | 23,536 | Undertaking name and Göteborg |
| PDF | 44,297 | Noto Sans, U+00C5 and U+00F6, no `U+00C5` placeholder |

The conformity text states that Ångström Pilot AB prepared the 2026 report under Regulation (EU) 2026/1560, Option A, and that the undertaking is responsible. `assuranceOpinion` is false. The JSON description says the file is a LibreVS structured report and not an EFRAG XBRL filing.

The same content hash, PDF size, and Excel size were produced again from the restored database row.

## L. Remaining risks

### P0

None in the verified pilot journey.

### P1

- This host cannot spare a second full image build without removing Docker build cache first. The export step filled a 43 GB disk.
- Next.js 16.2.6 is inside a published advisory range that includes critical items. It was not upgraded in this pass.
- The sign-in rate limit is per process and, until `LIBREVS_TRUSTED_PROXIES` names a real proxy, does not distinguish clients.
- A sign-in from an origin other than `BETTER_AUTH_URL` is shown as "The email or password is not valid."
- The authenticated browser session was not completed. The browser rejected the local self-signed HTTPS certificate, and the HTTP origin is intentionally not trusted.

### P2

- The image is 2.83 GB.
- Migration history inserts a passwordless demo user.
- Comprehensive C1–C9, subsequent-year comparisons, and XBRL are outside this release. The product states that.
- Noto Sans covers the tested Latin, Greek, and Cyrillic samples, not every script.
- Deployment Manager is not part of the verified installation.
- High findings remain in `xlsx` and other production dependencies that were not upgraded.

## M. Pilot decision

**GO** for a controlled pilot on one private server, behind HTTPS, with an administrator-provisioned account and no public sign-up.

**NO-GO** for placing this image on the public internet, for running more than one application replica behind a shared rate limit, or for treating the release as certified production.

Recommended next assignment, not started here:

**VS-10 — Controlled Pilot Validation & First External User Onboarding.**

---

# VS-09.2 — Security patching, HTTPS verification, and the pilot gate

Verdict: **READY FOR CONTROLLED EXTERNAL PILOT**.

This is a private, single-instance decision. It is not permission to publish the service, and VS-10 has not been started.

## A. Release verdict

`READY FOR CONTROLLED EXTERNAL PILOT`

The November 2026 Next.js fixes are installed, the production audit has no critical findings, a real browser completed HTTPS login and logout, and the patched image completed a first-year Option A report. The remaining high findings are confined to the Prisma command-line tools and are not on the request path.

## B. Security patching

Production audit before the upgrade, `npm audit --omit=dev`: 14 findings (1 critical, 10 high, 3 moderate). Next.js 16.2.6 was inside `9.3.4-canary.0 - 16.4.4`, which is the critical range.

Production audit after the upgrade: 6 findings (0 critical, 4 high, 2 moderate).

| Package | Installed | Advisory | Severity | Patched range | Reachable from a request | Remediation |
| --- | --- | --- | --- | --- | --- | --- |
| next | 16.2.6, now 16.4.6 | GHSA set in the November 2026 release, including image-optimizer RCE and `use cache` RCE | critical on 16.2.6 | 16.4.5 and later | The vulnerable release was the application server | Upgraded to 16.4.6 |
| postcss | 8.5.23 via Next | GHSA-6g55-p6wh-862q and GHSA-r28c-9q8g-f849 | high on `<=8.5.22` | 8.5.23 | Build-time CSS | Cleared by the Next upgrade |
| source-map-js | 1.2.4 | GHSA-68fv-2mgg-jv7q | high on 1.0.0–1.2.1 | 1.2.2 and later | Build-time source maps | Lockfile moved to 1.2.4 |
| brace-expansion | 1.1.22 | GHSA-3jxr-9vmj-r5cp and the later 1.x DoS advisories | high on `<=1.1.20` | 1.1.21 and later | ExcelJS uses it for internal archive paths, not caller brace patterns | Lockfile moved to 1.1.22 |
| baseline-browser-mapping | 2.11.40 | GHSA-w5vr-8v7q-w6rv | moderate | 2.11.0 and later | Browser-data lookup at build time | Lockfile moved to 2.11.40 |
| xlsx | removed from production | GHSA-4r6h-8v6p-xvw6, GHSA-5pgg-2g8v-p4x9 | high, no patched release | none | No production route imports it. Legacy export routes return 410 | Moved to devDependencies. The image does not contain `node_modules/xlsx` |
| prisma, @prisma/config, deepmerge-ts, effect | Prisma 6.19.3, deepmerge-ts 7.1.5, effect 3.21.0 | GHSA-ggr8-5vv4-36mx, GHSA-7589-6fvf-x4pw | high | npm names Prisma 7.10.1 | No | Accepted. See below |
| exceljs / uuid | exceljs 4.4.0, uuid 8.3.2 | GHSA-w5hq-g745-h8pq | moderate | The audit's suggested fix is a downgrade to exceljs 3.4.0 | The bug needs a caller-supplied short buffer. The workbook writer generates its own identifiers | Accepted moderate residual risk |

`npm audit fix --force` was not used. React and React DOM stayed at 19.2.4. Prisma was not moved to 7.x.

The four remaining high findings are one chain: `prisma` depends on `@prisma/config`, which depends on `deepmerge-ts` and `effect`. Those libraries run when the Prisma command loads `prisma.config.ts` during `migrate deploy`. The running server imports `@prisma/client`. No application file imports `@prisma/config`, `deepmerge-ts`, or `effect`. An attacker cannot supply the config graph or an Effect template schema through HTTP. A Prisma 6 release after 6.19.3 is still inside the advisory range, so there is no compatible patch. Prisma 7.10.1 is a major upgrade and was not taken.

## C. Next.js version

Previous installed version: 16.2.6, which is inside the vulnerable range through 16.4.4. The November security release fixed Active LTS in 16.4.5. The current stable at the time of this upgrade was 16.4.6, and that is the version installed. `eslint-config-next` moved with it.

Compatibility:

- `npx prisma validate` passed.
- `npx tsc --noEmit --pretty false --incremental false` passed.
- `npm run build` compiled with Next.js 16.4.6 and Turbopack, including the App Router, the `proxy` entry, and the VS 2026 editor route.
- Server Actions, dynamic route params, Better Auth, and the PDF and Excel renderers passed the regression suite and the patched-image journey.
- The application already exports `proxy` from `proxy.ts` and already awaits `params`. No security feature was disabled to keep that working.

## D. Production image

The baseline image was kept:

`librevs:vs09` `sha256:f8ff028cf23f84be63bb676a35d65393b328498875393b8e8932bb09503b56e0`

The root filesystem had about 3 GB free, which is not enough for a second full Docker build beside that image. The patched image was built with BuildKit's cache and export on `/dev/shm`, then loaded. Nothing in the baseline image, the PostgreSQL volumes, or the Nordtier image was deleted.

Patched image:

`librevs:vs09-patched` `sha256:ae8b240f3b782bbfb83fd1b4a19215db4d6f339c964434b3735cd742e4cb5cd9`

Size 622 MB. User `librevs`. Next.js inside the image is 16.4.6. Prisma Client generated 6.19.3. The image environment contains `NODE_ENV`, `PORT`, and `HOSTNAME`. It does not contain `BETTER_AUTH_SECRET`. Noto Sans Regular, Noto Sans Bold, and `OFL.txt` are at `/app/assets/fonts`. The production `npm prune` audit reported 6 findings: 4 high and 2 moderate, matching the host production audit.

Isolated Compose project `librevs-vs09p` started this image with `--no-build` against a new volume. All 20 migrations applied. The health check became healthy. After a container restart, the finalised snapshot downloaded again.

## E. HTTPS

A local test CA, `LibreVS Local Test CA`, issued a certificate for `127.0.0.1` and `localhost`. The CA was added to the user NSS database with server trust. Browser TLS verification stayed on. The session cookie stayed Secure.

Against the production-mode server, through `https://127.0.0.1:8443`:

1. The login page opened in the browser without a certificate warning.
2. Sign-in with a provisioned account reached the dashboard.
3. Reloading the dashboard kept the session.
4. An undertaking and a 2026 reporting period were created.
5. Option A was saved and the editor opened.
6. Turnover `125000` was saved and was still present after reload.
7. Sign-out sent `/dashboard` to `/login?next=%2Fdashboard` and the editor to `/login?next=%2Fvsme%2Fvs2026%2Fedit%2F...`.

The session cookie is `__Secure-better-auth.session_token` with `HttpOnly`, `Secure`, and `SameSite=Lax`. The public origin is `https://127.0.0.1:8443`. Pages and the sign-in request stayed on that origin. No mixed-content failure and no cross-origin rejection occurred on that origin.

The same image, behind the same trusted proxy, then completed the container journey below. Sign-up returned 400. A missing session and a forged identity header returned 401.

## F. Regression tests

`npx prisma validate` passed. `npx tsc --noEmit --pretty false --incremental false` passed.

VS 2026 suite, with `VS2026_EDITOR_ENABLED` unset so the suite's default editor-disabled assertions apply:

- Run 1: 175 tests, 175 passed, 0 failed, 154.0 s.
- Run 2: 175 tests, 175 passed, 0 failed, 154.3 s.

One earlier run reported a single failure, `EDITOR_DISABLED` versus `COMPARATIVE_BASIS_UNSUPPORTED`, because the shell already had `VS2026_EDITOR_ENABLED=true`. That is the editor being enabled, not an intermittent product failure. The two runs above were clean.

`lib/auth.security.test.ts`: 3 tests, 3 passed. An earlier attempt failed the Secure-cookie assertion because the shell's `BETTER_AUTH_URL` was already `https` while `NODE_ENV` was not production. Better Auth then set `Secure`. Rerun with the project URL: 3 passed.

The suite includes finalisation, snapshot integrity, scheme-1 acceptance, JSON/XLSX/PDF rendering, authentication, tenant isolation, and the legacy-route assertions. On the patched image, the legacy JSON export and the legacy data-point write returned 410, and an unknown snapshot id returned 404.

## G. Reporting functionality

On `librevs:vs09-patched`, a provisioned account created an undertaking and a 2026 period, selected Option A, and completed the B1–B11 path through readiness and finalisation. Readiness was not inserted by hand.

The finalised snapshot `cmx0ol6oo003jli01bqv3ot7l`, revision 1, downloaded as:

| Format | Bytes | Checked |
| --- | ---: | --- |
| JSON | 64,184 | `EU-2026/1560`, Göteborg, electricity 12.5 |
| XLSX | 23,538 | Undertaking name and Göteborg |
| PDF | 44,301 | Noto Sans, U+00C5 and U+00F6, no `U+00C5` placeholder |

A second download matched the first. A later edit did not change the frozen snapshot. After the application container was restarted, the JSON download was 64,184 bytes again, with `Cache-Control: private, no-store`.

## H. Snapshot compatibility

The preserved pilot database still has one snapshot, scheme 2, id `cmx0e40td003np5014725g760`. Its content hash is still `99421adf9297f6ec4d46c16ddce0d262f5787d925c6fdcedad98c5a5b4d73927`. The patched verifier accepted it. The patched renderers produced JSON 64,184 bytes, XLSX 23,536 bytes, and PDF 44,297 bytes, the same sizes as the VS-09.1 export. The regulatory version is `EU-2026/1560` and the conformity text still begins with the Ångström Pilot AB declaration. The row and its hashes were not rewritten.

No scheme-1 row is stored in the pilot database or the development database. Scheme 1 remains `integrityVersion = null` and a null seal. The patched regression test accepts that shape, still accepts it when only the finalisation timestamp changes, and rejects it when the regulatory version is changed. New finalisations continue to use scheme 2.

## I. Release reproducibility

Git revision at the start of this work: `9ea8b5c889627d07674a1722875a211321ac9010`.

The patched image was built from that revision plus two uncommitted files:

- `package.json`
- `package-lock.json`

The Docker context was 21.98 MB. `.dockerignore` excludes `node_modules`, `.next`, `.git`, `.env`, and `deployment`. The untracked Tauri icon directories are under `deployment` and are not part of the image. Fonts and `assets/fonts/OFL.txt` are tracked. The build does not depend on an untracked file.

A clean checkout of `9ea8b5c` does not yet contain the Next.js 16.4.6 lockfile. The release commit should contain only `package.json` and `package-lock.json`. It was not created here.

Fresh migration `20260521140000_add_org_user_portfolio_views` still inserts `demo@librevs.local`. On the new database that user is `active` and has zero rows in `Account`. There is no password and no session. The row was not deleted. The container does not run the seed. Public sign-up returned 400. The first real account is created with the provisioning file.

## J. Remaining risks

### P0

None in the verified pilot journey.

### P1

- `package.json` and `package-lock.json` are uncommitted. Another machine cannot rebuild `librevs:vs09-patched` from `9ea8b5c` alone.
- Prisma 6.19.3 still carries the `@prisma/config` high findings. They are limited to command-line config loading, and the only fix in the advisory is a major upgrade.
- The sign-in rate limit remains per process. With `LIBREVS_TRUSTED_PROXIES` empty, clients share one bucket.
- This host still has only a few gigabytes free. A second ordinary `docker build` on the root disk can fill it. The tmpfs build is the safe path.

### P2

- `exceljs` 4.4.0 depends on `uuid` 8.3.2. The advisory is a moderate buffer check when the caller supplies the output buffer. Replacing the workbook writer was not justified.
- Fresh databases still contain the passwordless `demo@librevs.local` row.
- The preserved databases do not contain a scheme-1 snapshot. Scheme 1 was verified by the regression test, not by an old stored row.
- Noto Sans does not cover every script. Comprehensive C1–C9 and XBRL are outside this release. Deployment Manager is not part of the verified installation.

## K. Pilot decision

**GO** for a controlled external pilot on one private server, using `librevs:vs09-patched`, behind HTTPS, with an administrator-provisioned account and no public sign-up.

**NO-GO** for publishing the service on the internet, for more than one application replica behind the current rate limit, and for treating the uncommitted lockfile as already released. Commit `package.json` and `package-lock.json` before handing the source tree to another operator.

## L. Next assignment

**VS-10 — Controlled Pilot Validation & First External User Onboarding.**

Not started. No external user was created. The application was not deployed publicly.

---

# Release freeze — image selection

Verdict: **GO** for installation on a separate private pilot server. **NO-GO** for this development host and for a public deployment.

The application journey is already verified. The image is published as a private GHCR package. Changing these notes does not create a new image. The development host has about 176 MB free and cannot rebuild or host the pilot.

## Selected image

| | `librevs:vs09-slim` | `librevs:vs09-patched` |
| --- | --- | --- |
| Image id | `sha256:d3ce741d5f5802bcdefa79d85cffabe6cc55be324399ae9a984520fbe0b00f2c` | `sha256:ae8b240f3b782bbfb83fd1b4a19215db4d6f339c964434b3735cd742e4cb5cd9` |
| `docker images` | 907 MB | 2.79 GB |
| `docker image inspect` `.Size` | 224 MB (223,717,073 bytes) | 622 MB (622,389,882 bytes) |
| `docker history` sum | 684 MiB | 2,163 MiB |

The 622 MB figure is `.Size` for the patched image. The 907 MB figure is `docker images` for the slim image. They are not the same measurement. On every matching method the slim image is smaller. The patched history still contains an 839 MB `node_modules` copy and an 878 MB recursive `chown` layer. The slim history does not. Its largest added layers are the 165 MB standalone output, a 161 MB Prisma and Better Auth closure, 77.2 MB of generated `@prisma/client`, and 21.1 MB for the native query engine. The directory `chown` is 8 kB. No further image rebuild was done.

The slim image runs Next.js 16.4.6, Prisma 6.19.3, and the same 20 migrations as the source tree, through `20261127150000_vs07b_snapshot_seal`. `xlsx` is not a production dependency. Noto Sans Regular, Noto Sans Bold, and `OFL.txt` match the git checksums. The image user is `librevs`. Its environment has no `BETTER_AUTH_SECRET`.

## Source revision

The image was built from `565acd5c146fad2d57a1862e478e4addd4548a31`. That commit contains the slim Dockerfile, the Compose tag, the lockfile, and the VS-09.2 report. Markdown is excluded from the Docker build.

`30d0e04` is a later documentation commit already on `origin/main`. It records the load-and-verify instructions. It does not change the image id.

The GHCR publication and the digest-pinned install steps are a further documentation-only change. They are uncommitted. Untracked Tauri icon directories stay out of the release. The Git tag `v0.8.0-rc1` does not exist locally or on `origin`.

## Distribution

The private package is `ghcr.io/mvplvx/librevs:v0.8.0-rc1`. After publication, an authenticated manifest request returned 200 and an anonymous request returned 401. The registry manifest digest is `sha256:d3ce741d5f5802bcdefa79d85cffabe6cc55be324399ae9a984520fbe0b00f2c`. That is also the local image id. The image config digest is `sha256:40a9a5e92bc1a9a51a27a50e0c95141cdf589e286f7d611a2500cef8a741e31f`.

A pilot server pulls that digest with `read:packages`, checks the image id, tags it `librevs:vs09-slim`, and starts Compose with `--no-build`. A source build from `565acd5` remains available on a machine with several gigabytes free and produces a different image id. `docker compose up` without `--no-build` rebuilds and is not the pilot path.

## Residual risk

Prisma 6.19.3 still depends on `@prisma/config`, `deepmerge-ts` 7.1.5, and `effect` 3.21.0. Those four high findings run when the command-line client loads `prisma.config.ts` for `migrate deploy`. The request path uses `@prisma/client`. No Prisma 6 release fixes them. Prisma 7.10.1 was not taken. ExcelJS 4.4.0 still carries the moderate `uuid` advisory. Authentication, closed public sign-up, and the tenant checks are unchanged.

## Pilot decision

**GO** for one separate private server: pull the digest, HTTPS, one replica, a provisioned account, and no public sign-up.

**NO-GO** for installing on this development host, for publishing the service on the internet, and for more than one application replica. The annotated tag `v0.8.0-rc1` is prepared below and has not been created.

Prepared documentation commit, not executed:

```bash
git add docs/INSTALL.md docs/vs2026-audit/VS2026_VS09_RELEASE_HARDENING.md
git commit -m "Document the private GHCR image and the digest-pinned pilot install."
git tag -a v0.8.0-rc1 -m "LibreVS 0.8.0-rc1. The image ghcr.io/mvplvx/librevs@sha256:d3ce741d5f5802bcdefa79d85cffabe6cc55be324399ae9a984520fbe0b00f2c was built from 565acd5. This tag marks the install documentation."
```

The tag marks the documentation commit. Checking it out does not rebuild `sha256:d3ce741d5f5802bcdefa79d85cffabe6cc55be324399ae9a984520fbe0b00f2c`.
