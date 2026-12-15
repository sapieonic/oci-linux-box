#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2001 # 'check && ok || bad' (ok/bad always succeed), $BASH_VERSION meant for the child shell
# Tests for ./box against a fake OCI CLI (tests/mock-oci). No cloud account needed.
# BOX_BASH picks the shell that runs box, e.g. BOX_BASH=/bin/bash for macOS's bash 3.2.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BOX_BASH=${BOX_BASH:-bash}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/home/.oci"
cp "$ROOT/tests/mock-oci" "$WORK/bin/oci"
chmod +x "$WORK/bin/oci"
printf '[DEFAULT]\nuser=ocid1.user.oc1..u\nfingerprint=aa\ntenancy = ocid1.tenancy.oc1..t\nregion=us-phoenix-1\nkey_file=~/.oci/k.pem\n' \
  >"$WORK/home/.oci/config"

PASS=0
FAIL=0
OUT=""
STATUS=0

# run [VAR=value ...] -- box arguments. Clean environment, fake HOME, fake oci first on PATH.
# BOX_CONF points at a missing file unless a test sets one, so a team copy's own box.conf
# (like the intern repo's VPN lock) doesn't change what the other tests see.
run() {
  local vars=()
  while [ "$1" != -- ]; do vars+=("$1"); shift; done
  shift
  OUT=$(env -i PATH="$WORK/bin:$PATH" HOME="$WORK/home" TERM=dumb BOX_CONF="$WORK/no-box.conf" \
    ${vars[@]+"${vars[@]}"} \
    "$BOX_BASH" "$ROOT/box" "$@" </dev/null 2>&1)
  STATUS=$?
}

reset_state() { rm -f "$WORK/calls.log" "$WORK/applies" "$WORK/stack"; }
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; echo "$OUT" | sed 's/^/       | /'; }
expect_out() { case $OUT in *"$2"*) ok "$1" ;; *) bad "$1 (no '$2' in output)" ;; esac; }
expect_no_out() { case $OUT in *"$2"*) bad "$1 ('$2' in output)" ;; *) ok "$1" ;; esac; }
expect_status() { if [ "$STATUS" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $STATUS, wanted $2)"; fi; }
calls() { grep -c "$1" "$WORK/calls.log" 2>/dev/null || true; }
last_vars() { grep "stack $1" "$WORK/calls.log" | tail -n1 | grep -oE '\{.*\}'; }

echo "box tests (shell: $("$BOX_BASH" -c 'echo $BASH_VERSION'))"

echo "up: no capacity in two availability domains, then success"
reset_state
run -- up
expect_status "exits 0" 0
expect_out "tries the third availability domain" "availability domain 3 of 3"
expect_out "reports the public IP" "Desktop is up at 203.0.113.5"
expect_out "finds the alert email" "Spend alerts go to tester@example.com"
[ "$(calls 'stack list ')" = 1 ] && ok "looks the stack up once" || bad "looks the stack up once"
[ "$(calls 'stack update')" = 2 ] && ok "updates the stack per retry" || bad "updates the stack per retry"
[ "$(last_vars update | jq -r .availability_domain_index)" = 2 ] && ok "last retry uses AD index 2" || bad "last retry uses AD index 2"
[ "$(last_vars update | jq 'has("ubuntu_version")')" = false ] && ok "leaves ubuntu_version to Terraform" || bad "leaves ubuntu_version to Terraform"
grep 'create-apply-job' "$WORK/calls.log" | grep -q 'AUTO_APPROVED' && ok "apply jobs are auto-approved" || bad "apply jobs are auto-approved"
grep 'stack create' "$WORK/calls.log" | grep -q 'terraform-version 1.10.x' && ok "uses newest Terraform version" || bad "uses newest Terraform version"
[ -f "$WORK/home/.ssh/oci-linux-box.pub" ] && ok "creates an SSH key" || bad "creates an SSH key"

echo "up: pinned Ubuntu release"
reset_state
run MOCK_SUCCEED_AT=1 BOX_UBUNTU_VERSION=24.04 -- up
expect_status "exits 0" 0
[ "$(last_vars create | jq -r .ubuntu_version)" = 24.04 ] && ok "passes ubuntu_version" || bad "passes ubuntu_version"

echo "up: direct Remote Desktop allowlist"
printf '#!/bin/bash\necho 198.51.100.23\n' >"$WORK/bin/curl"
chmod +x "$WORK/bin/curl"
reset_state
run MOCK_SUCCEED_AT=1 -- up
[ "$(last_vars create | jq -r .allowed_rdp_cidrs)" = "" ] && ok "off unless asked" || bad "off unless asked"
expect_no_out "no direct-connect hint when off" "straight at"
reset_state
run MOCK_SUCCEED_AT=1 -- up --rdp-allow "me, 203.0.113.7,192.0.2.0/24,me"
expect_status "--rdp-allow: exits 0" 0
[ "$(last_vars create | jq -r .allowed_rdp_cidrs)" = "198.51.100.23/32,203.0.113.7,192.0.2.0/24" ] &&
  ok "--rdp-allow: 'me' becomes your IP, the rest pass through" || bad "--rdp-allow: 'me' becomes your IP, the rest pass through"
expect_out "--rdp-allow: says where to connect" "point Remote Desktop straight at 203.0.113.5"
run MOCK_SUCCEED_AT=1 MOCK_STACK_RDP=203.0.113.7 -- up
[ "$(last_vars update | jq -r .allowed_rdp_cidrs)" = 203.0.113.7 ] && ok "plain up keeps the stack's allowlist" || bad "plain up keeps the stack's allowlist"
run MOCK_SUCCEED_AT=1 MOCK_STACK_RDP=203.0.113.7 -- up --rdp-allow none
# Sent as "" rather than left out, so the stack's old list can't survive the update.
[ "$(last_vars update | jq -c '{v: .allowed_rdp_cidrs}')" = '{"v":""}' ] && ok "'none' turns it off" || bad "'none' turns it off"
run MOCK_SUCCEED_AT=1 -- up --rdp-allow 203.0.113.7,example.com
expect_status "bad entry: exits 1" 1
expect_out "bad entry: names it" "'example.com' in --rdp-allow"
for b in 999.1.1.1 1.2.3.4/33 10.0.0.0/8 010.0.0.1 203.0.113.7/24 198.51.100.0/024; do
  reset_state
  run MOCK_SUCCEED_AT=1 -- up --rdp-allow "$b"
  if [ "$STATUS" = 1 ] && [ ! -s "$WORK/calls.log" ]; then ok "rejects '$b' before calling OCI"; else bad "rejects '$b' before calling OCI"; fi
done
run MOCK_SUCCEED_AT=1 -- up --rdp-allow ""
expect_status "empty --rdp-allow: exits 1" 1
expect_out "empty --rdp-allow: says what it needs" "needs IPs, 'me' or 'none'"
rm -f "$WORK/bin/curl"

echo "up: desktop size"
reset_state
run MOCK_SUCCEED_AT=1 -- up
[ "$(last_vars create | jq -c '{ocpus, memory_in_gbs}')" = '{"ocpus":"2","memory_in_gbs":"12"}' ] &&
  ok "new desktop: writes 2/12 into the stack" || bad "new desktop: writes 2/12 into the stack"
expect_out "new desktop: says the size" "Desktop size: 2 cores and 12 GB"
expect_no_out "new desktop: no cost warning" "more than Oracle's Always Free"
reset_state
run MOCK_SUCCEED_AT=1 -- up --cores 4 --memory 24
[ "$(last_vars create | jq -c '{ocpus, memory_in_gbs}')" = '{"ocpus":"4","memory_in_gbs":"24"}' ] &&
  ok "--cores/--memory: passed to the stack" || bad "--cores/--memory: passed to the stack"
expect_out "over the free allowance: warns" "more than Oracle's Always Free allowance"
expect_no_out "new desktop: doesn't ask about resizing" "Continue?"
run MOCK_SUCCEED_AT=1 -- up
[ "$(last_vars update | jq -c '{ocpus, memory_in_gbs}')" = '{"ocpus":"4","memory_in_gbs":"24"}' ] &&
  ok "old stack with no size: keeps 4/24" || bad "old stack with no size: keeps 4/24"
expect_out "old stack with no size: warns about cost" "./box up --cores 2 --memory 12"
run MOCK_SUCCEED_AT=1 MOCK_VM_OCPUS=2 MOCK_VM_MEMORY=12 -- up
[ "$(last_vars update | jq -c '{ocpus, memory_in_gbs}')" = '{"ocpus":"2","memory_in_gbs":"12"}' ] &&
  ok "stack with no size: keeps the VM's real size" || bad "stack with no size: keeps the VM's real size"
expect_no_out "stack with no size, VM 2/12: no cost warning" "more than Oracle's Always Free"
run MOCK_SUCCEED_AT=1 MOCK_STACK_OCPUS=2 MOCK_STACK_MEMORY=12 -- up
[ "$(last_vars update | jq -c '{ocpus, memory_in_gbs}')" = '{"ocpus":"2","memory_in_gbs":"12"}' ] &&
  ok "plain up keeps the stack's size" || bad "plain up keeps the stack's size"
expect_no_out "plain up: no resize" "Resizing"
reset_state; touch "$WORK/stack"
run MOCK_SUCCEED_AT=1 -- up --cores 2 --memory 12
expect_status "resize without --yes: exits 1" 1
expect_out "resize: says what changes" "Resizing the desktop from 4 cores and 24 GB to 2 cores and 12 GB"
expect_out "resize: says files stay" "Your files and installed apps stay"
[ "$(calls 'create-apply-job')" = 0 ] && ok "resize: nothing applied when cancelled" || bad "resize: nothing applied when cancelled"
run MOCK_SUCCEED_AT=1 -- up --cores 2 --memory 12 --yes
expect_status "resize with --yes: exits 0" 0
[ "$(last_vars update | jq -c '{ocpus, memory_in_gbs}')" = '{"ocpus":"2","memory_in_gbs":"12"}' ] &&
  ok "resize: sends the new size" || bad "resize: sends the new size"
for b in "--cores 5" "--cores 0" "--memory 4" "--memory 25" "--memory 12.5" "--cores" "--email" "--ssh-key"; do
  reset_state
  # shellcheck disable=SC2086 # split on purpose
  run MOCK_SUCCEED_AT=1 -- up $b
  if [ "$STATUS" = 1 ] && [ ! -s "$WORK/calls.log" ]; then ok "rejects '$b' before calling OCI"; else bad "rejects '$b' before calling OCI"; fi
done

echo "up: browser login (no 'user' in the profile)"
cp "$WORK/home/.oci/config" "$WORK/config.apikey"
# A session token whose payload is {"sub":"ocid1.user.oc1..u"}; header and signature don't matter here.
printf 'eyJhbGciOiJSUzI1NiJ9.%s.c2ln\n' "$(printf '{"sub":"ocid1.user.oc1..u"}' | base64 | tr -d '=\n' | tr '/+' '_-')" \
  >"$WORK/home/.oci/token"
printf '[DEFAULT]\ntenancy=ocid1.tenancy.oc1..t\nregion=us-phoenix-1\nkey_file=~/.oci/k.pem\nsecurity_token_file=~/.oci/token\n' \
  >"$WORK/home/.oci/config"
reset_state
run MOCK_SUCCEED_AT=1 -- up
expect_out "finds the alert email from the session token" "Spend alerts go to tester@example.com"
rm -f "$WORK/home/.oci/token"
reset_state
run MOCK_SUCCEED_AT=1 -- up
expect_out "no token file: says alerts are off" "spend alerts are off"
mv "$WORK/config.apikey" "$WORK/home/.oci/config"

echo "up: bigger than the free size"
reset_state
run MOCK_SUCCEED_AT=1 -- up --cores 3 --memory 18
expect_out "says it costs money" "EXTRA CHARGES: 3 cores and 18 GB"
expect_out "says when billing starts" "every hour past 500 a month"
expect_out "says the all-month cost" "about \$13 a month if it is left on all month"
expect_out "reminds at the end" "Reminder: this desktop's size is billed for every hour past 500 a month"
reset_state
run MOCK_SUCCEED_AT=1 -- up --cores 4 --memory 24
expect_out "4/24: about \$27 all month, free for 375 hours" "every hour past 375 a month that"

reset_state; touch "$WORK/stack"
run MOCK_SUCCEED_AT=1 MOCK_STACK_OCPUS=2 MOCK_STACK_MEMORY=12 -- up --cores 4 --memory 24
charges=$(grep -n "EXTRA CHARGES" <<<"$OUT" | head -1 | cut -d: -f1)
question=$(grep -n "Continue?" <<<"$OUT" | head -1 | cut -d: -f1)
[ -n "$charges" ] && [ -n "$question" ] && [ "$charges" -lt "$question" ] &&
  ok "resize to a billed size: cost shows before the question" || bad "resize to a billed size: cost shows before the question"
[ "$(grep -c "EXTRA CHARGES" <<<"$OUT")" = 1 ] && ok "resize: warns once" || bad "resize: warns once"

echo "box.conf: company VPN only"
printf '#!/bin/bash\necho 203.0.113.9\n' >"$WORK/bin/curl"
chmod +x "$WORK/bin/curl"
printf '# company settings\nALLOW_ONLY_FROM = 203.0.113.9\n' >"$WORK/box.conf"
printf '#!/bin/bash\nexit 0\n' >"$WORK/bin/ssh" # never reach out for real
chmod +x "$WORK/bin/ssh"
reset_state
run BOX_CONF="$WORK/box.conf" MOCK_SUCCEED_AT=1 -- up
expect_status "up: exits 0" 0
[ "$(last_vars create | jq -c '{allowed_ssh_cidr, allowed_rdp_cidrs}')" = '{"allowed_ssh_cidr":"203.0.113.9/32","allowed_rdp_cidrs":"203.0.113.9"}' ] &&
  ok "up: SSH and Remote Desktop only from the VPN" || bad "up: SSH and Remote Desktop only from the VPN"
expect_out "up: says so" "Only the company VPN (203.0.113.9) can reach this desktop"
for opt in "--rdp-allow me" "--rdp-allow none" "--lock-ip"; do
  reset_state
  # shellcheck disable=SC2086 # split on purpose
  run BOX_CONF="$WORK/box.conf" MOCK_SUCCEED_AT=1 -- up $opt
  if [ "$STATUS" = 1 ] && [ ! -s "$WORK/calls.log" ]; then ok "refuses '$opt' before calling OCI"; else bad "refuses '$opt' before calling OCI"; fi
done
expect_out "says why" "only lets the company VPN (203.0.113.9"
run BOX_CONF="$WORK/box.conf" -- ssh true
expect_no_out "on the VPN: no VPN error" "not on the company VPN"
printf '#!/bin/bash\necho 198.51.100.23\n' >"$WORK/bin/curl"
for c in connect ssh; do
  run BOX_CONF="$WORK/box.conf" -- $c
  expect_status "$c off the VPN: exits 1" 1
  expect_out "$c off the VPN: says so" "You're not on the company VPN: your IP is 198.51.100.23"
done
printf 'ALLOW_ONLY_FROM=203.0.113.0/16\n' >"$WORK/box.conf"
run BOX_CONF="$WORK/box.conf" -- status
expect_status "bad ALLOW_ONLY_FROM: exits 1" 1
expect_out "bad ALLOW_ONLY_FROM: says so" "ALLOW_ONLY_FROM in"
printf 'ALLOW_ONLY_FROM=198.51.0.0/16\n' >"$WORK/box.conf"
run BOX_CONF="$WORK/box.conf" -- ssh true
expect_no_out "range: an IP inside it counts as on the VPN" "not on the company VPN"
printf '\357\273\277ALLOW_ONLY_FROM="198.51.100.23"   # office VPN\r\nallow_only_from=1.2.3.4\r\n' >"$WORK/box.conf"
run BOX_CONF="$WORK/box.conf" -- ssh true
expect_no_out "byte-order mark, quotes, comment, CRLF: still read" "not on the company VPN"
expect_out "unknown or lowercase setting: warns" "Ignoring 'allow_only_from'"
rm -f "$WORK/bin/curl" "$WORK/bin/ssh" "$WORK/box.conf"

echo "OCI CLI errors"
printf '#!/bin/bash\necho "ERROR: This CLI session has expired, so it cannot currently be used to run commands"\necho "Abort: " >&2\nexit 1\n' >"$WORK/bin/oci"
run -- connect
expect_status "expired login: exits 1" 1
expect_out "expired login: says so" "Your OCI login for profile [DEFAULT] has expired"
expect_out "expired login: says how to log in" "oci session authenticate --profile-name DEFAULT"
expect_no_out "expired login: no jq error" "parse error"
expect_no_out "expired login: no second error" "No running desktop"
expect_no_out "expired login: hides the CLI's Abort" "Abort:"
printf '#!/bin/bash\necho "{\\"code\\": \\"NotAuthorizedOrNotFound\\"}" >&2\nexit 1\n' >"$WORK/bin/oci"
run -- status
expect_status "service error: exits 1" 1
expect_out "service error: shows OCI's error" "NotAuthorizedOrNotFound"
expect_out "service error: names the command" "The OCI command 'oci compute instance ...' failed"
cp "$ROOT/tests/mock-oci" "$WORK/bin/oci"

echo "up: every availability domain full"
reset_state
run MOCK_SUCCEED_AT=99 -- up
expect_status "exits 1" 1
expect_out "says capacity is out" "No free capacity anywhere"

echo "up: a real error"
reset_state
run MOCK_SUCCEED_AT=99 MOCK_LOG="Error: 401-NotAuthenticated" -- up
expect_status "exits 1" 1
expect_out "shows the job log" "401-NotAuthenticated"
expect_out "says apply failed" "Apply failed (job job1)"
[ "$(calls 'create-apply-job')" = 1 ] && ok "does not retry other ADs" || bad "does not retry other ADs"

echo "plan"
reset_state
run -- plan
expect_status "no stack: exits 1" 1
expect_out "no stack: says so" "No stack named 'oci-linux-box'"
touch "$WORK/stack"
run MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-changes.log" -- plan
expect_status "changes: exits 0" 0
expect_out "changes: shows the plan" "Plan: 0 to add, 1 to change, 0 to destroy."
expect_no_out "changes: strips the log prefix" "TERRAFORM_CONSOLE"
expect_no_out "changes: stops at the end of the plan" "Saved the plan"
expect_out "changes: points to up" "'./box up' applies this plan"
run MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-outputs-only.log" -- plan
expect_out "outputs only: shows output changes" '+ ubuntu_version     = "26.04"'
expect_out "outputs only: says the desktop is untouched" "Only output values differ"
expect_no_out "outputs only: no raw log" "Refreshing state"
run MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-no-changes.log" -- plan
expect_out "no changes: says it matches" "Your desktop already matches"
run MOCK_PLAN_STATE=FAILED MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-no-changes.log" -- plan
expect_status "failed plan: exits 1" 1
expect_out "failed plan: says so" "Plan failed (job jobP)"
run MOCK_STACK_OCPUS=2 MOCK_STACK_MEMORY=12 MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-no-changes.log" -- plan
last_vars update >/dev/null 2>&1 && bad "plan keeps the stack's variables" || ok "plan keeps the stack's variables"
rm -f "$WORK/calls.log"
run MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-no-changes.log" -- plan
[ "$(last_vars update | jq -c '{ocpus, memory_in_gbs}')" = '{"ocpus":"4","memory_in_gbs":"24"}' ] &&
  ok "plan: old stack gets its real size written in" || bad "plan: old stack gets its real size written in"
rm -f "$WORK/calls.log"
run MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-changes.log" -- plan --cores 2 --memory 12
expect_out "plan --cores: says it previews" "Previewing 2 cores and 12 GB (now 4 cores and 24 GB; not saved)"
[ "$(grep -c 'stack update' "$WORK/calls.log")" = 2 ] && ok "plan --cores: puts the size back" || bad "plan --cores: puts the size back"
[ "$(last_vars update | jq -r .ocpus)" = 4 ] && ok "plan --cores: stack ends at its old size" || bad "plan --cores: stack ends at its old size"
expect_out "plan --cores: points to the matching up" "'./box up --cores 2 --memory 12' applies this plan"
rm -f "$WORK/calls.log"
run MOCK_PLAN_START=fail -- plan --cores 2 --memory 12
expect_status "plan --cores, job can't start: exits 1" 1
[ "$(last_vars update | jq -r .ocpus)" = 4 ] && ok "plan --cores, job can't start: still puts the size back" || bad "plan --cores, job can't start: still puts the size back"
run MOCK_PLAN_STATE=FAILED MOCK_LOG_FILE="$ROOT/tests/fixtures/plan-no-changes.log" -- plan --cores 2
[ "$(last_vars update | jq -r .ocpus)" = 4 ] && ok "failed plan --cores: still puts the size back" || bad "failed plan --cores: still puts the size back"

echo "status"
run MOCK_VM_STATE=STOPPED -- status
expect_out "stopped VM" "VM 'team-desktop': STOPPED"
run MOCK_VM_STATE=none -- status
expect_out "no VM" "not created yet"

echo "down"
run -- down
expect_status "no confirmation: exits 1" 1
expect_out "no confirmation: cancels" "Cancelled."
run -- down --yes
expect_status "--yes: exits 0" 0
[ -f "$WORK/stack" ] && bad "--yes: deletes the stack" || ok "--yes: deletes the stack"
run -- down --yes
expect_out "nothing left: says so" "Nothing to delete"

echo "zip and help"
run -- zip
expect_status "zip: exits 0" 0
files=$(unzip -Z1 "$ROOT/oci-desktop.zip" | sort | tr '\n' ' ')
for f in main.tf variables.tf outputs.tf budget.tf versions.tf cloud-init.yaml.tftpl schema.yaml scripts/setup-desktop.sh; do
  case " $files " in *" $f "*) ok "zip has $f" ;; *) bad "zip has $f ($files)" ;; esac
done
case " $files " in *" tests/"*) bad "zip leaves tests out" ;; *) ok "zip leaves tests out" ;; esac
run -- help
expect_out "help lists plan" "./box plan"
run -- nonsense
expect_status "unknown command: exits 1" 1

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
