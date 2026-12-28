# ARTEX module (V9)

`./setup.sh --only artex` (or tick **ARTEX platform** in the wizard) prepares Docker and then runs
`artex-ctl install`, which does everything below. `artex-ctl` is installed to `~/.local/bin` and is
also the tool you use afterwards, so the installer and you run the same code.

| Your note | What the module does | Status |
|---|---|---|
| Build ARTEX | Docker from Debian's own archive (`docker.io` + Compose v2 + buildx; no third-party apt source, no `curl | sh`); clones `BaaRai/ARTEX`; creates `.env` (random DB password and runner token, never printed); builds panel, runner, worker, egress-proxy | mock-tested only |
| Build and give access to tools | Extended worker image `artex-worker-ext:local` (FROM the hardened `artex-worker:local`): nuclei + pinned templates, httpx, subfinder, katana, dalfox, sqlmap, dnsx, alterx, shuffledns, gobuster, assetfinder, waybackurls, kerbrute, cero (amd64 only), commix, smuggler, masscan, sslscan, hydra, medusa, hashcat, john(+data), impacket, arjun, scoutsuite, wpscan, plus the archive/inspection utilities (zip, unzip, 7z, file, xxd, binutils, whois, openssl, python requests/yaml/bs4). `ARTEX_WORKER_IMAGE` is switched to it **only after the build succeeds**. nmap/ffuf/curl/jq/git/dig/adb/frida come from ARTEX's own worker | **Live-built on your VM (V9.0.5, 28 min 49 s) and `artex-ctl verify` found every listed tool present.** Not yet exercised inside a real task. Budget ~30 min for the first build; `artex-ctl` now prints a progress line every 30 s |
| nmap, ghidra | `nmap` inside the worker is **not** stock nmap: it is ARTEX's own stand-in (`cmd/artex-nmap`) that does a TCP-connect scan through the task's egress proxy and nothing else (`-sV`, NSE scripts and raw-packet scans are refused by design, see "Limits you will meet" below). **Ghidra** is ARTEX's own sidecar overlay (`docker-compose.ghidra.yml`, pinned digest, internal network, amd64 only) enabled through `COMPOSE_FILE` in `.env`; the seven `ghidra_*` worker tools need no MCP | mock-tested only |
| Browser for all agents/workers | `ARTEX_SHARED_BROWSER=true`: ARTEX's panel-hosted shared browser (live view and operator take-over), the supported route under `ARTEX_SANDBOX=required`. Every navigation is still checked against the task's egress policy | mock-tested only |
| Skills | Inserts `agent_skill_visibility` rows for **all** agents for every built-in skill whose prerequisites are provisioned (below). `ON CONFLICT DO NOTHING`: a skill you switched off is never switched back on | mock-tested, and the SQL was also **executed against a real PostgreSQL 16 loaded with ARTEX's own `db/schema.sql`** (four seeded test agents): 15 skills x 4 agents inserted, a second run added nothing. ARTEX's own startup seeding and the running panel were not part of that test |
| MCP servers | Runner profile file + compose override for the `rea` reverse-engineering MCP (image built from ARTEX's `Dockerfile.mcp-rea`), the server registered and bound to all agents | mock-tested only |
| CVE / NVD / Exploit-DB lookups | A **task template** ("Authorised assessment + CVE/Exploit-DB lookups") that carries four egress allow rules; you pick it under *Tasks -> New task*. Details in the section below. `artex-allow-reference-domains` does the same for a task that already exists | SQL **executed against real PostgreSQL 16 + ARTEX's real schema** (idempotent, rules accepted by the table's CHECK constraints). ARTEX actually applying the template to a new task, and the egress proxy honouring the rules: **not live-tested** |
| Agents can be called | Provisioning prints every agent with its role and `enabled/DISABLED` state (read-only; agents you disabled stay disabled). Agents still need an LLM provider/key set in the web UI | n/a |

## Skills enabled vs. left off (on purpose)

Enabled: `ai-app-security android-device android-surface api-recon api-security codeaudit
finding-evidence greybox-source homoglyph nuclei-scan patch-diff third-party-code-review`,
plus `ghidra edr-bypass-re` when the Ghidra sidecar is on and `rea` when the REA MCP is on.

Left off, because enabling them would advertise tools that do not exist and send agents down dead ends:
`bbot-recon` (bbot not installed), `scopesentry` (needs an external ScopeSentry service),
`gsc-sast` (needs a GSC MCP), `playwright-cli` (needs Node + Playwright in the worker; browsing is
provided by the shared browser instead). Override with `WSM_ARTEX_SKILLS=all` (then `artex-ctl provision`).

## Worker tool additions (V9.0.4, against cyberstrikeus/bolt's list)

Added to `Dockerfile.worker-ext` the same way as the original six tools: pinned versions,
SHA-256 (release binaries) or commit-verified (git clones) fetches. Two items on Bolt's list
are deliberately **not** here:

* **`run_command`** (Bolt's "run any shell command" MCP tool): workers already run Bash directly
  inside the existing sandbox (`--cap-drop ALL`, read-only, Task Scope network limits). An
  unrestricted-shell MCP tool on top would only add a second, *unscoped* way to do what the
  worker already does scoped.
* **rustscan**: would need a new Rust toolchain build stage. Every other `FROM` in ARTEX's
  Dockerfiles, and in `Dockerfile.worker-ext`, pins its base image by `sha256` digest; Docker
  Hub's registry API was not reachable from the sandbox that built this release, so no `rust:*`
  digest could be verified before shipping it. Left out rather than pinned on trust — masscan
  (below) and the worker's own TCP-connect nmap already cover port discovery. Say if you still
  want it; it can be added once a digest is verified from an environment that can reach Docker Hub.

Two things worth knowing before you rely on these:

* **masscan needs `CAP_NET_RAW`** for SYN scanning. The worker runs `--cap-drop ALL`, non-root,
  by design (`CONTRACT.md §4`) — unchanged here. masscan installs but is very likely to fail at
  runtime with a permission error inside this sandbox. It is included because it was asked for;
  it is not expected to work as a worker tool unless the sandbox's capabilities change.
* **hashcat is CPU-only** in a per-task worker container — no GPU passthrough. Functional, slow.

One package is not reproducibly pinned: **wpscan** installs via `gem install wpscan` with
whatever is current at build time — `rubygems.org` was not reachable from the sandbox that wrote
this file, so no version/hash could be checked in advance. Pin it yourself
(`gem install wpscan -v X.Y.Z` in your own override) if you want that reproducible too.

`crtsh` and `http-headers-analyze` are small original scripts (crt.sh certificate-transparency
lookup; common security-header check) written for this project, not ported from Bolt — Bolt's
own plugin source was not read, by design (see the repository-vetting note in this project's
history).

**Live status of these additions.** The V9.0.5 build ran to completion on your VM and `artex-ctl verify`
reported every tool below as present in the worker (`dnsx alterx shuffledns gobuster commix smuggler
masscan sslscan hydra medusa hashcat john wpscan crtsh http-headers-analyze arjun scout
secretsdump.py`). That proves the binaries exist and start. It does **not** prove they work against a
target from inside a task: masscan is expected to fail on `CAP_NET_RAW`, and wpscan's version is whatever
`gem` resolved on build day (3.8.28 in your build). `assetfinder`, `waybackurls`, `kerbrute` and `cero`
are amd64-only and are not in the verify list; check them by hand with
`sudo docker run --rm --entrypoint sh artex-worker-ext:local -c 'command -v assetfinder waybackurls kerbrute cero'`.

**Not added: `searchsploit` / a local Exploit-DB copy.** It was not on Bolt's list. ARTEX does recognise
`searchsploit` if it is present (it is in the tool-availability list in `agent/tool_availability.go`), so
adding the `exploitdb` package to `Dockerfile.worker-ext` would be picked up without further wiring. That
is a ~30 min image rebuild and is left for you to ask for.

## Reference-lookup task template (V9.1.0)

**The problem.** A worker has no network route of its own. Every connection goes through that task's egress
proxy, which allows only the operator-approved Task Scope plus the task's own allow rules. So an agent
that tries `cve.mitre.org` gets `egress denied: domain "cve.mitre.org" is not in task scope`, and
approving the *tool call* does not change that ("target-gate approval only clears the tool gate and does
not widen worker egress"). ARTEX has no global "always allow these sites" switch, on purpose.

**What this installs.** One task template, *Authorised assessment + CVE/Exploit-DB lookups*, with four
enabled `allow` / `domain_suffix` rules: `cve.mitre.org`, `nvd.nist.gov`, `exploit-db.com`,
`raw.githubusercontent.com`. It is inserted by `artex-ctl provision` (so by `install` and `update`) with
`ON CONFLICT DO NOTHING`.

**How you use it, for every task where you want lookups:**

1. In the panel: **Tasks -> New task**, and pick the template from the template control at the top of the form.
2. It fills in description, goal and the four intercept rules. **Edit the description and goal** (the goal
   starts with `[EDIT BEFORE RUNNING ...]`) and add your target as usual. Leave the four rules in place.
3. Approve the Task Scope for your target as you always do. The template adds reference sites only; it
   never authorises a target.

A template is a preset you choose, not a setting that applies itself: a task created without it gets no
reference sites. That is the design, not a gap.

**Behaviour you should know about**

* It is installed **once**. If you rename or delete it, `provision`/`update` do not bring it back
  (a marker in `~/.local/state/artex-ctl/` records the first install). `artex-ctl template` reinstalls it
  on request. `artex-ctl verify` reports whether it is present (a WARN, not a failure, if it is gone).
* `raw.githubusercontent.com` is the broad one: it serves arbitrary public GitHub content, so an agent that
  may fetch it can pull in any file on GitHub, and text it fetches reaches the model (prompt-injection
  surface). It is included because your agent asked for it during a CVE lookup. Remove it by setting
  `REF_DOMAINS=cve.mitre.org nvd.nist.gov exploit-db.com` in `~/.config/artex-ctl/config`
  and running `artex-ctl template` (the existing template is left as is; delete it in the panel first
  to get the new list). `REF_TEMPLATE=0` (or `WSM_ARTEX_REF_TEMPLATE=0` at install) turns it off.
* **Existing task:** `artex-allow-reference-domains <task_id>` adds the same rules through ARTEX's API
  (asks for your ARTEX login in a hidden prompt, or use `ARTEX_API_TOKEN`; nothing is stored or printed).
  ARTEX builds a task's allowlist when its sandbox starts, so a rule added to a task that is **already
  running** may not apply until a new task; that was not verified. Check with the task's egress view or
  `GET /api/tasks/<id>/egress` (`allow_rule_count` should be 4, `domains` should list them).
* The template SQL is additive and runs in its own transaction after skill provisioning, so a schema
  mismatch in a future ARTEX version cannot undo or block the skills/MCP step; you get a warning and can
  create the template by hand (Tasks -> template manager) with the same four rules.

## Limits you will meet (seen live, by ARTEX's design)

* **`nmap -sV`, `--script ...`, `-sS/-sU/-sn/-O/-A` are refused**: the message is
  `option -sV is not supported by the task-proxy scan`. The worker has no raw sockets and no route except
  the egress proxy, so ARTEX replaces nmap with a connect-scan that asks the proxy to open one TCP
  connection per port. Supported: `-sT -Pn -n -6 -p <ports> -oN <file> -oX <file> --open --reason -v -d
  -T<0-5> --max-rate <n> --max-retries <n> --unprivileged`. There is no setting that turns `-sV` on. Do not
  run `/usr/bin/nmap` instead: with no route its "filtered" results are meaningless. For versions and
  banners use the tools that are proxy-aware (httpx, nuclei, curl, sslscan, ...).
* **Reference sites are blocked unless the task allows them** (previous section).
* **masscan** (SYN scanning) needs `CAP_NET_RAW`, which workers do not have, and cannot work for the same
  reason nmap is a connect-scan. It is installed because Bolt lists it.

## What you will see before the first task (all by ARTEX's design, not faults)

Verified by reading the ARTEX source (`docs/MCP-CONTAINERS.md`, `server/sharedbrowser.go`, `db/aimlapi_mcp.go`):

* **MCP `rea` shows "no tools found" / inactive.** With `ARTEX_SANDBOX=required` a stdio MCP runs in its own container *per task*, so the panel cannot list its tools without a task ("Global Refresh cannot discover task-local tools without a task; tools are discovered on the first task run"). The profile file, the image and the DB row are what this installer provides; check them with `artex-ctl verify`.
* **MCP `aimlapi`, `scopesentry`, `browser` are off.** They are upstream preset rows that ship disabled. `aimlapi` is a hosted third-party service that needs your own API key; `scopesentry` needs an external ScopeSentry server; the stdio `browser` preset is skipped in sandbox-required mode because the shared browser replaces it. Leave them off unless you have the service.
* **Browser page: "task browser proxy: ARTEX_SANDBOX=required requires a task-scoped browser proxy".** The Start button on that page has no task, and in required mode ARTEX refuses to launch a browser without a task-scoped egress proxy (that is the Task Scope gate working). The shared browser starts when an agent uses it inside a task; then the live view and **Take over** appear on that page.
* **"Running headless" notice.** Headless is the default and fine for agent browsing and for Take over (CAPTCHAs, codes). Headed mode (`ARTEX_BROWSER_HEADED=true`) additionally needs an X display reachable by the panel container (an X-socket mount or an Xvfb + noVNC sidecar); setting the variable alone in Docker has none and the panel would fail at start, so this installer does not enable it.

First real test: add an LLM provider key in the web UI, then create a task against a target you own, approve its Task Scope, and give it a browsing and a Ghidra/REA job.

## What this does NOT change

ARTEX's authorisation boundary is untouched: agents get network egress only through an
**operator-approved Task Scope** per task. The installer cannot and does not grant "unrestricted
internet for every task". Tasks without an approved scope still deny all egress.

## Day to day

```
artex-ctl status | logs | up | down | restart
artex-ctl setup-token     # one-time first-run token, printed to YOUR terminal on request
artex-ctl verify          # images, services, every worker tool, skills; exit 1 on failure
artex-ctl provision       # re-run skill/MCP visibility + first-time task template (idempotent)
artex-ctl template        # (re)install the CVE/Exploit-DB task template
artex-allow-reference-domains <task_id>   # add those allow rules to an existing task (API; asks for your login)
artex-ctl update          # shows incoming commits, asks, fast-forwards, rebuilds, verifies
artex-ctl worker-ext --force   # rebuild the extended worker after an upstream worker rebuild
```

Docker is used through `sudo` (password prompt); you are **not** added to the `docker` group unless
you set `WSM_ARTEX_DOCKER_GROUP=1` (root-equivalent).

## Options (environment, read at install time; saved in `~/.config/artex-ctl/config`)

`WSM_ARTEX_DIR` (default `~/Security-Research/Frameworks/ARTEX`), `WSM_ARTEX_REF` (pin a ref; blocks `update`),
`WSM_ARTEX_GHIDRA`, `WSM_ARTEX_WORKER_EXT`, `WSM_ARTEX_SHARED_BROWSER`, `WSM_ARTEX_MCP_REA` (each `0`/`1`),
`WSM_ARTEX_REF_TEMPLATE` (`0`/`1`, the task template), `WSM_ARTEX_SKILLS` (`ready`|`all`), `WSM_ARTEX_DOCKER_GROUP`.
Advanced, config file only: `REF_DOMAINS` (space-separated reference sites for the template).
Example, lighter install: `WSM_ARTEX_MCP_REA=0 WSM_ARTEX_GHIDRA=0 bash setup.sh --only artex`.

## Upgrading from V9.0.x

Run `./setup.sh --only artex` again. It reinstalls `artex-ctl` **and** the worker Dockerfile together,
runs `artex-ctl install` (images already present are not rebuilt) and installs the template. If you only
copy a new `artex-ctl` by hand, remember the worker Dockerfile is read from
`~/.local/share/artex-ctl/Dockerfile.worker-ext`, not from next to the script: replacing only the script
leaves the old Dockerfile in use (this caused a silent "successful" 7-second build on your VM). `artex-ctl
worker-ext` now prints which Dockerfile and checksum it is using. This release did not change the
Dockerfile, so a manual route is: copy `artex-ctl` and `artex-allow-reference-domains` to `~/.local/bin`,
then run `artex-ctl template`.

## Requirements and known limits

* About **20 GiB free under /var/lib** (checked before anything is installed) and **8 GiB RAM** advised
  (workers 2 GiB each; Ghidra sidecar up to 4 GiB).
* Upstream is single-maintainer and fast-moving. The source audit in this project covered commit
  `b4d6886125283135393e7ba99a40e28f6dcadcff`; the module clones the **current** default branch.
  Pin with `WSM_ARTEX_REF=b4d6886125283135393e7ba99a40e28f6dcadcff` if you want exactly that.
* Through some VPN exits (e.g. Mullvad) `proxy.golang.org` answers **403** and the Go layer fails; Go only
  falls back on 404/410. `artex-ctl` detects this in the build log and says so; switch relay and rerun.
* The runner "context deadline exceeded" seen on the previous VM was never root-caused. If it
  returns on the rebuilt VM, `artex-ctl logs artex-runner` is the first place to look.
* If ARTEX changes its database schema, the provisioning SQL runs in one transaction and rolls back
  untouched; set skill/MCP visibility in the web UI instead.
