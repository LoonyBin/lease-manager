# Deployment — Dokku on Hetzner

This is the deployment guide **and the BC/DR runbook** for Lease Manager. It describes the platform
that actually exists today. If you are recovering the service, start at
[Rebuilding from scratch](#rebuilding-from-scratch).

> **This application is live and carries real users.** There is no staging environment.

## At a glance

| | |
|---|---|
| Platform | [Dokku](https://dokku.com) on a Hetzner CX22 VM |
| Host | `91.98.73.173` (SSH as the `dokku` user) |
| Dokku app | `lease-manager` |
| Database | Dokku Postgres service `lease-manager-db`, linked to the app |
| Public URL | <https://lease-manager.loonyb.in> |
| DNS | Cloudflare (`loonyb.in` zone) in front of the host |
| TLS at the origin | Let's Encrypt, via the `dokku-letsencrypt` plugin |
| Build | The repository `Dockerfile` (Dokku's dockerfile builder) |
| Processes | `Procfile` — `web` (Thruster + Rails) and `worker` (Solid Queue) |
| Deploy trigger | `.github/workflows/deploy.yml`, on a successful CI run on `main` |
| Monitoring | UptimeRobot on `/health/ready` every 5 min; GitHub `Uptime` workflow as a slow backstop, usually every 5–11 h, once more than a day apart — see [Uptime monitoring](#uptime-monitoring) |
| File storage | Backblaze B2 bucket `lease-manager` (see `config/storage.yml`) |

---

## A merged PR is a production release

Read this before you merge anything.

`.github/workflows/deploy.yml` is triggered by `workflow_run` on the **CI** workflow, filtered to
the `main` branch, and runs when that CI run concluded `success`. It then pushes the exact commit CI
tested to the Dokku host:

```
git push "dokku@${DOKKU_HOST}:lease-manager" "<the SHA CI tested>:refs/heads/main" --force
```

So:

- **Merging a pull request into `main` deploys it to production.** Nothing else is required and
  nobody is asked.
- **There is no staging environment** and **no manual approval gate** between merge and production.
- **Migrations run on every deploy.** `app.json` declares a Dokku `predeploy` task of
  `bundle exec rails db:prepare`, which Dokku runs in a container built from the new image, before
  the new release takes traffic. A failing migration fails the deploy and the old release keeps
  serving.
- CI failing is the only thing standing between a bad commit and production. A red CI run means no
  deploy; a green one means a deploy. CI's jobs are `scan_ruby`, `scan_js`, `scan_gems`, `lint`,
  `test` and `build_image`; **all** of them must pass.
- `build_image` builds the production `Dockerfile` on the runner and throws the image away — nothing
  consumes it, because Dokku builds its own on the host. It exists so that a `Dockerfile` that no
  longer builds fails CI instead of failing mid-deploy on the host.
- The deploy job uses `concurrency: deploy-production` with `cancel-in-progress: false`, so rapid
  merges **queue** rather than interrupting a push that is already underway — an interrupted release
  can leave the host between containers.

**This is deliberate.** The repository owner confirmed the arrangement in September 2026:
merge-to-`main` deploys, and CI is the only gate. Do not add a staging environment or an approval
step on the assumption that their absence is an oversight — it is a decision, and changing it is a
decision for the repository owner to take again.

### When a deploy fails

A failed `deploy` job opens a GitHub issue titled **Lease Manager deploy failed**, labelled
`deploy-failed` and assigned to `TMaYaD`. It links the failed run and the commit that did not ship.
Any failing step counts: checkout, SSH setup, the host-key pin, the Dokku push or `bin/verify-release`.
The alert text is fixed; no job output is copied into the issue.

**What it means.** Either the push failed and the previous release is still serving (the site looks
fine, but the change is not live), or the release went live and failed its post-deploy checks.
The run shows which. The uptime alert (`production-down`) tracks the site being down and is a
separate issue — see [Uptime monitoring](#uptime-monitoring).

- A further failure while the issue is open updates its "Latest failed deploy" line (or "Latest failed CI
  run", when the failure was in CI) and adds no comment, except one "still failing" mention after 12
  hours.
- The next successful deploy comments on the issue and closes it.
- These stay silent: a CI run on `main` that was cancelled (superseded by a newer push), a run
  superseded in the queue, and a deploy cancelled by hand. A push that hangs until GitHub's six-hour
  limit ends as cancelled, so it does not alert either.

**Drill.** `gh workflow run deploy.yml --ref main -f drill=true` fails the job on purpose before any
SSH or push step, so production is untouched, and runs in its own concurrency group, so it cannot
cancel a deploy waiting in the queue. It opens a `DRILL:` issue labelled `deploy-drill`; the next
successful deploy closes it.

The `production` GitHub environment is not a staging environment or an approval step. It only holds
the deploy key and limits its use to the `main` branch; it has no required reviewers and no wait
timer.

### When CI fails on `main`

A CI run on `main` that ends `failure` means a merged change never deploys. The deploy workflow then
opens or updates the same `deploy-failed` issue, titled **Lease Manager CI failed on main** and
assigned to `TMaYaD`. It links the failed CI run and the commit that is not live. The alert text is
fixed; no job output is copied into the issue.

The next successful deploy comments on that issue and closes it, in the same way it closes a failed
deploy. The Deploy run for that commit shows only the alert job: nothing was deployed.

This alert job never holds the production deploy key.

### Deploy credentials and host trust

| Where | Name | What it is |
|---|---|---|
| `production` environment **secret** | `DOKKU_SSH_PRIVATE_KEY` | Private key whose public half is registered on the host with `dokku ssh-keys:add` |
| Actions **variable** | `DOKKU_HOST` | `91.98.73.173` — the host the workflow pushes to |
| Actions **variable** | `DOKKU_HOST_KEY` | The `known_hosts` line for that host, below |

The workflow does **not** run `ssh-keyscan`. It writes `DOKKU_HOST_KEY` to `~/.ssh/known_hosts` and
pushes with `StrictHostKeyChecking=yes`, so a host answering with a different key is refused rather
than trusted. `ssh-keyscan` trusts whatever is listening on port 22, which made every deploy a fresh
trust-on-first-use; pinning is what removed that.

The pinned value:

```
91.98.73.173 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILCRqWM3z6JzNEyKRfroFTGqtWp82nXGyP7GtuO6D3dx
```

Fingerprint: `SHA256:/xVM9kPjM+fIwOcY+YtADi1Clufa7x32Sb2oANa9LTY`

A host public key is not a secret, so a repository **variable** is the right home for it: it stays
readable in the repository settings and in workflow logs, which is what you want for a value whose
whole purpose is to be audited.

#### If a deploy fails with `REMOTE HOST IDENTIFICATION HAS CHANGED`

The host key no longer matches the pinned one. **Do not re-scan the host to make the error go away.**
Re-scanning is precisely the weakness the pin removes, and this error is indistinguishable from
something else answering on that address.

1. Account for *why* it changed. A legitimate cause is a host rebuild or a deliberate rekey. If you
   cannot account for it, treat it as a security incident and stop here.
2. Capture the new line:

   ```sh
   ssh-keyscan -t ed25519 "$DOKKU_HOST"
   ```

3. **Cross-check the fingerprint against the Hetzner console** before trusting it. The console shows
   the host's key independently of the network path you just scanned over — that independence is the
   entire value of the check.
4. Re-pin, and update the value recorded above in this file:

   ```sh
   gh variable set DOKKU_HOST_KEY --body "<the scanned line>"
   ```

#### If the host moves

Set both variables. The `known_hosts` line must name the **same host string** the workflow connects
to, or it will not match:

```sh
gh variable set DOKKU_HOST     --body "<new address>"
gh variable set DOKKU_HOST_KEY --body "<new address> ssh-ed25519 AAAA..."
```

The workflow verifies this with `ssh-keygen -F "$DOKKU_HOST"` before pushing, so a mismatch fails
fast with a clear error instead of deploying.

---

## Configuration

### Config vars on the Dokku app

Read them with `ssh dokku@91.98.73.173 config:show lease-manager`.

| Var | Set by | Purpose |
|---|---|---|
| `DATABASE_URL` | `dokku postgres:link` | Primary database. Also holds the Solid Queue tables — there is no separate queue database. |
| `RAILS_MASTER_KEY` | **the repository owner, by hand** | Decrypts `config/credentials.yml.enc`: Google OAuth client ID/secret, the Gmail SMTP username and app password, and the Backblaze B2 keys. |
| `APP_HOST` | `bin/bootstrap` | `lease-manager.loonyb.in`. Feeds `config.hosts` (DNS-rebinding protection) and mailer URL generation. Without it, mailer links are generated against `example.com`. |
| `MAIL_FROM` | **by hand** | The Gmail address the app sends from, or a verified "Send mail as" alias on it. Treat it as required, not optional: `ApplicationMailer` falls back to `no-reply@example.com`, and Gmail rewrites or rejects a `From` it does not own, so payment reminders stop arriving. `bin/bootstrap` warns when it is unset but does not fail. |

`solid_cache` and `solid_cable` are in the `Gemfile` but **neither is configured**: no `cache_store`
is set in `config/environments/production.rb`, `config/cable.yml` uses the `async` adapter in
production, and `db/schema.rb` has no tables for either. Only Solid Queue is actually backed by this
database. A dump therefore contains no cache or cable state, and there is none to restore.

Optional vars the application reads, all with working defaults — see
`config/environments/production.rb`, `config/puma.rb` and `config/queue.yml`:

`FORCE_SSL` (default `true`), `RAILS_LOG_LEVEL` (`info`), `RAILS_MAX_THREADS` (`3`),
`WEB_CONCURRENCY`, `JOB_CONCURRENCY` (`1`), `SOLID_QUEUE_IN_PUMA`, `API_RATE_LIMIT` (`300`),
`API_RATE_LIMIT_PERIOD` (`300` seconds).

`SENTRY_DSN` is optional in the sense that the application boots and serves without it, but setting
it is what makes the app report its own errors, and it **is set on the current host**: error
reporting is on in production, and only ever active there (`lib/error_reporting/setup.rb`). A
rebuilt host that omits it runs perfectly and tells nobody when a signed-in page starts failing,
which is invisible to every check in this document. Set it on a rebuild. `SENTRY_RELEASE` is
optional alongside it and only tags events with a version.

### `config/master.key` is owned by the repository owner

**Standing rule: agents never read, copy, move or regenerate the Rails master key.** It is not in the
repository and it is not recoverable from anything here.

**A rebuild cannot proceed past `bin/bootstrap` without it.** The key must come from the repository
owner, who is its only source. `bin/bootstrap` deliberately stops with an error rather than deploying
an app that cannot decrypt its credentials.

Without the key the application will not boot, will not authenticate anyone through Google OAuth,
and will not reach the B2 bucket. This is a known single point of failure and it is accepted
deliberately.

---

## What runs in production

`Procfile`:

```
web: ./bin/thrust ./bin/rails server
worker: bundle exec rake solid_queue:start
```

**The `worker` process is what makes the business run.** `solid_queue:start` runs the Solid Queue
supervisor, which includes the recurring scheduler that reads `config/recurring.yml`:

| Task | Schedule | What happens if it does not run |
|---|---|---|
| `generate_monthly_invoices` | `5 0 1 * *` | **No rent invoices are created for the month.** |
| `schedule_invoice_reminders` | `30 1 * * *` | No payment reminders are sent. |
| `clear_solid_queue_finished_jobs` | hourly at :12 | Finished job rows accumulate. |

> **Dokku scales every non-`web` process type to 0 on a new app.** A freshly created app therefore
> deploys successfully, serves pages, looks entirely healthy — and silently bills nobody. This is
> the single easiest way to get a rebuild wrong.

Check and fix:

```bash
ssh dokku@91.98.73.173 ps:scale lease-manager             # expect: web: 1, worker: 1
ssh dokku@91.98.73.173 ps:scale lease-manager worker=1
```

`bin/bootstrap` sets `worker=1` when it finds it at 0, and otherwise leaves the scale alone.

The alternative arrangement — running the supervisor inside Puma by setting `SOLID_QUEUE_IN_PUMA`
(see `config/puma.rb`) — is **not** what this app uses. It runs a separate `worker` process. Do not
set both.

### Verifying jobs have actually fired

```bash
ssh dokku@91.98.73.173 postgres:connect lease-manager-db
```

```sql
-- Supervisor and workers currently registered (rows disappear when nothing is running)
SELECT kind, name, last_heartbeat_at FROM solid_queue_processes ORDER BY last_heartbeat_at DESC;

-- Recurring tasks the scheduler knows about
SELECT key, schedule, static FROM solid_queue_recurring_tasks;

-- Did the monthly invoice run fire, and when?
SELECT task_key, run_at FROM solid_queue_recurring_executions ORDER BY run_at DESC LIMIT 20;

-- Anything that blew up
SELECT id, created_at FROM solid_queue_failed_executions ORDER BY created_at DESC LIMIT 20;
```

---

## Uptime monitoring

Two independent checks watch the public site, and neither of them needs anybody to merge anything:

- the **outside monitor** is the fast one, checking every five minutes;
- the **GitHub `Uptime` workflow** is the slow backstop, running every few hours, and sometimes less often.

### The outside monitor

A free [UptimeRobot](https://uptimerobot.com) account, owned by the repository owner, carries one
monitor named "Lease Manager readiness". It is a plain **HTTP** monitor on
`https://lease-manager.loonyb.in/health/ready`, it checks every five minutes, and it alerts by
email to the account owner's address.

Its settings live in that account, not in this repository, so nobody working here can read or
change them from the code. It follows redirects and reports the site as down on a non-2xx status
(a failed readiness check returns `503`), a timeout, or a redirect chain it cannot finish.

**What has been proven.** On 2026-12-14 a temporary monitor on `https://httpbin.org/redirect/100`
(a chain of 100 redirects) was reported down with the reason "Connection Timeout", and the alert
email reached the repository owner within minutes and not in spam. That is the nearest available
test of the October 2026 outage, when every URL redirected to itself.

**What has not been proven:**

- A redirect loop back to the *same* URL. No public URL does this, and production must not be
  broken to test it. The 100-hop chain is the closest stand-in.
- The recovery ("up") email.
- A page that answers `200` with the wrong content. This is a plain HTTP monitor with no keyword,
  so it would report healthy. The GitHub check notices only when the body lacks a marker it
  matches: `"status":"ok"` on `/health/ready` or `/auth/google_oauth2` on `/login`. A body that
  contains a marker passes, even when the rest of the body is wrong.

**Its own failure is silent.** If UptimeRobot stops checking, reduces the free account (its
fair-use terms allow this without notice) or fails to send, nothing tells us, and nobody except the
account owner can see its settings or history.

#### Drill

Create a temporary monitor on a URL that fails, such as `https://httpbin.org/redirect/100` or
`https://lease-manager.loonyb.in/alert-drill/health/ready` (which returns `404`), and wait for the
"down" email. Delete the monitor afterwards. Last proven: 2026-12-14.

### The GitHub uptime check

`.github/workflows/uptime.yml` runs `bin/verify-release` against the public hostname. It makes the
same six unauthenticated requests as the post-deploy check (see
[What is checked after a release](README.md#what-is-checked-after-a-release)), with two differences:

- the worker check is relaxed to "a worker is alive" (`REQUIRE_FRESH_WORKER=0`), because there is
  no deploy for the worker to be newer than;
- each check may keep retrying for up to 60 seconds before it counts as failed.

`curl` does not follow redirects, so a redirect loop shows up as a failed check rather than
being followed through to a healthy answer. Which checks fail depends on the loop: in the
October–November 2026 incident every URL on the site redirected, so all six failed; a loop
between `/` and `/login` fails only the `/login` check, because the root-path check accepts
the first redirect to `/login`. Either way the run fails and the alert opens.

**The cadence is much slower than the cron line suggests.** The workflow asks for a run every five
minutes (`cron: '2-57/5 * * * *'`), but GitHub's scheduler is under no obligation to keep that
promise. Reading the run list (`gh run list --workflow uptime.yml --event schedule --limit 300`) for
runs created from 4 November up to, but not including, 14 December 2026: 118 scheduled runs, all
passing, with 117 gaps between them. The shortest gap was 3 hours 20 minutes, the median 7 hours 19
minutes and the longest 25 hours 24 minutes (2 to 3 December, when it went more than a day without
running). It usually runs every 5 to 11 hours; 16 of the 117 gaps were longer than 11. Roughly
11,000 runs were requested over that period and 118 happened. Treat it as a backstop, never as detection in minutes. It catches what
the outside monitor might miss — a page that answers `200` with the wrong content, a stopped worker
— but hours late.

The workflow file is `.github/workflows/uptime.yml`; the script it calls to raise the alert is
`bin/alert-notify`, which serves both this alert and the deploy alert.

### When the site is down

A failed check opens a GitHub issue titled **Lease Manager public checks failed**, labelled
`production-down` and assigned to `TMaYaD`. It mentions them and links the failing run. The alert
text is fixed; no job output is copied into the issue.

- Any result other than `success` counts as down — including a check that was cancelled, skipped
  or timed out, because a check that did not finish proved nothing.
- While the issue is open, further failures change it silently: the run and attempt numbers are
  written into hidden markers in the body, and no comment is added. The one exception is a "still
  fail" comment, added once every 12 hours. Only issues opened by `github-actions[bot]` count, so
  an issue opened by hand with the same label is ignored.
- The first successful scheduled run that is newer than the recorded failure comments on the issue
  and closes it as completed. Run and attempt numbers are compared, so a re-run of an old run
  cannot close a newer failure.
- **Closing the issue by hand does not silence anything.** The next failed check opens a new one.

The deploy alert (`deploy-failed`) is a separate issue about a different thing — see
[When a deploy fails](#when-a-deploy-fails). A CI failure on `main` uses that same label, because
nothing deploys either — see [When CI fails on `main`](#when-ci-fails-on-main).

### Drill

```bash
gh workflow run uptime.yml -f drill=true
```

The drill points the check at `https://lease-manager.loonyb.in/alert-drill`, where every request
returns 404, so the check fails without touching production. It then opens its own issue, titled
**DRILL: Lease Manager public checks failed**, labelled `uptime-drill` and assigned to `TMaYaD`.
Every drill opens its own issue.

The drill issue closes on the next successful scheduled run, which at the measured cadence can be
hours later. If a drill passes, the notify job fails with "Drill passed unexpectedly; no alert was
tested."

Drill [#286](https://github.com/LoonyBin/lease-manager/issues/286) on 4 November 2026 proved that
the drill alert and its recovery notice reach the repository owner. The outside monitor has its own
drill, described above, last proven on 2026-12-14.

### Limits

| Failure | What happens |
|---|---|
| UptimeRobot stops checking, the free account is reduced, or its email fails | Nothing tells us. The GitHub check catches an outage hours late |
| GitHub delays, drops or disables scheduled runs (including after 60 days without repository activity) | The backstop stops silently. UptimeRobot is unaffected |
| Both stop | No alert at all |
| A page answers `200` with the wrong content | UptimeRobot does not notice. The GitHub check does, hours later, only if the body lacks its marker (`"status":"ok"` on `/health/ready`, `/auth/google_oauth2` on `/login`) |
| A redirect loop back to the same URL | Untested on UptimeRobot. The GitHub check catches it, hours later |
| The UptimeRobot recovery email | Untested |
| The recipient is away, or email is filtered | Nobody else is told. There is one recipient |

---

## Rebuilding from scratch

This is the disaster-recovery path: a new Hetzner VM, nothing on it.

**Before you start, get `RAILS_MASTER_KEY` from the repository owner.** You cannot finish without it.

### 1. Provision the host

A Hetzner CX22 (or larger) running a Dokku-supported Ubuntu LTS. Open ports 22, 80 and 443.

### 2. Install Dokku and its plugins

```bash
# On the new host, as root. Check https://dokku.com/docs/getting-started/installation/
# for the current release before pasting a version number.
wget -NP . https://dokku.com/bootstrap.sh
sudo DOKKU_TAG=v0.35.20 bash bootstrap.sh

sudo dokku plugin:install https://github.com/dokku/dokku-postgres.git postgres
sudo dokku plugin:install https://github.com/dokku/dokku-letsencrypt.git letsencrypt
```

### 3. Register the deploy keys

```bash
# Your own key, so bin/bootstrap and every command in this runbook works
cat ~/.ssh/id_ed25519.pub | ssh root@NEW_HOST dokku ssh-keys:add admin

# The CI deploy key — the public half of the `production` environment secret DOKKU_SSH_PRIVATE_KEY
ssh root@NEW_HOST dokku ssh-keys:add github-actions < deploy_key.pub
```

### 4. Create the app and set the by-hand config vars

```bash
ssh dokku@NEW_HOST apps:create lease-manager
ssh dokku@NEW_HOST config:set lease-manager RAILS_MASTER_KEY=<key from the repository owner>
ssh dokku@NEW_HOST config:set lease-manager MAIL_FROM=<the Gmail address the app sends from>
```

These are the two vars nothing else sets — see [Config vars on the Dokku app](#config-vars-on-the-dokku-app).
`bin/bootstrap` sets everything else, and it **fails** on a missing `RAILS_MASTER_KEY` but only
**warns** on a missing `MAIL_FROM`. Set `MAIL_FROM` here rather than relying on noticing that warning
in the next step's output: the application boots and looks healthy without it, and the failure
surfaces later as payment reminders that Gmail rewrites or rejects.

### 5. Run the bootstrap script

`bin/bootstrap` in this repository is the authoritative first-time setup. It is idempotent, it never
overrides operator-owned runtime state such as a manual scale-up, and it is the single thing to run
whenever you suspect server-side drift.

```bash
DOKKU_HOST=dokku@NEW_HOST bin/bootstrap
```

It creates the app if it is missing; creates the `lease-manager-db` Postgres service and links it
(which is what sets `DATABASE_URL`); sets the domain and `APP_HOST`; **fails loudly if
`RAILS_MASTER_KEY` is missing**; scales `worker` to 1 if it is at 0; configures Let's Encrypt; and
installs the certificate auto-renew cron job.

### 6. First deploy

Either merge anything to `main` and let CI deploy it, or push by hand from a clone:

```bash
git remote add dokku dokku@NEW_HOST:lease-manager
git push dokku main:refs/heads/main --force
```

The `predeploy` task creates the schema on an empty database.

> **Watch the seed step.** `rails db:prepare` runs `db:seed` when it is the call that creates the
> database. `db/seeds.rb` refuses to seed when `RAILS_ENV=production` and returns immediately, so a
> production rebuild gets a schema and no rows. If you are restoring real data, that is what you
> want — restore it in the next step.

### 7. Restore the data

See [Database backup and restore](#database-backup-and-restore) below. **Read the warning at the top
of that section first:** if you are here because the old host is gone, there may be no dump to
restore, and the steps that follow will stand up a working application with an empty database.

### 8. Point DNS at the new host

In the [Cloudflare dashboard](https://dash.cloudflare.com) for `loonyb.in`, update the
`lease-manager` record to the new host's IP address. Do this **before** issuing the certificate:
Let's Encrypt validates the domain over HTTP (port 80) through the public hostname, so it must already
resolve to the new host. While the certificate is being issued, keep that challenge reachable: either
set the record to **DNS only** (grey cloud), or turn off "Always Use HTTPS" in Cloudflare until the
certificate exists. Once it is issued, restore the proxy and set SSL/TLS mode to **Full (strict)**.

### 9. Issue the certificate

Run `bin/bootstrap` a second time, now that DNS points at the new host. The first run skips
certificate issuance because Let's Encrypt cannot validate a domain for an app that has never
deployed, and a run made before step 8 would fail validation for the same reason.

```bash
DOKKU_HOST=dokku@NEW_HOST bin/bootstrap
```

### 10. Update the things that hold the old IP address

- The `DOKKU_HOST` and `DOKKU_HOST_KEY` repository variables — see
  [If the host moves](#if-the-host-moves). The workflow takes the address from `DOKKU_HOST`, so there
  is no host address to edit in `.github/workflows/deploy.yml`.
- Google OAuth: the authorised origin and redirect URI
  (`https://lease-manager.loonyb.in/auth/google_oauth2/callback`) are keyed to the domain, not the
  IP, so they only need attention if the domain changes.
- This file.

### 11. Verify

Run the release check the deploy workflow runs. It is safe against production at any time, and it
asks the questions that matter rather than just whether the process booted:

```bash
APP_URL=https://lease-manager.loonyb.in bin/verify-release
```

It checks that the application answers, that the database is reachable and migrated
(`/health/ready`), that the sign-in page renders, that the root path redirects, that the JSON API
refuses anonymous callers, and that a Solid Queue worker is alive (`/health/workers`). Run by hand
there is no deploy for the worker to be newer than, so that last check relaxes to "a worker is
alive" and says so. Exit status is 0 only when every check passed.

Then the host-side facts it cannot see:

```bash
ssh dokku@NEW_HOST ps:scale lease-manager                    # web: 1, worker: 1
ssh dokku@NEW_HOST ps:report lease-manager --deployed        # true
ssh dokku@NEW_HOST letsencrypt:list                          # certificate present, not expiring
ssh dokku@NEW_HOST config:get lease-manager MAIL_FROM        # set, and an address Gmail owns
```

Then log in through Google OAuth and open a lease — that exercises the master key, the database and
the B2 bucket in one go. `bin/verify-release` makes only unauthenticated requests, so nothing behind
the sign-in page is covered by it.

---

## Database backup and restore

> **There is no off-host backup of this database today.** The only copy of production data is the
> Postgres service running on the application host. If that host is lost, the data is lost with it.
> There is no automated dump, no off-site copy, and no restore that anyone has ever rehearsed.
>
> **Do not read the commands below as evidence that a backup exists.** They are how you would *take*
> one, by hand, right now. Establishing a scheduled off-host backup and rehearsing a restore end to
> end is open work: it needs production host access and a decision about where the backups go.
>
> This paragraph is the honest state of affairs as of 2026-09-11. Until that work is done, **the first
> thing to do in a data-loss incident is to establish whether any copy of the data exists at all** —
> do not assume one does.

### Take a dump now

```bash
ssh dokku@91.98.73.173 postgres:export lease-manager-db > lease-manager-$(date +%F).dump
```

`postgres:export` writes a `pg_dump` custom-format archive to stdout. Move it off the host
immediately.

### Restore into a service

```bash
# Into a fresh service on a rebuilt host
ssh dokku@NEW_HOST postgres:import lease-manager-db < lease-manager-2026-01-01.dump
```

Restore into an **empty** service. If the service already holds data, destroy and recreate it
(`postgres:destroy lease-manager-db`, `postgres:create lease-manager-db`, `postgres:link`) rather
than importing on top — importing over live data is not something to find out about mid-incident.

### After any restore

```bash
ssh dokku@NEW_HOST run lease-manager bundle exec rails db:migrate
ssh dokku@NEW_HOST ps:restart lease-manager
```

The dump carries the schema as of the moment it was taken; if the deployed code is newer, migrate.

### The Dokku Postgres plugin's own backup support

The plugin can push scheduled dumps to any S3-compatible bucket, which is the obvious fit here given
the app already uses Backblaze B2:

```bash
dokku postgres:backup-auth  lease-manager-db AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY \
                            eu-central-003 s3v4 https://s3.eu-central-003.backblazeb2.com
dokku postgres:backup-schedule lease-manager-db "0 3 * * *" BUCKET_NAME
dokku postgres:backup-set-encryption lease-manager-db PASSPHRASE
```

Use a **separate bucket and a separate application key** from the one the app uses for uploads — a
backup that a compromised application can delete is not a backup.

These commands are the shape the solution is expected to take. **None of them has been run.** Treat
them as a proposal, not as a record of configuration.

### Disaster recovery procedure — not yet written

The section that should live here is a tested recovery procedure: a backup schedule, a stated
recovery point and recovery time objective, and a restore that somebody has actually performed and
timed. **None of that exists yet**, and this file will not pretend otherwise — the previous version of
this document claimed automated daily backups with point-in-time recovery, which was false for the
entire life of the current deployment, and that claim is exactly the kind of thing that does its
damage mid-incident.

What does exist today:

- [Rebuilding from scratch](#rebuilding-from-scratch) above — verified against the repository, and
  enough to stand the application back up on a new host.
- The manual dump and restore commands above — correct, but nobody runs them on a schedule.

What is missing is everything about the *data*. That work (a scheduled off-host backup and a
rehearsed restore) is still open. Replace this subsection with the real thing when it
lands; do not soften it before then.

---

## Routine operations

All commands run over SSH against the Dokku host. `ssh dokku@91.98.73.173 <command>` is equivalent to
`dokku <command>` on the host itself.

```bash
# Logs
ssh dokku@91.98.73.173 logs lease-manager --tail
ssh dokku@91.98.73.173 logs lease-manager --ps worker --tail

# Rails console (be careful, this is production)
ssh -t dokku@91.98.73.173 run lease-manager bundle exec rails console

# One-off task
ssh dokku@91.98.73.173 run lease-manager bundle exec rails runner 'puts Invoice.count'

# Restart without redeploying
ssh dokku@91.98.73.173 ps:restart lease-manager

# What is deployed, and how it is configured
ssh dokku@91.98.73.173 ps:report lease-manager
ssh dokku@91.98.73.173 config:show lease-manager
ssh dokku@91.98.73.173 ports:list lease-manager
ssh dokku@91.98.73.173 domains:report lease-manager
```

`dokku run` starts a **new one-off container** from the deployed image. `dokku enter lease-manager
web` attaches to a running one.

### Rolling back

There is no `dokku rollback`. Options, best first:

1. **Revert on GitHub.** `git revert` the bad commit, open a PR, merge it. CI runs, the deploy
   workflow fires, production returns to the previous behaviour. This is the only route that keeps
   `main` and production in agreement — prefer it.

2. **Push the previous commit straight to the host.** Faster, and leaves `main` ahead of production
   until you reconcile it. Needs a key registered with `dokku ssh-keys:add`.

   ```bash
   git push dokku@91.98.73.173:lease-manager <good-sha>:refs/heads/main --force
   ```

   This rebuilds from source, so it is not instant, and the `predeploy` `db:prepare` runs again.

3. **Scale to zero** if the application is actively doing damage and you need it stopped:
   `ssh dokku@91.98.73.173 ps:scale lease-manager web=0 worker=0`. Users get an error page.
   Remember to scale back up.

**Migrations do not roll back with the code.** A revert of a commit that added a migration does not
undo the schema change; the reverted code then runs against the migrated schema. Reverting a
destructive migration is a manual, data-level job — think before merging one.

### Secret rotation

```bash
ssh dokku@91.98.73.173 config:set lease-manager RAILS_MASTER_KEY=<new key>
```

`config:set` restarts the app. Rotating the master key means re-encrypting
`config/credentials.yml.enc` in the repository with the new key and deploying that commit — the two
have to land together or the app cannot decrypt its credentials. Coordinate with the repository
owner; do not attempt it unattended.

To rotate the deploy key (`DOKKU_SSH_PRIVATE_KEY`), keep the old key working until the new one is
proven:

1. Generate a new key pair and add its public half to the host under a new name
   (`dokku ssh-keys:add <new-name> < key.pub`).
2. Replace the `production` environment secret
   (`gh secret set DOKKU_SSH_PRIVATE_KEY --env production`).
3. Confirm a deploy from `main` is green.
4. Only then remove the old key from the host (`dokku ssh-keys:remove <old-name>`).

---

## TLS and DNS

Two layers, and both have to be healthy:

1. **Cloudflare** serves `lease-manager.loonyb.in` to the public and terminates TLS at its edge.
2. **Dokku's nginx** terminates TLS at the origin using a Let's Encrypt certificate obtained by the
   `dokku-letsencrypt` plugin. Cloudflare validates this certificate when its SSL mode is
   Full (strict).

An expired origin certificate therefore takes the site down **even though Cloudflare's own edge
certificate is fine** — that is what caused the outage on 2026-07-09. The fix, and the reason
`bin/bootstrap` exists, is the plugin's renewal cron job:

```bash
ssh dokku@91.98.73.173 letsencrypt:list             # expiry dates per app
ssh dokku@91.98.73.173 letsencrypt:cron-job --add   # idempotent; installs the daily renew job
ssh dokku@91.98.73.173 letsencrypt:enable lease-manager   # force re-issue
```

Certificate issuance needs port 80 reachable from the internet for the ACME HTTP-01 challenge. If
Cloudflare proxying interferes with issuance, pause the proxy (grey cloud) for the duration.

The application trusts the proxy in front of it: `config.assume_ssl` and `config.force_ssl` are both
on by default in production, controlled by `FORCE_SSL`. The health check paths — `/up`,
`/health/ready` and `/health/workers`, listed in `config.x.health_check_paths` in
`config/application.rb` — are excluded from both the HTTPS redirect and host authorisation, so a
check that reaches the container directly over plain HTTP is answered rather than redirected or
refused with a 403.

**Cloudflare's SSL/TLS encryption mode must be Full (strict).** The origin redirects HTTP to HTTPS,
so if Cloudflare is set to "Flexible" it fetches the origin over HTTP, gets that redirect, hands it
back to the browser, and every URL on the site becomes an endless redirect loop. See
[Every URL redirects to itself](#troubleshooting) below — this has happened.

---

## Troubleshooting

**Every URL redirects to itself, and browsers report too many redirects.**
The whole site is unreachable, including `/up`. The response is a `301` whose `Location` is the
address that was just requested, with an explicit `:443`. This is the output seen during the
October–November 2026 incident, shown as an example of the symptom (the incident is resolved):

```bash
curl -sS -o /dev/null -D - https://lease-manager.loonyb.in/up
# HTTP/2 301
# location: https://lease-manager.loonyb.in:443/up
# server: cloudflare
```

Check the origin directly, bypassing Cloudflare. If it answers `200` over HTTPS and `301` over
HTTP, the application is healthy and the loop is most likely Cloudflare's (example responses):

```bash
curl --resolve lease-manager.loonyb.in:443:91.98.73.173 https://lease-manager.loonyb.in/up   # 200
curl --resolve lease-manager.loonyb.in:80:91.98.73.173  http://lease-manager.loonyb.in/up    # 301
```

**Cause, if the origin checks above pass:** Cloudflare's SSL/TLS encryption mode is probably
**Flexible**, so it fetches the origin over plain HTTP. The origin's nginx redirects HTTP to HTTPS,
Cloudflare returns that redirect to the browser, the browser comes back over HTTPS, and Cloudflare
fetches the origin over HTTP again — forever. That is how the 2026-10 outage started. It is now set
to Full (strict), so on a healthy site this is not the current state; confirm the effective mode in
the Cloudflare dashboard rather than assuming it.

UptimeRobot reported a 100-redirect chain as down, with "Connection Timeout" as the reason. A loop
back to the same URL is expected to fail the same way, but that has not been tested.

**Fix:** first verify the origin certificate. This request goes straight to the origin. curl exits
non-zero if the certificate chain, the hostname or the validity dates are wrong (exit code 60 means an
untrusted or expired certificate). curl does not treat a redirect as a failure, so the command also
checks that the app answers exactly 200 and prints the confirmation only then:

```bash
test "$(curl --resolve lease-manager.loonyb.in:443:91.98.73.173 -sS -o /dev/null \
  -w '%{http_code}' https://lease-manager.loonyb.in/up)" = 200 && echo "origin certificate OK"
```

If it prints `origin certificate OK`, set the mode to **Full (strict)** in the Cloudflare dashboard;
strict mode then works immediately. If it fails with a certificate error, renew the certificate first
(`letsencrypt:list` and `letsencrypt:auto-renew` on the host), or strict mode will fail with a 526.
Nothing needs deploying and no code changes.

This took the site down for 30 days, from 2026-10-02 to 2026-11-01. It is invisible from the host — every
Dokku check passes, the containers are healthy, and the application is serving correctly — so check
the edge before you touch the app.

**The site returns 502, but `ps:report` says the app is deployed and running.**
Check the port mapping against what the web process is actually listening on:

```bash
ssh dokku@91.98.73.173 ports:list lease-manager    # e.g. http:80:8080
ssh dokku@91.98.73.173 config:get lease-manager HTTP_PORT
```

Dokku takes the container-side port from the `Dockerfile`'s `EXPOSE`, which is `8080` here.
Thruster — the `web` process — listens on `HTTP_PORT`, which **defaults to 80**, not 8080. The two
must agree, so a working app has either `HTTP_PORT=8080` in its config or a port mapping that ends
in 80. Copy whichever arrangement the live host uses; a rebuild that gets this wrong looks perfectly
healthy and serves nothing.

**Invoices were not generated on the 1st.**
Check `ps:scale` for `worker: 0` first — see [What runs in production](#what-runs-in-production).
Then check `solid_queue_recurring_executions` and `solid_queue_failed_executions`.

**Deploy succeeded but the change is not live.**
The deploy workflow deploys `github.event.workflow_run.head_sha` — the commit CI tested, which may
not be the tip of `main` if merges raced. Check `ps:report lease-manager` for the deployed SHA.

**Deploy never ran after a merge.**
The deploy workflow only deploys when the CI run concluded `success` on `main`. Check the CI run,
not the deploy workflow. A CI **failure** on `main` opens a `deploy-failed` issue titled
**Lease Manager CI failed on main**, and the Deploy run for that commit shows only that alert job —
nothing was deployed. A CI run that was cancelled stays silent.

**The deploy job is red, but the change is live.**
The workflow's last step is `bin/verify-release`, which runs *after* the push — so the release is
already out when it fails. **Read a red job here as an alert about production, not as a failed
release**, and do not re-run it expecting it to deploy again.

The step names the check that failed, so start there rather than guessing. Failures of *every*
check with `301` mean the site is in the redirect loop described at the top of this section, not
that the application is broken. The worker check is the one that fails on an otherwise fine
release: it requires a Solid Queue worker started by *this* deploy, which catches a release whose
`worker` process never came up while the previous one is still heartbeating.

A red deploy job opens a `deploy-failed` issue assigned to the repository owner — see
[When a deploy fails](#when-a-deploy-fails).

**`Blocked hosts` error in the logs.**
`APP_HOST` is unset or does not match the domain being requested. `bin/bootstrap` fixes it.

**The app boots but cannot decrypt credentials.**
`RAILS_MASTER_KEY` is missing or wrong. Only the repository owner can supply it.

---

## Known gaps

Recorded here so a reader is not misled by omission:

- **No scheduled off-host database backup, and no rehearsed restore.** The largest gap here, and the
  only one that can lose data outright. Still open work. See
  [Disaster recovery procedure — not yet written](#disaster-recovery-procedure--not-yet-written).
- **Fast detection has untested corners.** Only the outside monitor checks every few minutes. It
  reported a 100-redirect chain as down, but a loop back to the same URL is untested, its recovery
  email is untested, and it would not notice a `200` with the wrong content. The GitHub check can
  catch a wrong-content `200` or a same-URL loop, but only hours later; it does not check that
  UptimeRobot's emails are delivered. See [Uptime monitoring](#uptime-monitoring).
- **The outside monitor's own failure is silent.** Nothing tells us if it stops, and the free tier
  can be reduced without notice.
- **The fast check does not watch the worker.** `/health/ready` does not cover the `worker` process,
  so a stopped worker is caught only by the GitHub check, hours later.
- **No warning before the certificate expires.** An expired certificate shows up only as failed
  checks once it has expired.
- **One recipient, no escalation.** Both alerts go to one person, by email and GitHub notification.
  There is no on-call rotation and no second contact.
- **Nothing behind the login is checked.** The public checks prove that the site answers, not that
  it works — see [What none of this catches](README.md#what-none-of-this-catches).

Those gaps are what [Uptime monitoring](#uptime-monitoring) still leaves open, and they have been
paid for once already: on 2026-10-02 the deploy verification reported the site returning `301` on
all six checks, in red, and the site stayed down until 2026-11-01, when someone looked. The
application does report its own exceptions to Sentry when `SENTRY_DSN` is set, which covers errors
raised by code that runs — but an outage in front of the application raises nothing, so Sentry
stays silent through it.
- **Stale Google Cloud repository variables are still set** — `GCP_PROJECT_ID`, `GCP_REGION`,
  `CICD_SERVICE_ACCOUNT` and `WIF_PROVIDER`, all dated 2026-03-23, left behind by the migration off
  Cloud Run. No workflow reads them. They are harmless but misleading to anyone reading the
  repository settings; delete them, and check whether the Google Cloud project and its service
  account are still live and still billing.
- **`RAILS_MASTER_KEY` exists in exactly one place** outside the repository owner's own copy: the
  Dokku config for this app.
- **The live values of `HTTP_PORT` and the port mapping are not recorded in this repository** — they
  can only be read off the running host. Capture them here the next time someone has host access.
