# Configuration

tocsin is configured by a folder of TOML files and nothing else. Every `*.toml` file under the folder is read, including subfolders, in sorted path order, and the files are merged into one configuration. Split them however suits you: one file per team, per service, or per kind of thing. [`examples/config/`](../examples/config/) is a complete working example.

```sh
tocsin config check --config /etc/tocsin           # validate; exit 2 on any error
tocsin config check --config /etc/tocsin --json    # the same, as one JSON document
tocsin config show --config /etc/tocsin --json     # the merged result, secrets redacted
tocsin config schema > tocsin.schema.json          # the JSON Schema for one file
```

`--config` defaults to `/etc/tocsin` for every command, `tocsin serve` included. `tocsin serve` loads the same folder and refuses to start (exit 2) if it does not validate, then [reloads it](#reloading) as it changes. A folder with no `*.toml` file is an error (exit 2), not an empty configuration.

Hidden files and folders (names starting with `.`) are skipped. A symlinked file is read; a symlinked folder is not followed.

## Editor support

`tocsin config schema` prints a JSON Schema (draft 7) describing one file. The repository commits it as [`schema/tocsin.schema.json`](../schema/tocsin.schema.json). Point your editor at it with a directive on the first line of each file, which [taplo](https://taplo.tamasfe.dev/) and the Even Better TOML extension for VS Code read:

```toml
#:schema ./tocsin.schema.json
```

The path is relative to the file. The schema checks the shape of each file: field names, types, enums and formats. Rules that span files, such as references between ids, are only checked by `tocsin config check`.

## Errors

`tocsin config check` reports every problem it finds rather than stopping at the first, each located by file, 1-based line and 1-based column (counted in characters):

```text
error: configuration in /etc/tocsin has 2 errors
/etc/tocsin/checks.toml:5:1: unknown field `intervall`, expected one of `id`, `name`, `component`, `type`, `target`, `interval`, `timeout`, `confirm`, `http`, `dns`, `tls`, `tcp`, `assert`, `link` (check[0].intervall)
  hint: did you mean `interval`?
/etc/tocsin/checks.toml:9:13: unknown component `apj` (check[1].component)
  hint: did you mean `api`?
```

With `--json`, success is `{"ok": true, "files": [...], "counts": {...}, "warnings": [...]}`, and failure (exit 2) is:

```json
{"error": {"kind": "invalid_input", "message": "configuration in /etc/tocsin has 2 errors",
           "errors": [{"file": "/etc/tocsin/checks.toml", "line": 5, "column": 1,
                       "path": "check[0].intervall", "message": "...", "hint": "did you mean `interval`?"}]}}
```

Every error has all six keys; `line`, `column`, `path` and `hint` are `null` when unknown. `path` names the value in the file's data, such as `check[2].assert[0].latency_ms`, where `check[2]` is the third `[[check]]` in that file.

Each `[[check]]`, `[[component]]` and other item is read on its own, so one broken item does not hide problems in the others. Within one item, a value that cannot be read at all (an unknown field, a wrong type, a bad duration) is reported, and that item's other rules are not checked until it is fixed.

A file with a TOML syntax error, or one that cannot be read or is not UTF-8, is reported and otherwise skipped. The ids it defines are then unknown, so unknown references are not reported until it is fixed, rather than reporting every reference to an id in it.

### Warnings

A warning is printed after a valid configuration and does not change the exit code. Today the only warnings are about Slack connections: a notifier naming a [`connection`](alerting.md#slack) that is not connected, or that Slack revoked, and a notifier naming one without `[slack]`. To find them, `config check` reads the database in `[server] data_dir`, or in `--data <dir>`, opening it read-only; a database that does not exist yet means nothing is connected. A connection is made on the admin page of a running server, so its absence cannot be an error.

## Reloading

`tocsin serve` reloads the folder by itself half a second after the last change to a `*.toml` file or a subfolder in it, and at once on SIGHUP (`systemctl reload tocsin`). Changes to hidden files, such as an editor's swap files, are ignored. A Kubernetes `ConfigMap` mounted as the folder reloads when Kubernetes swaps in a new version. If the folder cannot be watched, the log says so and only SIGHUP reloads it.

A reload reads and validates the whole folder exactly as startup does, and either takes all of it or none of it:

- **A configuration that validates** goes in at once. Checks and heartbeats it adds start; ones it removes stop; ones it changes restart with their state, so a down check stays down and its outage stays open. Unchanged ones keep running untouched. Notifiers, routes, components, projects, tokens, `[page]` and everything else served over HTTP take effect for the next request. Every result already recorded stays in history, removed checks' included.
- **A configuration that does not validate changes nothing**: the last good one keeps running, and the reason shows in four places: the log (`configuration reload failed`, with every error), the metrics `tocsin_config_reload_success` (0) and `tocsin_config_last_error_timestamp`, `GET /api/v1/config/status`, and `tocsin config status`. An `${ENV:...}` naming a variable that is not set is an invalid configuration like any other.
- **`[server]`** is read only at startup: it names the socket, the database and the node the history belongs to. A reload keeps the running `[server]` and logs a warning if the files say something else; restart to apply it. The environment is likewise read once, so a new secret needs a restart.

Removing something that is alerting ends it rather than leaving it open:

- **A removed check or heartbeat** with an open outage has the outage withdrawn: ended at the reload and recorded as `ending: "withdrawn"` in the read API ([api.md](api.md)). Every notifier that heard it fire gets its resolve, with the same identity, labels and annotations plus `ended_by = "config"`, titled `[ENDED]` and saying it was not seen to recover. An alert still ringing (a Pushover emergency) is cancelled.
- **A removed notifier** has its open alerts ended the same way, and their resolves are sent through it, with the configuration it had before the reload, before tocsin lets it go. A notifier removed while tocsin was stopped cannot be sent through: its alerts' resolves fail, each logged at `error` and counted in `tocsin_alerts_abandoned_total` ([alerting.md](alerting.md)).
- **A changed route** applies to outages opened from then on; an alert already firing keeps the notifiers it fired on.

The same happens at startup, for whatever the configuration dropped while tocsin was stopped.

```sh
tocsin config status --json    # exit 0 if the last reload succeeded, 1 if it failed
```

```json
{"loaded_at": "2026-10-23T09:12:03.120Z", "last_attempt_at": "2026-10-23T09:40:51.007Z", "ok": false,
 "errors": [{"file": "/etc/tocsin/tokens.toml", "line": 4, "column": 10, "path": "token[0].secret",
             "message": "environment variable `DEPLOY_TOKEN` is not set",
             "hint": "set DEPLOY_TOKEN in the environment tocsin runs in"}]}
```

`loaded_at` is when the running configuration was read; `last_attempt_at` is the latest reload, successful or not; `errors` has the shape `tocsin config check --json` reports. `tocsin config status` asks a running server (`--url` or `TOCSIN_URL`) and needs a token with `status:read` (`--token` or `TOCSIN_TOKEN`), as does the endpoint: the errors name files and environment variables.

## Conventions

- **Ids** are slugs: lowercase letters, digits and hyphens, starting with a letter or digit (`^[a-z0-9][a-z0-9-]*$`). An id is unique among items of its kind across every file: a check and a component may share the id `api`, but two components may not, and neither may a check and a heartbeat (see [heartbeats](heartbeats.md)). A duplicate is reported with the location of the first definition.
- **References** name an id defined in any file. An unknown id is an error, with the nearest defined id as a hint.
- **Durations** are strings of number-and-unit parts: `500ms`, `30s`, `5m`, `1h30m`, `1d`.
- **Unknown fields are errors**, so a misspelled setting never silently does nothing.
- **`[server]` and `[page]`** may each appear in only one file. Every other table is an array of tables (`[[check]]`, not `[check]`) and may appear in any number of files.

## Secrets

Fields marked **secret** below take only an environment reference, never the value itself:

```toml
webhook_url = "${ENV:TOCSIN_SLACK_WEBHOOK_URL}"
```

- A secret field holding anything else is an error, and the error does not repeat what was written, in case it was a pasted credential.
- An unset or empty variable is an error naming the variable.
- `${ENV:...}` anywhere other than a secret field is an error: it is never expanded there.
- A reference is the whole value: `"Bearer ${ENV:API_TOKEN}"` is an error, and `API_TOKEN` holds `Bearer ...` instead.
- `tocsin config show` and every log print secrets as `<redacted from ${ENV:NAME}>`.

Fields marked **may be secret** take either a value written in the file or an environment reference.

## `[server]`

| Key | Type | Default | |
|-----|------|---------|-|
| `listen` | `"ip:port"` | `"127.0.0.1:8080"` | Address the web server listens on: an IP address, not a hostname, such as `"0.0.0.0:8080"` or `"[::]:8080"`. |
| `public_url` | URL | none | Where people reach the status page; used in links and emails. `http://` or `https://`. Required when `[server.auth]` is on. |
| `node_id` | string | the hostname | This node's name in every result it records. No whitespace. `--node <id>` or `TOCSIN_NODE_ID` wins over it. Once any [`[[node]]`](#node) is listed, it must be given, here or by those, as one of them. |
| `data_dir` | path | none | Folder for the SQLite database. A relative path is relative to the config folder. `tocsin serve --data` overrides it; one of the two is required. |
| `retention_days` | integer | `90` | Whole UTC days of raw check results kept before today; daily rollups are kept forever. At least 1. See [storage.md](storage.md#retention). |
| `max_concurrent_checks` | integer | `64` | Most probes running at once across all checks; the rest wait for a slot. At least 1. See [engine.md](engine.md#scheduling). |
| `node_key` | **secret** | none | This node's private key, which signs what it pushes to other [nodes](#node), as `tocsin node keygen` prints it. Required when this node's `push_to` names any node. Its public key must be in this node's `public_keys`, or the server will not start: a key copied to the wrong host fails there, naming the node it runs as and the key's public half, never the key. |
| `max_silence` | duration | `"24h"` | The furthest ahead a [silence](alerting.md#silences) may expire when it is made. Not zero. Nothing extends a silence, so a longer one is a new one. |

### `[server.email]`

Required, with all three keys, once any notifier has `type = "email"` or `[subscribers]` is present. Subscriber email uses the same sender and server.

| Key | Type | |
|-----|------|-|
| `from` | address | The From address, as `status@example.com` or `Example Status <status@example.com>`. |
| `reply_to` | address | The Reply-To address: a mailbox a person reads. |
| `smtp_url` | secret | `smtp://user:password@host:587` or `smtps://...`; any other scheme is an error. |

Every email tocsin sends can be answered. An address whose local part contains `noreply` or `donotreply` is rejected in either field, ignoring case, `+tags` and `-`, `_` or `.` separators: `No.Reply+alerts@`, `no-reply-status@` and `alerts-noreply@` are all rejected.

### `[server.auth]`

Turns on the admin page at `/admin/` by naming the proxy that signs people
in. Without it, or with `mode = "none"`, `/admin/` does not exist. Setup and
the threat model are in [admin.md](admin.md).

| Key | Type | Default | |
|-----|------|---------|-|
| `mode` | `none`, `cloudflare_access`, `trusted_header` | `"none"` | How tocsin learns who is asking. |
| `team_domain` | string | | `cloudflare_access`, required: the Zero Trust team, as `example` or `example.cloudflareaccess.com`. |
| `audience` | string | | `cloudflare_access`, required: the Access application's AUD tag. |
| `header` | header name | `"X-Forwarded-Email"` | `trusted_header`: the header holding the email address. |
| `trusted_proxies` | list of CIDRs | | `trusted_header`, required: the networks the proxy connects from, such as `["10.0.0.5/32", "fd00::/64"]`. The header is believed only when the TCP peer is inside one; `X-Forwarded-For` is never read. |
| `allowed_emails` | list of addresses | everyone | Addresses allowed in, ignoring case. |
| `allowed_domains` | list of domains | everyone | Domains allowed in, matched exactly: `example.com` does not admit `team.example.com`. |

With both allow-lists empty, everyone the proxy vouches for is allowed;
otherwise an address must be on `allowed_emails` or at a domain on
`allowed_domains`. A key that does not apply to the chosen `mode` is an
error, so a forgotten `mode` line cannot leave the page silently off.

`cloudflare_access` checks the token Access signs, never the
`Cf-Access-Authenticated-User-Email` header: anything that reaches tocsin
without passing through Access could send that header.

Any `mode` other than `none` requires `[server] public_url`: the admin
forms are accepted only from its origin (scheme, host and port), never by
comparing against the request's `Host`.

## `[page]`

How the public status page looks; what it shows is in
[status-page.md](status-page.md).

| Key | Type | Default | |
|-----|------|---------|-|
| `title` | string | `"Status"` | The page title. |
| `description` | string | none | A line under the title. |
| `homepage_url` | URL | none | Where the logo and title link to. |
| `groups` | list of group ids | definition order | The order groups are shown in. Groups not listed follow in the order they are defined. |
| `components` | list of component ids | definition order | The order components are shown in within their group. |
| `timezone` | IANA name | `"UTC"` | The time zone the page shows times in. The uptime bars' days are UTC days regardless. |
| `accent` | hex colour | `"#0b5cad"` | The colour of links, buttons and maintenance in the light scheme, such as `"#7a1fa2"` or `"#06c"`. It must reach 4.5:1 against the light page background `#f6f8fa` and surface `#ffffff`. |
| `accent_dark` | hex colour | derived | The accent in the dark scheme. It must reach 4.5:1 against the dark background `#0d1117` and surface `#161b22`. Left out, it is `accent` itself if that reads in the dark, else `accent` mixed toward white in steps of 1/32 until it does. Without `accent`, the default is `"#4493f8"`. |
| `[page.logo]` | table | none | `url`, a path on this site, and `alt`, its text. |
| `[[page.link]]` | tables | none | `name` and `url`: links in the page's header, such as the main site or a support address. |

```toml
[page]
title = "Example status"
description = "Live status of the Example API and website."
homepage_url = "https://example.com"
groups = ["edge", "core"]
components = ["web", "api"]
timezone = "Europe/Berlin"
accent = "#7a1fa2"

[page.logo]
url = "/brand/logo.svg"
alt = "Example"

[[page.link]]
name = "Support"
url = "mailto:support@example.com"
```

Each id in `groups` and `components` must name a `[[group]]` or
`[[component]]`, once. The logo must be a path on this site, served by the
proxy in front of tocsin: the page's content security policy loads images
from its own origin only, so a URL on another host would not show.

One colour cannot read on both a light and a dark background (it would
need to be dark enough for the one and light enough for the other), so
the accent has a value per scheme and `accent_dark` defaults to a lighter
shade of `accent`. A colour under 4.5:1, the WCAG AA contrast for text,
fails `tocsin config check` at its line, with the figure and the
background it fell short against. The text on an accent-coloured button
stays white in the light scheme and the page background in the dark, so
it reads at the same ratio. The accent reaches the page as a small
stylesheet at `/theme/<hash>/accent.css`, because the page's content
security policy allows no inline style.

## `[[group]]` and `[[component]]`

Components are what the status page shows, each with a health state. Groups are headings that collect them.

| Key | Type | |
|-----|------|-|
| `id` | id | Required. |
| `name` | string | Required. Display name. |
| `description` | string | Optional. |
| `group` | group id | Components only: the group it is shown under. |
| `rule` | `"worst"` or `"majority"` | Components only. How its checks combine into its health: the worst check (the default), or the worst state more than half of them are in or beyond. See [engine.md](engine.md#component-status). |
| `public` | bool | Components only. Default `true`. With `false` the component, its checks and heartbeats, their outages and its timeline are left off the status page, the subscribe page, `/llms.txt` and every unauthenticated API read; a `status:read` token and the [internal board](admin.md#the-internal-board) see it under its group. A group with no public component is not shown. No incident or maintenance may name it; a `[[project]]` may. See [api.md](api.md#public-and-internal-checks). |

## `[[check]]`

A probe run on an interval.

| Key | Type | Default | |
|-----|------|---------|-|
| `id` | id | | Required. Unique across checks and heartbeats. |
| `name` | string | the id | Display name. |
| `component` | component id | none | The component whose state this check sets. |
| `type` | `http`, `tcp`, `dns`, `icmp`, `tls` | | Required. |
| `target` | string | | Required. See below. |
| `interval` | duration | `"60s"` | Time between probes. At least `1s`. |
| `timeout` | duration | `"10s"` | Must be shorter than `interval`. |
| `confirm` | integer | `1` | Consecutive results needed before the state changes. At least 1. |
| `class` | string | `"production"` | What kind of probe this is: `production`, `test`, `drill` or `canary`. Its alerts carry it as the `class` label. See [`alerting.md`](alerting.md#probe-classes). |
| `topology_node` | string | none | The node this check watches in a map of the estate, such as `operations-01` or `operations-01/job:backup`. Its alerts carry it as the `topology_node` label. See [`[topology]`](#topology). |
| `labels` | table of strings | `{}` | Labels its alerts carry, for a receiver to route on. See [`[alerting]`](#alerting). |
| `annotations` | table of strings | `{}` | Annotations its alerts carry, such as a ticket or a runbook. See [`[alerting]`](#alerting). |

`target` by type:

| `type` | `target` | Example |
|--------|----------|---------|
| `http` | an `http://` or `https://` URL | `"https://api.example.com/health"` |
| `tcp` | `host:port` | `"db.example.com:5432"`, `"[2001:db8::1]:443"` |
| `tls` | `host` or `host:port` (default 443) | `"api.example.com"` |
| `dns` | a domain name | `"example.com"` |
| `icmp` | a host or IP address | `"192.0.2.1"` |

Type-specific settings go in a table named after the type; each is optional and only allowed on checks of that type.

`[check.http]`:

| Key | Default | |
|-----|---------|-|
| `method` | `"GET"` | `GET`, `HEAD`, `POST`, `PUT`, `PATCH`, `DELETE` or `OPTIONS`. |
| `follow_redirects` | `false` | Follow 3xx responses. |
| `headers` | `{}` | Request headers, as a table. Each value **may be secret**. Loading rejects a name that is not an HTTP header name, and a value, a secret's included, that holds a control character such as a newline or a character outside ASCII; a secret's value is never shown, only its variable. |
| `body` | none | Request body. **May be secret.** |
| `verify_certificate` | `true` | Treat a certificate that does not verify as a failed probe (`down`). With `false` the request goes ahead and the certificate is still reported, so `chain_valid` and `hostname_valid` assertions can judge it. |
| `server_name` | none | The hostname for SNI, the `Host` header and the certificate check, when it differs from the target host. The connection still goes to the target host's address. |
| `bearer_token` | none | Sent as `Authorization: Bearer <token>`. **Secret.** |
| `basic_auth` | none | `{ username = "...", password = "${ENV:...}" }`, sent as HTTP basic authentication. `username` **may be secret**; `password` is **secret**. Give `bearer_token` or `basic_auth`, not both. |
| `max_body` | `"64KiB"` | The most of the response body read, as a whole number of `B`, `KiB` or `MiB`, such as `"512KiB"`. At most `"8MiB"`; more, or `"0B"`, is a configuration error. |

An `http` probe reads at most `max_body` of the response body; assertions see that much, and the result says when the body was cut. A `json` assertion needs the whole document, so raise `max_body` for a large one, such as a status page's `components.json`. Proxy environment variables are ignored: a probe measures the target, not a proxy.

`[check.dns]`: `record_type` (`A` by default; also `AAAA`, `CNAME`, `MX`, `NS`, `TXT`, `SRV`, `CAA`) and `resolver`, an IP address as `ip`, `ip:port` or `[ipv6]:port` (the system resolver by default; a hostname is an error). Each probe asks once, with no cache and without the hosts file, and the target is a complete name: no search domains are tried.

`[check.tls]`: `server_name`, the SNI hostname to send, and to check the certificate against, when it differs from the target host.

`[check.tcp]`: `send`, text to write once connected, such as `"PING\r\n"`. The reply, or the server's greeting when nothing is sent, is read only when a `banner` assertion asks for it; see [probes](probes.md#tcp-banners).

### Assertions: `[[check.assert]]`

Each assertion holds exactly one condition. If it fails, the check is `down`, or `degraded` with `on_fail = "degraded"`. A check's health is the worst of its failing assertions: `up` when every one passes, `down` when any failing one is `down`, `degraded` otherwise. A probe that cannot complete (a timeout, a refused connection, a failed lookup, a certificate that does not verify) is `down` whatever its assertions say.

```toml
[[check.assert]]
status = [200, 204]

[[check.assert]]
latency_ms = { lt = 800 }
on_fail = "degraded"

[[check.assert]]
json = { path = "$.status", eq = "ok" }
```

| Condition | Applies to | Form |
|-----------|-----------|------|
| `status` | http | A list of acceptable status codes, 100 to 599. |
| `latency_ms` | every type | Bounds: any of `lt`, `lte`, `gt`, `gte`, `eq`; every bound given must hold. |
| `json` | http | `path` plus exactly one of `eq`, `ne` (any value), `exists` (bool), `contains` (string). |
| `body` | http | Exactly one of `contains`, `not_contains`, `regex`. |
| `header` | http | `name` plus exactly one of `eq`, `contains`, `exists`. Names match without regard to case. |
| `certificate_days_remaining` | http (https only), tls | Bounds, as `latency_ms`. |
| `hostname_valid` | http (https only), tls | `true` or `false`: whether the certificate names the host. |
| `chain_valid` | http (https only), tls | `true` or `false`: whether the chain verifies against the system's roots and is in date. |
| `records` | dns | Exactly one of `contains` (one returned record equals this) and `eq` (a list: the returned records are exactly these, in any order). IP addresses compare in canonical form, and names without the trailing dot. CNAME, MX, NS and SRV records ignore case; TXT and CAA text does not. |
| `banner` | tcp | Exactly one of `contains`, `not_contains`, `regex`, matched against the reply. |

`regex` is [Rust `regex` syntax](https://docs.rs/regex/latest/regex/#syntax) and matches anywhere unless anchored with `^` and `$`. Patterns, like JSON paths, are checked when the configuration loads.

A JSON `path` is an [RFC 9535](https://www.rfc-editor.org/rfc/rfc9535) JSONPath: `$.checks[0].status`, or with a filter, `$.components[?@.name=='API'].status`. The assertion compares the first node the path selects, so a filter that matches one item reads like gjson's `components.#(name=="API").status`. A path that selects nothing fails every matcher except `exists = false`. RFC 9535 dot notation takes only names that start with a letter or `_` and hold letters, digits and `_`; any other name needs bracket notation, `$['x-request-id']`, and loading says so.

```toml
# An Atlassian Statuspage component, as vendor status pages publish them.
[[check.assert]]
json = { path = "$.components[?@.name=='API Requests'].status", eq = "operational" }
on_fail = "degraded"
```

A check with no assertions gets implicit ones, reported with `"implicit": true`: an `http` response's status must be 2xx or 3xx, a `dns` answer's response code must be `NOERROR`, and a `tls` certificate must have a valid chain and name the host. `tcp` and `icmp` checks with no assertions pass when the probe completes.

### Links: `[[check.link]]` and `[[heartbeat.link]]`

Named links to where an operator looks next, such as a dashboard, logs or a runbook, shown with the check or heartbeat on the internal board. Each needs both keys:

| Key | Type | |
|-----|------|-|
| `name` | string | Required, not blank. The link text. |
| `url` | URL | Required. An absolute `http://` or `https://` URL. |

```toml
[[check.link]]
name = "Runbook"
url = "https://wiki.example.com/runbooks/api"
```

## `[[heartbeat]]`

A ping tocsin expects to receive, such as a cron job reporting in. Pings arrive through the write API with a token that has the `heartbeat` scope; [`heartbeats.md`](heartbeats.md) has the endpoint and the deadline rules.

| Key | Type | Default | |
|-----|------|---------|-|
| `id` | id | | Required. Unique across checks and heartbeats. |
| `name` | string | the id | |
| `component` | component id | none | The component whose state this heartbeat sets. |
| `interval` | duration | | Required. How often a ping is expected. At least `1s`. |
| `grace` | duration | `"60s"` | How late a ping may be before the heartbeat is down: it is missed once `interval + grace` passes after its last result. |
| `class` | string | `"production"` | As on a [check](#check). |
| `topology_node` | string | none | As on a [check](#check). |
| `labels` | table of strings | `{}` | As on a [check](#check). |
| `annotations` | table of strings | `{}` | As on a [check](#check). |

A heartbeat takes `[[heartbeat.link]]` tables, the same as [check links](#links-checklink-and-heartbeatlink).

`interval + grace` must be at most half of `[server] retention_days`, so retention never deletes the result a deadline runs from; see [`heartbeats.md`](heartbeats.md#configuration).

## `[[project]]`

Something whose releases and deploys the release log records. CI pushes them; tocsin never polls.

| Key | Type | |
|-----|------|-|
| `id` | id | Required. |
| `name` | string | Required. |
| `description` | string | Optional. |
| `url` | URL | Optional. The homepage or repository. |
| `components` | list of component ids | Optional. The components this project's deploys belong to: a timeline filtered to one of them shows them. |
| `public` | bool | Default `true`. Whether `/releases`, its feeds and the read API without a token show its releases and deploys. A non-public project's releases are seen only with a `status:read` token or on `/admin/timeline`. See [releases.md](releases.md). |

## `[[notifier]]`

A destination for operator alerts. `type` names the service, and its settings go in the table of the same name:

```toml
[[notifier]]
id = "ops-slack"
type = "slack"

[notifier.slack]
webhook_url = "${ENV:TOCSIN_SLACK_WEBHOOK_URL}"
```

Every notifier has an `id`, an optional display `name`, and a `type`.

| `type` | Settings |
|--------|----------|
| `slack` | `connection`, a channel connected on `/admin/slack` (needs [`[slack]`](#slack)), or `webhook_url` (secret), one you made yourself; exactly one of the two |
| `pushover` | `user_key` (secret), `api_token` (secret), and the priorities `down_priority` (default 1), `degraded_priority` (0) and `resolved_priority` (0), each -2 to 2. 2 is an emergency, repeated until acknowledged, and cancelled when the alert resolves or drops to a priority below 2. Optional `quiet_hours`: `start` and `end` (`HH:MM`, 24-hour), `timezone` (an IANA name) and `priority` (-2 to 1, default -1); inside that daily window no message goes out above `priority` ([alerting.md](alerting.md#notifiers)). |
| `email` | `to`: a list of addresses. Sender settings come from `[server.email]`; `smtp_url` is `smtps://` for TLS, or `smtp://`, which requires STARTTLS unless it ends `?tls=none`. |
| `ntfy` | `url` (the topic URL), `token` (secret, optional) |
| `discord` | `webhook_url` (secret) |
| `telegram` | `bot_token` (secret), `chat_id` |
| `webhook` | `url`, `signing_secret` (secret, required: each body is signed with HMAC-SHA256; generate one with `openssl rand -hex 32`), `bearer_token` (secret, optional) |
| `alertmanager` | `url` (the Alertmanager base URL), `bearer_token` (secret, optional) |

`max_in_flight` (default 2, at least 1) is the most deliveries the notifier sends at once; the rest wait their turn.

The settings table for the notifier's type is required, and a table for any other type is an error. What each type sends, and how to verify a webhook's signature, is in [alerting.md](alerting.md). `tocsin notify test <id>` sends a notifier a test alert and its resolve.

## `[[route]]`

Sends alerts matching its filters to its notifiers. An empty filter matches everything.

| Key | Type | Default | |
|-----|------|---------|-|
| `id` | id | | Required. |
| `notifiers` | notifier ids | | Required, at least one. |
| `components` | component ids | `[]` | Only alerts for these components. |
| `groups` | group ids | `[]` | Only alerts for components in these groups. |
| `checks` | check ids | `[]` | Only alerts for these checks. |
| `heartbeats` | heartbeat ids, `node:<node>` or `upstream:<node>` | `[]` | Only alerts for these heartbeats. `node:<node>` and `upstream:<node>` are the ones a node keeps for a node that pushes to it and for one it pushes to ([heartbeats.md](heartbeats.md#node-liveness)). |
| `notify_on` | `degraded` or `down` | `down` | The least severe state that alerts. |
| `repeat` | duration | `"4h"` | Re-send while the alert is still firing. At least `"1m"`, or `"0s"` to never repeat. |

When several routes send one alert to the same notifier, it is sent once and repeats on the shortest of their intervals. Every alert is resolved; there is no `resolve` key, and a route that sets one is an error.

## `[alerting]`

The labels and annotations every check and heartbeat must carry. A receiver such as Alertmanager routes on labels, and a check that leaves one out or misspells a value is routed by default without anyone noticing; declared here, the same mistake fails `tocsin config check`, and a [reload](#reloading) that makes it keeps the last good configuration. At most one file may hold `[alerting]`. Without it, no label or annotation is required and any value goes, but the name and non-empty rules at the end of this section still apply.

Each `[alerting.labels.<name>]` or `[alerting.annotations.<name>]` table covers one name:

| Key | Type | Default | |
|-----|------|---------|-|
| `required` | boolean | `false` | Every check and heartbeat must set it. |
| `values` | strings | `[]` | The values it may take, matched exactly. Empty allows any value. |

```toml
[alerting.labels.page_class]
required = true
values = ["page", "digest"]

[alerting.labels.team]            # optional, any value

[alerting.annotations.ticket]
required = true

[[check]]
id = "api"
type = "http"
target = "https://api.example.com/health"
labels = { page_class = "page", team = "web" }
annotations = { ticket = "OPS-12" }
```

Names the contract does not cover are allowed and unchecked. Whether or not `[alerting]` is declared, a label or annotation name must be letters, digits and underscores, not starting with a digit or `__`, as Alertmanager requires; its value may not be empty; and it may not be a name tocsin sets itself: the labels `alertname`, `node`, `subject_kind`, `subject_id`, `class` (set the check's or heartbeat's [`class`](alerting.md#probe-classes) instead) and `topology_node` (set its [`topology_node`](#topology) instead), and the annotations `summary`, `description`, `health`, `name`, `component`, `component_name`, `tocsin_test` and `ended_by`. [`alerting.md`](alerting.md) shows where each notifier puts them. An alert keeps the labels and annotations it opened with until it resolves, so a reload that changes them takes effect from the next alert.

## `[topology]`

The node ids a `topology_node` may name. A `topology_node` names the node a check or heartbeat watches in a map of the estate, so a receiver can group alerts by what broke rather than by host names that drift. It is lowercase letters and digits in runs joined by single `-`, `.`, `_`, `/` or `:`, at most 128 characters. Without `[topology]` any well-formed id is allowed; with it, an id it does not list fails `tocsin config check`, with a suggestion when one is close, and a [reload](#reloading) that adds one keeps the last good configuration. At most one file may hold `[topology]`.

| Key | Type | Default | |
|-----|------|---------|-|
| `nodes` | strings | `[]` | Every node id a `topology_node` may name. |

```toml
# topology.toml, generated from the estate's map
[topology]
nodes = ["operations-01", "operations-01/job:backup", "production-01"]
```

The list is usually generated from the map into a file of its own in the configuration folder, so a node added to the map is allowed from the next reload. `topology_node` is one of tocsin's own labels, so `[alerting]` cannot require it or limit its values; `[topology]` is how its values are checked.

## `[[node]]`

The servers that make up one tocsin, for when it runs on more than one host. Without any, a single server is named by `[server] node_id`, defaulting to its hostname, as before. Once one is listed, every server must be told which it is, by `--node <id>` (on `serve`, `probe run`, `notify test`, `slack setup`, `config check` and `config show`), `TOCSIN_NODE_ID`, or `[server] node_id`, in that order; a node id it would take from the hostname, one that is not a well-formed id, or one not listed fails `tocsin config check`, with a suggestion when one is close. A [reload](#reloading) is checked as the same node the server started as.

| Key | Type | Default | |
|-----|------|---------|-|
| `id` | id | required | The node's id: lowercase letters, digits and `-`, unique among nodes across every file. A retired id is never reused. |
| `url` | URL | none | Where other nodes reach this one to push to it. `http://` or `https://`. Omit it for a node that only pushes; required on any node another node's `push_to` names. |
| `public_keys` | strings | `[]` | The public halves of this node's keys, `ed25519:` and 44 characters of base64, as `tocsin node keygen` prints them. Safe to commit. A push is accepted when any of them verifies it, so list the old and the new key while rotating, then drop the old. No key may be listed under two nodes. |
| `push_to` | node ids | `[]` | The nodes this one pushes its results to. Not itself, not a retired node, and each with a `url`. A node that pushes needs [`[server] node_key`](#server). |
| `retired` | boolean | `false` | The node no longer runs. Its id and history stay; no server may run as it, and nothing may push to it or name it in `[federation]`. |
| `keep_store` | store id | none | The one store, 32 lowercase hex digits as `GET /api/v1/federation/nodes` lists it, whose pushes this node is taken from. Every other store of the node is retired, what it has open withdrawn, and its pushes refused with 403; the kept store is active again even after a newer one replaced it or the node was conflicted, with the outages that replacement withdrew reopened. Not with `retired`. |

```toml
[[node]]
id = "operations-01"
url = "https://tocsin-operations-01.example.com"
public_keys = ["ed25519:INynTZPXvdmWItw9MOz3jik6ZZhKg7HSIJE7pzLgnss="]

[[node]]
id = "replication-03"
public_keys = ["ed25519:tapdopNJLANrwWdogCAa+pqNDh0fdoUjFSnBcLZXgrk="]
push_to = ["operations-01"]

[federation]
default_nodes = ["operations-01"]
```

Each node makes its own key pair with `tocsin node keygen`: the public key goes under its `[[node]]`, and the private key into the secret store its host reads `[server] node_key` from, such as `TOCSIN_NODE_KEY`. A push is signed over the sending node's id, the store it comes from and its body, so one node's key cannot speak for another. Each node pushes its own rows to the nodes in its `push_to`, signed with that key.

Naming nodes explicitly keeps the id from changing under a server when its host is renamed. A single server named by its hostname warns at startup when its database holds outages still open under another node id, naming each node and what is out on it: those were opened before a rename, and nothing will end them until `node_id` is set back to the old name.

## `[federation]`

How the [nodes](#node) share the work. Required once any `[[node]]` is listed, and an error without one. At most one file may hold `[federation]`.

| Key | Type | Default | |
|-----|------|---------|-|
| `default_nodes` | node ids | required | The nodes a check runs on unless it names its own. At least one; none retired, none listed twice. |
| `push_interval` | duration | `"15s"` | How often each node pushes to the nodes in its `push_to`, with nothing new if need be, so the push doubles as a heartbeat. Not zero. |
| `grace` | duration | `"60s"` | How long past `push_interval` a node may go unheard before the nodes it pushes to count it down. |
| `alert_order` | node ids | `[]` | The nodes that alert for outages other nodes report, in order: a node alerts only while every node ahead of it is down. A node left out of a non-empty list that pushes to one of them leaves its own checks and configured heartbeats to them. None retired, none listed twice. |

## `[subscribers]`

Turns on email subscriptions from the public page: a sign-up form, double
opt-in, and an email for each incident, update and release a subscriber
chose. Without the table, `/` shows no form and every subscriber page and
API route is a 404. It requires `[server] public_url` and a complete
`[server.email]`. How it works is in [subscribers.md](subscribers.md).

| Key | Type | Default | |
|-----|------|---------|-|
| `signups_per_ip` | integer | `10` | Sign-ups one client address may make per `rate_window`; past it, 429 with `Retry-After`. At least 1. |
| `signups_per_email` | integer | `3` | Sign-ups for one email address per `rate_window`, from anywhere. At least 1. |
| `rate_window` | duration | `"1h"` | The window both limits count over. At least `"1m"`. |
| `confirm_within` | duration | `"2d"` | How long a confirmation link works, from `"10m"` to `"30d"`. |
| `client_ip_header` | header name | none | The header a proxy puts the client's address in, such as `CF-Connecting-IP`. Believed only from `trusted_proxies`. |
| `trusted_proxies` | list of CIDRs | `[]` | The networks the proxy connects from. Required with `client_ip_header`. |

`[subscribers.turnstile]`, optional, puts a Cloudflare Turnstile challenge
on sign-up: `site_key` and `secret_key` (secret), both required. See
[subscribers.md](subscribers.md#cloudflare-turnstile).

The table is read at startup; a reload that changes it keeps the running
one and logs a warning.

## `[slack]`

Your own Slack app, which lets admins connect alert channels on
`/admin/slack` and, with `[subscribers]`, visitors add Slack beside email.
`tocsin slack setup` prints the link that creates the app with its
manifest filled in; [alerting.md](alerting.md#connecting-a-channel-by-signing-in)
walks through it.

| Key | Type | Default | |
|-----|------|---------|-|
| `client_id` | secret | | Required. The app's Client ID. |
| `client_secret` | secret | | Required. The app's Client Secret. |
| `app_name` | string | the page title | The app's name in the manifest `tocsin slack setup` prints, 1 to 35 characters. |

It requires an `https` `[server] public_url`, and either `[server.auth]`
or `[subscribers]`, so someone can connect a channel. Like `[server]`, it
is read at startup.

## `[telemetry.otlp]`

Pushes the checks' metrics to an OpenTelemetry collector over OTLP.
Without the table nothing is exported, whatever the `OTEL_*` variables
say; with it, even empty, each key it leaves out comes from those
variables. How it works, and which source wins, is in
[metrics.md](metrics.md#opentelemetry).

| Key | Type | Default | |
|-----|------|---------|-|
| `endpoint` | URL | `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT`, `OTEL_EXPORTER_OTLP_ENDPOINT`, then `http://localhost:4318` | The collector's base URL; over `http/protobuf` the metrics go to its `/v1/metrics`. |
| `protocol` | `http/protobuf` or `grpc` | `OTEL_EXPORTER_OTLP_METRICS_PROTOCOL`, `OTEL_EXPORTER_OTLP_PROTOCOL`, then `http/protobuf` | `grpc` needs a build with the `grpc` feature. |
| `headers` | table of strings (secret) | `{}` | Sent with each export, added to `OTEL_EXPORTER_OTLP_HEADERS` and `OTEL_EXPORTER_OTLP_METRICS_HEADERS`. Never logged. |
| `interval` | duration | `OTEL_METRIC_EXPORT_INTERVAL`, then `"60s"` | How often to send. At least `"1s"`. |
| `timeout` | duration | the `OTEL_EXPORTER_OTLP_*TIMEOUT` variables, then `"10s"` or `interval` if shorter | How long one export may take; no longer than `interval`. |
| `resource` | table of strings | `{}` | Resource attributes, winning over `OTEL_RESOURCE_ATTRIBUTES`. `service.version` and `service.instance.id` are tocsin's own and are an error here. |

The table is read at startup; a reload that changes it keeps the running
exporter and logs a warning.

## `[[token]]`

A bearer token for the API: writing incidents, releases and heartbeats, and reading what is not public.

| Key | Type | |
|-----|------|-|
| `id` | id | Required. Logged with each write. |
| `secret` | secret | Required. Two tokens may not resolve to the same value; the error names both tokens, never the value. |
| `scopes` | list of `heartbeat`, `incident`, `incident:draft`, `release`, `silence`, `status:read`, `subscribers:admin` | Required, at least one. `incident:draft` writes [draft incidents](incidents.md#drafts) only and can never publish one: give it to an agent. `release` publishes releases and stamps deploys; `silence` makes, reads and ends [silences](alerting.md#silences); `subscribers:admin` lists and removes [subscribers](subscribers.md#for-operators); `status:read` reads what the public cannot: non-public components, checks and heartbeats on one or on no component, non-public projects' releases and deploys, check targets, raw check results, and [the reload status](#reloading). See [api.md](api.md#who-sees-what). |
| `description` | string | Optional. Who or what uses the token. |
