#!/usr/bin/env bash
# Guard: the boot seam must never assert on container logs with
# `docker logs "$c" | grep -q PAT`.
#
# run-seam.sh runs under `set -euo pipefail`. `grep -q` exits at the first match,
# `docker logs` keeps writing, takes EPIPE and reports 141, so the pipeline looks
# like a MISS even though the line was found — and the failure dump printed right
# after shows that line, which is how PR #61's seam job failed on
# "unpinned aws-sso ConfigMap produced no warning" (BOX-130). The same shape can
# also hide a real leak check that must NOT match. Use log_has (single snapshot)
# or wait_log (polling) instead; both capture the logs first and grep a buffer.
#
# No Docker, no network — safe for the `unit` CI job.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SEAM="$ROOT/test/boot/run-seam.sh"
fail=0

bad() { printf 'FAIL  %s\n' "$*"; fail=1; }
ok() { printf 'PASS  %s\n' "$*"; }

if [ ! -f "$SEAM" ]; then
  bad "test/boot/run-seam.sh not found at $SEAM"
  exit 1
fi

# Helpers the seam is required to use for log assertions.
for helper in log_has wait_log; do
  if grep -qE "^${helper}\(\)" "$SEAM"; then
    ok "$helper helper is defined in run-seam.sh"
  else
    bad "$helper helper is missing from run-seam.sh (log assertions need it)"
  fi
done

# Scan executable lines only: the helper's own doc comment quotes the trap.
lineno=0
offenders=""
while IFS= read -r line; do
  lineno=$((lineno + 1))
  trimmed="${line#"${line%%[![:space:]]*}"}"
  case "$trimmed" in
    \#*) continue ;;
  esac
  # `docker logs ... | grep ... -q` on one line, or the continuation form
  # ( `| grep -q ...` on its own line, as at the passphrase-source check).
  if [[ "$line" =~ docker\ logs.*\|.*grep.*(-q|--quiet) ]] \
    || [[ "$trimmed" =~ ^\|.*grep.*(-q|--quiet) ]]; then
    offenders+="  run-seam.sh:${lineno}: ${trimmed}"$'\n'
  fi
done <"$SEAM"

if [ -z "$offenders" ]; then
  ok "no 'docker logs | grep -q' assertion left in run-seam.sh (SIGPIPE-safe)"
else
  bad "run-seam.sh asserts on logs through a pipe (pipefail + grep -q => SIGPIPE 141 missed match):"
  printf '%s' "$offenders"
fi

exit "$fail"
