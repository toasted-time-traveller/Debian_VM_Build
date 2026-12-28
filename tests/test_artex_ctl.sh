#!/usr/bin/env bash
# MOCK test of artex-ctl: a fake `docker`/`curl` on PATH and a fixture ARTEX checkout.
# Proves the script's own logic (env/COMPOSE_FILE handling, SQL generation, gating,
# failure paths, secret hygiene). It does NOT prove that real Docker builds or the
# real ARTEX database accept it; that needs a live run (tests/VM-TEST-PLAN V9 section).
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
CTL="$ROOT/engine/assets/artex/artex-ctl"
fix="$(mktemp -d)"; trap 'rm -rf -- "$fix"' EXIT
export HOME="$fix/home" XDG_CONFIG_HOME="$fix/home/.config" XDG_STATE_HOME="$fix/home/.local/state" XDG_DATA_HOME="$fix/home/.local/share"
export FIX="$fix"
mkdir -p "$HOME" "$fix/bin"
fail() { echo "[FAIL] $*" >&2; exit 1; }

# ---- fake docker / curl --------------------------------------------------
cat > "$fix/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$FIX/docker.log"
case "$1" in
  info) exit 0;;
  image) [[ $2 == inspect ]] && grep -qx -- "$3" "$FIX/images" 2>/dev/null; exit $?;;
  build)
    [[ -e $FIX/fail_build ]] && { echo 'go: github.com/x/y: 403 Forbidden' >&2; echo 'https://proxy.golang.org/x' >&2; exit 1; }
    while (($#)); do [[ $1 == -t ]] && { shift; echo "$1" >> "$FIX/images"; }; shift; done; exit 0;;
  run)
    args=("$@"); tools=(); seen=0
    for a in "${args[@]}"; do [[ $seen == 1 ]] && tools+=("$a"); [[ $a == _ ]] && seen=1; done
    for t in "${tools[@]}"; do if grep -qx -- "$t" "$FIX/missing" 2>/dev/null; then echo "missing $t"; else echo "present $t"; fi; done
    echo 'nuclei-version: Nuclei Engine Version: v3.11.1'; exit 0;;
  compose)
    shift
    case "$1" in
      logs) if [[ -n ${FAKE_ARTEX_LOG:-} ]]; then cat "$FAKE_ARTEX_LOG"; fi; exit 0;;
      build|up|restart|down) exit 0;;
      ps)
        if [[ $* == *'{{.Health}}'* ]]; then echo healthy
        else printf 'postgres\nartex\nartex-runner\nghidra\n'; fi; exit 0;;
      exec)
        in="$(cat)"; printf '%s\n----\n' "$in" >> "$FIX/psql.in"
        if [[ $in == *'count(*) FROM agents;'* && $in != *BEGIN* ]]; then echo 5; exit 0; fi
        if [[ $in == *'INSERT INTO task_templates'* ]]; then
          [[ -e $FIX/fail_template ]] && { echo 'ERROR:  relation "task_templates" does not exist' >&2; exit 1; }
          if [[ -e $FIX/template_exists ]]; then printf 'template_added=0\ntemplate_present=1\n'; else printf 'template_added=1\ntemplate_present=1\n'; : > "$FIX/template_exists"; fi
          exit 0; fi
        if [[ $in == *"'template=' ||"* ]]; then if [[ -e $FIX/template_exists ]]; then echo template=1; else echo template=0; fi; exit 0; fi
        if [[ $in == *BEGIN* ]]; then printf 'skills_added=3\nskills_visible=14\nagent=pentest:assistant:enabled\nagent=worker:worker:enabled\n'; exit 0; fi
        printf 'skills_visible=14\nagents=5\n'; exit 0;;
    esac;;
esac
exit 0
EOF
printf '#!/bin/sh\necho 200\n' > "$fix/bin/curl"
chmod +x "$fix/bin/docker" "$fix/bin/curl"
export PATH="$fix/bin:$PATH"

# ---- fixture ARTEX checkout ----------------------------------------------
art="$fix/ARTEX"; mkdir -p "$art"
cat > "$art/docker-compose.yml" <<'EOF'
services: {}
EOF
echo 'services: {}' > "$art/docker-compose.ghidra.yml"
cat > "$art/.env.example" <<'EOF'
POSTGRES_USER=artex
POSTGRES_PASSWORD=change-me-placeholder
ARTEX_RUNNER_TOKEN=
ARTEX_BIND_ADDR=127.0.0.1
# ARTEX_SHARED_BROWSER=true
EOF
for s in ai-app-security android-device android-surface api-recon api-security codeaudit finding-evidence greybox-source homoglyph nuclei-scan patch-diff third-party-code-review ghidra edr-bypass-re rea bbot-recon scopesentry gsc-sast playwright-cli; do
  mkdir -p "$art/skills/$s"; echo "---
name: $s
---" > "$art/skills/$s/SKILL.md"
done
# Isolate from any system/global git config (commit signing hooks etc.).
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
git -C "$art" init -q && git -C "$art" add -A && git -C "$art" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
mkdir -p "$XDG_CONFIG_HOME/artex-ctl" "$XDG_DATA_HOME/artex-ctl"
cp "$ROOT/engine/assets/artex/Dockerfile.worker-ext" "$XDG_DATA_HOME/artex-ctl/"
write_cfg() { # extra lines...
  { echo "ARTEX_DIR=$art"; echo "ASSETS_DIR=$XDG_DATA_HOME/artex-ctl"; printf '%s\n' "$@"; } > "$XDG_CONFIG_HOME/artex-ctl/config"
}
ctl() { bash "$CTL" "$@"; }
envval() { grep -E "^$1=" "$art/.env" | tail -n1 | cut -d= -f2-; }

# 1. configure: creates .env safely, never prints secrets, gates worker image on existence
write_cfg
out="$(ctl configure 2>&1)"
[[ -f $art/.env ]] || fail '.env not created'
[[ $(stat -c %a "$art/.env") == 600 ]] || fail '.env is not mode 600'
pw="$(envval POSTGRES_PASSWORD)"; tok="$(envval ARTEX_RUNNER_TOKEN)"
[[ $pw =~ ^[0-9a-f]{64}$ && $pw != change-me* ]] || fail 'postgres password not generated'
[[ $tok =~ ^[0-9a-f]{64}$ ]] || fail 'runner token not generated'
[[ $out != *"$pw"* && $out != *"$tok"* ]] || fail 'configure printed a secret'
[[ $(envval COMPOSE_FILE) == docker-compose.yml:docker-compose.ghidra.yml:docker-compose.workstation.yml ]] || fail "COMPOSE_FILE=$(envval COMPOSE_FILE)"
[[ $(envval ARTEX_SHARED_BROWSER) == true ]] || fail 'shared browser not enabled'
[[ -z $(envval ARTEX_WORKER_IMAGE) ]] || fail 'worker image set before it exists'
[[ -f $art/docker-compose.workstation.yml && -f $XDG_CONFIG_HOME/artex-ctl/mcp-profiles.json ]] || fail 'MCP override/profile missing'
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d['rea']['command']=='/usr/local/bin/rea-task' and d['rea']['args']==['mcp']" "$XDG_CONFIG_HOME/artex-ctl/mcp-profiles.json" || fail 'bad MCP profile JSON'
grep -q "ARTEX_MCP_PROFILES_FILE: /etc/artex/mcp-profiles.json" "$art/docker-compose.workstation.yml" || fail 'override lacks profile env'
[[ $(stat -c %a "$XDG_CONFIG_HOME/artex-ctl/mcp-profiles.json") == 644 ]] || fail 'MCP profile must be world-readable (runner uid differs)'
echo '[PASS] configure: secrets generated, mode 600, nothing secret printed, overlays + MCP files written'

# 2. COMPOSE_FILE keeps foreign entries and is idempotent
sed -i 's|^COMPOSE_FILE=.*|COMPOSE_FILE=docker-compose.yml:docker-compose.desktop.yml|' "$art/.env"
ctl configure >/dev/null 2>&1; first="$(envval COMPOSE_FILE)"; ctl configure >/dev/null 2>&1
[[ $first == *docker-compose.desktop.yml* && $first == *ghidra* ]] || fail "foreign overlay lost: $first"
[[ $(envval COMPOSE_FILE) == "$first" ]] || fail 'COMPOSE_FILE not idempotent'
[[ $(grep -c '^COMPOSE_FILE=' "$art/.env") == 1 ]] || fail 'duplicate COMPOSE_FILE lines'
pw2="$(envval POSTGRES_PASSWORD)"; [[ $pw2 == "$pw" ]] || fail 'existing password was overwritten'
echo '[PASS] COMPOSE_FILE merge preserves foreign overlays, no duplicates, existing secrets untouched'

# 3. options remove overlays
write_cfg GHIDRA=0 MCP_REA=0
ctl configure >/dev/null 2>&1
[[ $(envval COMPOSE_FILE) != *ghidra* && $(envval COMPOSE_FILE) != *workstation* ]] || fail "overlays not removed: $(envval COMPOSE_FILE)"
write_cfg
echo '[PASS] GHIDRA=0 / MCP_REA=0 drop their overlays'

# 4. unsafe env values and bad config are refused, .env unchanged
before="$(sha256sum "$art/.env")"
# shellcheck disable=SC1090
if (source "$CTL"; load_config; env_set ARTEX_X '$(touch /tmp/pwned)') >/dev/null 2>&1; then fail 'unsafe env value accepted'; fi
[[ $(sha256sum "$art/.env") == "$before" ]] || fail '.env changed by a refused write'
[[ ! -e /tmp/pwned ]] || fail 'command substitution executed'
write_cfg GHIDRA=2
if ctl configure >/dev/null 2>&1; then fail 'invalid GHIDRA flag accepted'; fi
write_cfg
echo '[PASS] unsafe values / invalid flags refused without side effects'

# 5. provision SQL: gating by option, never deletes or updates
# shellcheck disable=SC1090
sql() { (source "$CTL"; load_config; build_provision_sql) 2>"$fix/sql.err"; }
ready="$(sql)"
for s in nuclei-scan api-recon ghidra edr-bypass-re rea third-party-code-review; do grep -q "('$s')" <<<"$ready" || fail "ready SQL lacks $s"; done
for s in bbot-recon scopesentry gsc-sast playwright-cli; do ! grep -q "('$s')" <<<"$ready" || fail "ready SQL enables $s without its prerequisite"; done
! grep -Eiq '\b(DELETE|UPDATE|DROP|TRUNCATE)\b' <<<"$ready" || fail 'provision SQL contains a destructive statement'
grep -q 'ON CONFLICT (agent_id, skill_name) DO NOTHING' <<<"$ready" || fail 'skill insert can overwrite user choices'
grep -q "mcp_servers" <<<"$ready" && grep -q "'rea'" <<<"$ready" || fail 'rea MCP not registered'
write_cfg GHIDRA=0 MCP_REA=0
nogh="$(sql)"; ! grep -q "('ghidra')" <<<"$nogh" && ! grep -q "('rea')" <<<"$nogh" && ! grep -q mcp_servers <<<"$nogh" || fail 'prereq-gated skills still enabled'
write_cfg SKILLS=all
all="$(sql)"; for s in bbot-recon scopesentry gsc-sast playwright-cli; do grep -q "('$s')" <<<"$all" || fail "SKILLS=all lacks $s"; done
rm -rf "$art/skills/homoglyph"; write_cfg
grep -q 'homoglyph' "$fix/sql.err" || true
miss="$(sql)"; ! grep -q "('homoglyph')" <<<"$miss" || fail 'skill absent from checkout still enabled'
grep -q 'not present in this ARTEX version' "$fix/sql.err" || fail 'missing skill not reported'
mkdir -p "$art/skills/homoglyph"; echo x > "$art/skills/homoglyph/SKILL.md"
echo '[PASS] provision SQL: prerequisite gating, ready vs all, additive only, missing skills skipped'

# 6. provision run (fake psql path) restarts the panel only when rows were added
: > "$fix/docker.log"; : > "$fix/psql.in"
out="$(ctl provision 2>&1)"
grep -q 'skills_added=3' <<<"$out" && grep -q 'agent: pentest:assistant:enabled' <<<"$out" || fail "provision output: $out"
grep -q 'compose restart artex' "$fix/docker.log" || fail 'panel not restarted after additions'
grep -q 'BEGIN' "$fix/psql.in" && grep -q 'COMMIT' "$fix/psql.in" || fail 'SQL not transactional'
echo '[PASS] provision: transactional, reports agents, restarts panel'

# 6b. task template SQL: additive, valid JSON rules, safe against odd REF_DOMAINS
# shellcheck disable=SC1090
tsql() { (source "$CTL"; load_config; template_sql) 2>"$fix/tsql.err"; }
t="$(tsql)" || fail "template_sql failed: $(cat "$fix/tsql.err")"
grep -q 'ON CONFLICT (nkey) DO NOTHING' <<<"$t" || fail 'template insert can overwrite an existing template'
! grep -Eiq '\b(DELETE|UPDATE|DROP|TRUNCATE)\b' <<<"$t" || fail 'template SQL contains a destructive statement'
grep -q '^BEGIN;' <<<"$t" && grep -q '^COMMIT;' <<<"$t" || fail 'template SQL is not transactional'
rules="$(sed -n 's/.*\$wsm\$\(\[.*\]\)\$wsm\$::jsonb.*/\1/p' <<<"$t")"
python3 - "$rules" <<'PYEOF' || fail 'template intercept rules are not what ARTEX expects'
import json, sys
r = json.loads(sys.argv[1])
assert [x["pattern"] for x in r] == ["cve.mitre.org", "nvd.nist.gov", "exploit-db.com", "raw.githubusercontent.com"], r
for x in r:
    assert x["enabled"] is True and x["action"] == "allow" and x["kind"] == "domain_suffix", x
    assert set(x) == {"enabled", "action", "kind", "pattern", "note"}, x   # exactly db.TaskInterceptRuleInput's JSON keys
PYEOF
nkey="authorised assessment + cve/exploit-db lookups"
grep -qF "\$wsm\$$nkey\$wsm\$" <<<"$t" || fail 'nkey is not the lower-cased template name'
# override + hostile input
write_cfg 'REF_DOMAINS=nvd.nist.gov, Example.ORG'
t2="$(tsql)" || fail 'valid REF_DOMAINS override rejected'
grep -q '"pattern":"example.org"' <<<"$t2" && ! grep -q 'cve.mitre.org' <<<"$t2" || fail 'REF_DOMAINS override ignored or not lower-cased'
for bad in 'x.com$wsm$;DROP TABLE agents;--' "a.com'b" 'nodot' '1.2.3.4' 'a..com' '-a.com' '*.a.com' 'a.com/path' 'a.com:80'; do
  write_cfg "REF_DOMAINS=$bad"
  if tsql >/dev/null 2>&1; then fail "REF_DOMAINS accepted a bad value: $bad"; fi
done
write_cfg 'REF_DOMAINS='
if tsql >/dev/null 2>&1; then fail 'empty REF_DOMAINS accepted'; fi
write_cfg
echo '[PASS] template SQL: additive/transactional, rules match ARTEX JSON shape, override works, hostile REF_DOMAINS refused (mock; real-PostgreSQL run is separate, see TEST-RESULTS)'

# 6c. provision installs the template once, never recreates a deleted/renamed one, and a template failure
#     never undoes or blocks skill provisioning
rm -f "$fix/template_exists" "$XDG_STATE_HOME/artex-ctl/ref-template.installed"
: > "$fix/psql.in"
out="$(ctl provision 2>&1)" || fail "provision failed: $out"
grep -q "Task template installed: 'Authorised assessment + CVE/Exploit-DB lookups'" <<<"$out" || fail "template not reported installed: $out"
[[ -e $XDG_STATE_HOME/artex-ctl/ref-template.installed ]] || fail 'install marker not written'
rm -f "$fix/template_exists"                      # simulate the user deleting it in the UI
: > "$fix/psql.in"
out="$(ctl provision 2>&1)" || fail 'second provision failed'
! grep -q 'INSERT INTO task_templates' "$fix/psql.in" || fail 'provision recreated a template the user deleted'
grep -q 'already installed once' <<<"$out" || fail 'no note about the existing install'
out="$(ctl template 2>&1)" || fail "explicit 'template' failed: $out"
grep -q 'INSERT INTO task_templates' "$fix/psql.in" || fail "'template' did not reinstall"
out="$(ctl template 2>&1)" || fail 'template not idempotent'
grep -q 'already exists; left untouched' <<<"$out" || fail 'existing template not reported untouched'
# REF_TEMPLATE=0 opts out
rm -f "$fix/template_exists" "$XDG_STATE_HOME/artex-ctl/ref-template.installed"; write_cfg REF_TEMPLATE=0; : > "$fix/psql.in"
ctl provision >/dev/null 2>&1 || fail 'provision failed with REF_TEMPLATE=0'
! grep -q 'task_templates' "$fix/psql.in" || fail 'REF_TEMPLATE=0 still touched task_templates'
# failure isolation
write_cfg; touch "$fix/fail_template"; : > "$fix/docker.log"
rc=0; out="$(ctl provision 2>&1)" || rc=$?
((rc != 0)) || fail 'provision hid a failed template install'
grep -q 'Skills and MCP visibility provisioned' <<<"$out" || fail 'skill provisioning was blocked by the template failure'
grep -q 'Nothing was changed' <<<"$out" || fail 'template failure not explained'
[[ ! -e $XDG_STATE_HOME/artex-ctl/ref-template.installed ]] || fail 'marker written despite failure'
rm -f "$fix/fail_template"
# a bad REF_DOMAINS must not abort the whole run
write_cfg 'REF_DOMAINS=not a domain'; rc=0; out="$(ctl provision 2>&1)" || rc=$?
((rc != 0)) && grep -q 'Skills and MCP visibility provisioned' <<<"$out" && grep -q 'fix REF_DOMAINS' <<<"$out" || fail "bad REF_DOMAINS handling: rc=$rc $out"
write_cfg
echo '[PASS] provision: template installed once, user deletion respected, explicit reinstall works, opt-out works, failures isolated and reported'

# 6d. long builds print a heartbeat (a 30-minute build used to look hung) and failures still fail
# shellcheck disable=SC1090
in_ctl() { (source "$CTL"; load_config; "$@"); }
hb="$(ARTEX_PROGRESS_INTERVAL=1 in_ctl run_logged 'Slow step' bash -c 'echo building-layer-7; sleep 3; echo finished' 2>&1)"
grep -q 'still running' <<<"$hb" && grep -q 'latest: building-layer-7' <<<"$hb" && grep -q 'Slow step: done' <<<"$hb" || fail "no heartbeat: $hb"
rc=0; hb="$(ARTEX_PROGRESS_INTERVAL=1 in_ctl run_logged 'Bad step' bash -c 'echo boom-marker >&2; sleep 2; exit 3' 2>&1)" || rc=$?
grep -q 'Bad step failed' <<<"$hb" && grep -q 'boom-marker' <<<"$hb" || fail "failure not reported: $hb"
rc=0; in_ctl run_logged 'Bad step' false >/dev/null 2>&1 || rc=$?
((rc != 0)) || fail 'run_logged swallowed a failing command'
echo '[PASS] run_logged: heartbeat with elapsed time and latest log line; failures still return non-zero'

# 7. worker-ext build: success sets the image; failure leaves .env alone and explains the 403
write_cfg; : > "$fix/images"
ctl worker-ext >/dev/null 2>&1 && fail 'worker-ext must refuse when the base worker image is missing'
printf 'artex-worker:local\n' >> "$fix/images"
sed -i '/^ARTEX_WORKER_IMAGE=/d' "$art/.env"
touch "$fix/fail_build"
out="$(ctl worker-ext 2>&1 || true)"
[[ -z $(envval ARTEX_WORKER_IMAGE) ]] || fail 'worker image set despite failed build'
grep -q 'proxy.golang.org answered 403' <<<"$out" || fail '403 hint missing'
rm -f "$fix/fail_build"
ctl worker-ext >/dev/null 2>&1 || fail 'worker-ext build failed'
[[ $(envval ARTEX_WORKER_IMAGE) == artex-worker-ext:local ]] || fail 'ARTEX_WORKER_IMAGE not set'
grep -q 'build -f .*Dockerfile.worker-ext -t artex-worker-ext:local' "$fix/docker.log" || fail 'worker-ext build command not issued'
echo '[PASS] worker-ext: image pointer set only on a successful build; VPN 403 explained'

# 8. verify: passes with everything present, fails (exit 1) when a worker tool is missing
printf 'artex:local\nartex-runner:local\nartex-egress-proxy:local\nartex-mcp-rea:local\n' >> "$fix/images"
: > "$fix/missing"
out="$(ctl verify 2>&1)" || fail "verify failed on a complete stack: $out"
grep -q 'worker has zip' <<<"$out" && grep -q 'worker has unzip' <<<"$out" || fail 'zip/unzip not checked'
echo zip > "$fix/missing"
if ctl verify >/dev/null 2>&1; then fail 'verify passed with zip missing'; fi
: > "$fix/missing"
# template presence is reported, and a missing template is only a WARN (the user may have deleted it)
: > "$fix/template_exists"; out="$(ctl verify 2>&1)" || fail 'verify failed with the template present'
grep -q "task template 'Authorised assessment + CVE/Exploit-DB lookups' present" <<<"$out" || fail 'verify does not report the template'
rm -f "$fix/template_exists"; out="$(ctl verify 2>&1)" || fail "verify must not FAIL when the template is absent: $out"
grep -q 'WARN.*task template.*not found' <<<"$out" || fail 'absent template not warned about'
echo '[PASS] verify: green on a complete fake stack, red when zip is missing from the worker; template present/absent reported'
# extended-only tools are a WARN on the base worker image, base tools are always a FAIL (single shared list)
cp "$art/.env" "$fix/env.bak"; sed -i 's|^ARTEX_WORKER_IMAGE=.*|ARTEX_WORKER_IMAGE=artex-worker:local|' "$art/.env"
printf 'dnsx\nnuclei\n' > "$fix/missing"
out="$(ctl verify 2>&1)" || fail "verify must only WARN for extended tools on the base image: $out"
grep -q 'WARN.*worker lacks dnsx (extended image not active)' <<<"$out" || fail 'extended-only tool not downgraded to WARN on base image'
echo nmap > "$fix/missing"
if ctl verify >/dev/null 2>&1; then fail 'verify passed with a BASE tool (nmap) missing'; fi
: > "$fix/missing"; cp "$fix/env.bak" "$art/.env"
# shellcheck disable=SC1090
(source "$CTL"; load_config
 for t in "${WORKER_TOOLS_EXT[@]}"; do for b in "${WORKER_TOOLS_BASE[@]}"; do [[ $t != "$b" ]] || exit 1; done; done
 ((${#WORKER_TOOLS[@]} == ${#WORKER_TOOLS_BASE[@]} + ${#WORKER_TOOLS_EXT[@]}))) || fail 'tool lists overlap or WORKER_TOOLS is not their union'
echo '[PASS] verify: one shared tool list; extended-only tools WARN on the base image, base tools FAIL'

# 9. update is refused when pinned; setup-token only prints on request
write_cfg ARTEX_REF=v0.7.2
if ctl update --yes >/dev/null 2>&1; then fail 'update ran while pinned'; fi
write_cfg
echo '[PASS] update refused while ARTEX_REF is pinned'

# 9b. setup-token must return the line that HOLDS the token, not ARTEX's later "not kept in this log" notice
# (live failure 2026-12-28: a case-insensitive grep + tail -n1 printed only the notice).
cat > "$fix/artex.log" <<'LOG'
artex-1  | 2026/12/28 16:05:15 [auth] no admin password is set. Setup token for the /setup page: 0123456789abcdef0123456789abcdef
artex-1  | 2026/12/28 16:05:15 [auth] no admin password is set. The setup token for the /setup page was printed on the server console (stderr); it is not kept in this log
LOG
out="$(FAKE_ARTEX_LOG="$fix/artex.log" ctl setup-token 2>&1)" || fail "setup-token failed: $out"
grep -q '0123456789abcdef0123456789abcdef' <<<"$out" || fail "setup-token did not print the token line: $out"
echo '[PASS] setup-token prints the line that contains the token, not the later notice'

# 9c. diagnose: read-only snapshot that never leaks tokens/hex secrets or passwords from logs
cat > "$fix/leaky.log" <<'LOG'
artex-runner-1  | 2026/12/28 [runner] listening on :8789
artex-runner-1  | 2026/12/28 [auth] Setup token for the /setup page: 0123456789abcdef0123456789abcdef
artex-runner-1  | connecting with password=hunter2supersecret and api_key: sk-abcdefghijklmnop
LOG
out="$(FAKE_ARTEX_LOG="$fix/leaky.log" ctl diagnose 2>&1)" || fail "diagnose failed: $out"
grep -q 'artex-ctl diagnose' <<<"$out" && grep -q '== images' <<<"$out" || fail 'diagnose output incomplete'
if grep -qE '0123456789abcdef0123456789abcdef|hunter2supersecret|sk-abcdefghijklmnop' <<<"$out"; then fail 'diagnose leaked a secret'; fi
grep -q 'listening on :8789' <<<"$out" || fail 'diagnose dropped ordinary log lines'
echo '[PASS] diagnose: complete read-only snapshot, token/hex/password/api-key redacted, ordinary lines kept'

# 10. static hygiene: never sources .env, never echoes secret variables
! grep -nE '(^|[^_A-Za-z])(source|\.)[[:space:]]+("?\$?\(?ENVF|.*\.env)' "$CTL" || fail 'artex-ctl sources .env'
! grep -nE 'echo .*POSTGRES_PASSWORD|printf .*\$pw|echo .*RUNNER_TOKEN' "$CTL" || fail 'artex-ctl echoes a secret'
echo '[PASS] artex-ctl never sources .env and never echoes secrets (static check)'
# 11. the bundled per-task helper and artex-ctl must offer the same reference domains
helper="$ROOT/engine/assets/artex/artex-allow-reference-domains"
bash -n "$helper" || fail 'helper script has a syntax error'
helper_domains="$(bash "$helper" --list | tr '\n' ' ' | sed 's/ $//')"
ctl_domains="$(bash -c 'source "$1"; printf "%s" "$REF_DOMAINS_DEFAULT"' _ "$CTL")"
[[ $helper_domains == "$ctl_domains" ]] || fail "reference-domain lists drifted apart: helper='$helper_domains' ctl='$ctl_domains'"
echo '[PASS] artex-allow-reference-domains and artex-ctl list the same reference domains'
echo 'MOCK-ONLY: fake docker/curl. No real image build, container, database or ARTEX behaviour was exercised.'
