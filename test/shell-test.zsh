#!/usr/bin/env zsh
# Verifies the shell loads and that zsh/47-infisical.zsh behaves, using a stub
# Infisical CLI. No credentials, no network, no dependence on a live vault.

ZSHRC=/opt/dotfiles/zshrc
PROJECT=test-project-id
pass=0 fail=0

check() {
  local label=$1 got=$2 want=$3
  if [[ "$got" == "$want" ]]; then
    print "  PASS  $label"
    (( pass++ ))
  else
    print "  FAIL  $label"
    print "          got:  $got"
    print "          want: $want"
    (( fail++ ))
  fi
}

# Each case runs in its own shell so nothing leaks between them.
#
# noclobber is set because prezto and most interactive setups do, and it broke
# the ssh sync once: under it a plain > onto a file we had just created fails,
# which looked exactly like a missing folder. A plain `zsh -c` does not set it,
# so without this the suite tests a shell nobody actually runs.
in_shell() {
  local cache=$1 body=$2
  shift 2
  env "$@" INFISICAL_CACHE="$cache" INFISICAL_PROJECT_ID="$PROJECT" \
    zsh -c "setopt noclobber; source $ZSHRC >/dev/null 2>&1; $body" 2>/dev/null
}

print "== shell loads =="

out=$(zsh -c "source $ZSHRC >/dev/null; print loaded" 2>&1)
check "sources without fatal error" "${out##*$'\n'}" "loaded"

out=$(zsh -c "source $ZSHRC 2>&1 >/dev/null" 2>&1 | grep -icE "parse error|bad pattern|command not found: (secrets|_infisical)")
check "no parse errors or missing functions" "$out" "0"

# gs comes from 80-git.zsh, after the Infisical fragment at 47, and is defined
# unconditionally — so it proves ordering continues past the secrets fetch.
out=$(in_shell /tmp/c-alias 'alias gs')
check "fragments after 47 still apply" "$out" "gs='git status'"

out=$(in_shell /tmp/c-fn 'whence -w secrets-refresh secrets-status secrets-forget | wc -l | tr -d " "')
check "helper commands defined" "$out" "3"

print "== bare infisical login finds the server =="

# printenv rather than a parameter expansion: the CLI is a child process, so
# only an exported value counts.
out=$(in_shell /tmp/c-url 'printenv INFISICAL_API_URL')
check "INFISICAL_API_URL exported" "$out" "https://infisical.shrinkled.com/api"

out=$(in_shell /tmp/c-url3 'printenv INFISICAL_API_URL' INFISICAL_API_URL=https://pinned.example.test)
check "an INFISICAL_API_URL set beforehand is kept" "$out" "https://pinned.example.test"

print "== empty project id disables the integration =="

rm -rf /tmp/c-none
out=$(env INFISICAL_CACHE=/tmp/c-none/env INFISICAL_PROJECT_ID= \
  zsh -c "source $ZSHRC >/dev/null 2>&1; print ok" 2>/dev/null)
check "shell still usable" "$out" "ok"
check "nothing fetched" "$([[ -e /tmp/c-none/env ]] && print present || print absent)" "absent"
check "no token in environment" \
  "$(env INFISICAL_CACHE=/tmp/c-none/env INFISICAL_PROJECT_ID= \
     zsh -c "source $ZSHRC >/dev/null 2>&1; print \${GITHUB_TOKEN:-unset}" 2>/dev/null)" "unset"

print "== no Infisical login: quiet in a container, a hint on a host =="

# Both cases get the same home with no ~/.infisical and a CLI whose session
# has expired; only where the shell runs differs. CONTAINER_MARKERS decides
# that explicitly, since the suite itself always runs in a container: any file
# that exists makes this one, a path that does not makes it a host. Only the
# secrets lines are counted: this image has no git, so 80-git complains on its
# own account.
no_login() {
  local dir=$1 markers=$2
  rm -rf "$dir"; mkdir -p "$dir/home"
  env HOME="$dir/home" INFISICAL_CACHE="$dir/env" INFISICAL_PROJECT_ID="$PROJECT" \
    STUB_INFISICAL_EXPIRED=1 STUB_INFISICAL_CALLS="$dir/log" \
    CONTAINER_MARKERS="$markers" \
    zsh -c "source $ZSHRC 2>&1 >/dev/null" | grep '^secrets:'
}

out=$(no_login /tmp/c-nologin "$ZSHRC")
check "a container says nothing" "$out" ""
check "and never calls the CLI" \
  "$([[ -e /tmp/c-nologin/log ]] && print called || print not-called)" "not-called"

out=$(no_login /tmp/c-hostnologin /nonexistent/container-marker)
check "a host still says to log in" \
  "$(print -r -- "$out" | grep -c 'no Infisical cache — run: infisical login')" "1"

print "== fetch and cache =="

rm -rf /tmp/c-ok
out=$(in_shell /tmp/c-ok/env 'print "$GITHUB_TOKEN"')
check "GITHUB_TOKEN exported" "$out" "stub-github-token-not-a-real-pat"

check "cache file mode" "$(stat -c %a /tmp/c-ok/env)" "600"
check "cache dir mode" "$(stat -c %a /tmp/c-ok)" "700"

out=$(in_shell /tmp/c-ok2/env 'print "${SSH_PRIVATE_KEY:-unset}"')
check "private key NOT in environment" "$out" "unset"

out=$(in_shell /tmp/c-ok3/env 'print "${SSH_PUBLIC_KEY:-unset}"')
check "public key NOT in environment" "$out" "unset"

check "cache holds no key material" \
  "$(grep -c 'PRIVATE KEY' /tmp/c-ok/env)" "0"

# Values with quotes, $, backticks and backslashes must survive verbatim,
# which is what jq @sh buys over a hand-rolled dotenv.
out=$(in_shell /tmp/c-quote/env 'print -r -- "$TRICKY_VALUE"')
check "hostile value round-trips verbatim" "$out" 'it'"'"'s "quoted" $HOME `backtick` \ end'

out=$(in_shell /tmp/c-count/env 'secrets-status')
check "status counts only exported entries" "${out%% entries*}" "secrets: 3"

print "== refresh, forget =="

rm -rf /tmp/c-cycle
in_shell /tmp/c-cycle/env 'true' >/dev/null
check "cache created" "$([[ -f /tmp/c-cycle/env ]] && print yes || print no)" "yes"

in_shell /tmp/c-cycle/env 'secrets-forget' >/dev/null
check "secrets-forget deletes cache" "$([[ -f /tmp/c-cycle/env ]] && print yes || print no)" "no"

out=$(in_shell /tmp/c-cycle/env 'secrets-forget; secrets-refresh >/dev/null; print "$GITHUB_TOKEN"')
check "secrets-refresh refetches and reloads" "$out" "stub-github-token-not-a-real-pat"

print "== startup loading can be switched off =="

rm -rf /tmp/c-off; mkdir -p /tmp/c-off
out=$(in_shell /tmp/c-off/env 'print "${GITHUB_TOKEN:-unset}"; whence -w secrets-refresh' \
  INFISICAL_LOAD_AT_STARTUP=0 INFISICAL_SSH_DIR=/tmp/c-off/ssh STUB_INFISICAL_CALLS=/tmp/c-off/log)
check "no secrets are loaded" "${out%%$'\n'*}" "unset"
check "the CLI is never called" \
  "$([[ -e /tmp/c-off/log ]] && print called || print silent)" "silent"
check "no ssh files are written" \
  "$([[ -e /tmp/c-off/ssh ]] && print present || print absent)" "absent"
check "the manual commands are still there" "${out##*$'\n'}" "secrets-refresh: function"

print "== every shell fetches by default =="

# Counts root-path export calls specifically. The ssh folder is fetched with
# its own export, and the session check is a separate call, so neither is what
# "fetch" means here.
exports() { grep -c -- '--path=/ --env=' /tmp/c-calls/log; }

rm -rf /tmp/c-calls; mkdir -p /tmp/c-calls
in_shell /tmp/c-calls/env 'true' STUB_INFISICAL_CALLS=/tmp/c-calls/log >/dev/null
first=$(exports)
in_shell /tmp/c-calls/env 'true' STUB_INFISICAL_CALLS=/tmp/c-calls/log >/dev/null
second=$(exports)
check "a second shell fetches again" "$(( second - first ))" "1"

# The session check exists to explain a failure, so on the path where nothing
# failed it must never run: it would be a round trip per shell for nothing.
check "a successful fetch never checks the session" \
  "$(grep -c 'login status' /tmp/c-calls/log)" "0"

out=$(in_shell /tmp/c-calls/env 'print "$WHICH_ENV"' STUB_INFISICAL_CALLS=/tmp/c-calls/log)
check "and the values are the fetched ones" "$out" "$(hostname -s | tr '[:upper:]' '[:lower:]')"

print "== a max age trades freshness for startup time =="

TTL=(INFISICAL_CACHE_MAX_AGE_HOURS=12)
rm -rf /tmp/c-ttl; mkdir -p /tmp/c-ttl
exports_ttl() { grep -c -- '--path=/ --env=' /tmp/c-ttl/log; }

in_shell /tmp/c-ttl/env 'true' $TTL STUB_INFISICAL_CALLS=/tmp/c-ttl/log >/dev/null
first=$(exports_ttl)
in_shell /tmp/c-ttl/env 'true' $TTL STUB_INFISICAL_CALLS=/tmp/c-ttl/log >/dev/null
second=$(exports_ttl)
check "a fresh cache is not refetched" "$(( second - first ))" "0"

touch -d '20 hours ago' /tmp/c-ttl/env
in_shell /tmp/c-ttl/env 'true' $TTL STUB_INFISICAL_CALLS=/tmp/c-ttl/log >/dev/null
third=$(exports_ttl)
check "and a stale one is" "$(( third - second ))" "1"

print "== server unreachable =="

# A failed fetch must not discard secrets the shell already had.
rm -rf /tmp/c-fallback
in_shell /tmp/c-fallback/env 'true' >/dev/null
touch -d '20 hours ago' /tmp/c-fallback/env
out=$(in_shell /tmp/c-fallback/env 'print "$GITHUB_TOKEN"' STUB_INFISICAL_FAIL=1)
check "stale cache still loads when fetch fails" "$out" "stub-github-token-not-a-real-pat"
check "failed fetch leaves cache intact" \
  "$([[ -s /tmp/c-fallback/env ]] && print yes || print no)" "yes"
check "failed fetch leaves no staged file" \
  "$(ls /tmp/c-fallback | grep -cE 'staged|\.raw\.')" "0"

rm -rf /tmp/c-nocache
out=$(env INFISICAL_CACHE=/tmp/c-nocache/env INFISICAL_PROJECT_ID="$PROJECT" STUB_INFISICAL_FAIL=1 \
  zsh -c "source $ZSHRC >/dev/null 2>&1; print still-usable" 2>/dev/null)
check "shell usable with no cache and no server" "$out" "still-usable"

out=$(env INFISICAL_CACHE=/tmp/c-nocache/env INFISICAL_PROJECT_ID="$PROJECT" STUB_INFISICAL_FAIL=1 \
  zsh -c "source $ZSHRC >/dev/null" 2>&1 | grep -c "secrets:")
check "and warns on stderr" "$out" "1"

print "== one environment per machine =="

out=$(in_shell /tmp/c-hostenv/env 'print "$INFISICAL_HOST_ENV"')
check "host env is the short hostname, lowercased" \
  "$out" "$(hostname -s | tr '[:upper:]' '[:lower:]')"

# WHICH_ENV is stamped by the stub with whichever environment it served, so it
# proves which candidate actually won rather than just that something loaded.
rm -rf /tmp/c-envhost
out=$(in_shell /tmp/c-envhost/env 'print "$WHICH_ENV"' \
  INFISICAL_HOST_ENV=allcode STUB_INFISICAL_ENVS="allcode default")
check "machine environment wins over the fallback" "$out" "allcode"

rm -rf /tmp/c-envskip; mkdir -p /tmp/c-envskip
in_shell /tmp/c-envskip/env 'true' INFISICAL_HOST_ENV=allcode \
  STUB_INFISICAL_ENVS="allcode default" STUB_INFISICAL_CALLS=/tmp/c-envskip/log >/dev/null
check "fallback not fetched when the machine has its own" \
  "$(grep -c 'env=default' /tmp/c-envskip/log)" "0"

rm -rf /tmp/c-envfall
out=$(in_shell /tmp/c-envfall/env 'print "$WHICH_ENV"' \
  INFISICAL_HOST_ENV=unknown-box STUB_INFISICAL_ENVS="default")
check "machine with no environment falls back to default" "$out" "default"

check "falling back leaves no staged file" \
  "$(ls /tmp/c-envfall | grep -c staged)" "0"

out=$(in_shell /tmp/c-envfall/env 'secrets-status' \
  INFISICAL_HOST_ENV=unknown-box STUB_INFISICAL_ENVS="default" \
  | grep -c 'environment: default (fallback')
check "status names the environment and why" "$out" "1"

# Neither the machine's environment nor the fallback exists.
rm -rf /tmp/c-envnone
out=$(env INFISICAL_CACHE=/tmp/c-envnone/env INFISICAL_PROJECT_ID="$PROJECT" \
  INFISICAL_HOST_ENV=unknown-box STUB_INFISICAL_ENVS="somewhere-else" \
  zsh -c "source $ZSHRC >/dev/null 2>&1; print ok" 2>/dev/null)
check "shell usable when nothing matches" "$out" "ok"
check "and writes no cache" \
  "$([[ -e /tmp/c-envnone/env ]] && print present || print absent)" "absent"

# Pinning is how a machine deliberately borrows another's secrets.
rm -rf /tmp/c-envpin
out=$(in_shell /tmp/c-envpin/env 'print "$WHICH_ENV"' \
  INFISICAL_ENV=staging INFISICAL_HOST_ENV=allcode \
  STUB_INFISICAL_ENVS="staging allcode default")
check "explicit INFISICAL_ENV pins the environment" "$out" "staging"

rm -rf /tmp/c-envpin2
env INFISICAL_CACHE=/tmp/c-envpin2/env INFISICAL_PROJECT_ID="$PROJECT" \
  INFISICAL_ENV=nonexistent INFISICAL_HOST_ENV=allcode \
  STUB_INFISICAL_ENVS="allcode default" \
  zsh -c "source $ZSHRC >/dev/null 2>&1" >/dev/null 2>&1
check "a pinned environment never falls back" \
  "$([[ -e /tmp/c-envpin2/env ]] && print present || print absent)" "absent"

print "== expired session =="

# The regression this guards: `infisical export` with no session writes an
# interactive picker to stdout, jq chokes on it, and the shell prints
# "jq: parse error: Invalid numeric literal".
rm -rf /tmp/c-expired
in_shell /tmp/c-expired/env 'true' >/dev/null
touch -d '20 hours ago' /tmp/c-expired/env

out=$(env INFISICAL_CACHE=/tmp/c-expired/env INFISICAL_PROJECT_ID="$PROJECT" \
  STUB_INFISICAL_EXPIRED=1 zsh -c "source $ZSHRC >/dev/null" 2>&1 | grep -c "parse error")
check "no jq parse error on expired session" "$out" "0"

out=$(in_shell /tmp/c-expired/env 'print "$GITHUB_TOKEN"' STUB_INFISICAL_EXPIRED=1)
check "cached secrets still load" "$out" "stub-github-token-not-a-real-pat"

check "expired fetch leaves cache intact" \
  "$([[ -s /tmp/c-expired/env ]] && print yes || print no)" "yes"
check "expired fetch leaves no staged file" \
  "$(ls /tmp/c-expired | grep -c staged)" "0"

out=$(env INFISICAL_CACHE=/tmp/c-expired/env INFISICAL_PROJECT_ID="$PROJECT" \
  STUB_INFISICAL_EXPIRED=1 zsh -c "source $ZSHRC >/dev/null" 2>&1 | grep -c "session expired")
check "warns that the session expired" "$out" "1"

# An expired session must never be reported as an unreachable server, since the
# fix for each is different.
out=$(in_shell /tmp/c-expired/env 'secrets-refresh 2>&1 >/dev/null' STUB_INFISICAL_EXPIRED=1 2>&1)
check "secrets-refresh names the real cause" \
  "$(print -r -- "$out" | grep -c 'session expired')" "1"

print "== revoked keys are stripped from authorized_keys =="

# Runs with startup loading off throughout: revoking a key must not depend on
# reaching, or being logged in to, the secrets server.
REVOKED=/opt/dotfiles/zsh/ssh-revoked-keys
revoked_line() { grep -v '^#' "$REVOKED" | sed -n "${1}p" }
purge() {
  in_shell /tmp/c-revoked/env 'true' INFISICAL_LOAD_AT_STARTUP=0 SSH_AUTHORIZED_KEYS="$1"
}

AK=/tmp/c-revoked/authorized_keys
rm -rf /tmp/c-revoked; mkdir -p /tmp/c-revoked
{
  print 'ssh-ed25519 AAAAC3KeptFirst first@host'
  revoked_line 1
  print 'from="10.0.0.1",no-pty '"$(revoked_line 2 | cut -d' ' -f1,2)"' renamed comment'
  print 'ssh-ed25519 AAAAC3KeptLast last@host'
} > "$AK"
chmod 644 "$AK"
purge "$AK"

check "revoked keys are gone, with options or a different comment" \
  "$(cat "$AK")" $'ssh-ed25519 AAAAC3KeptFirst first@host\nssh-ed25519 AAAAC3KeptLast last@host'
check "the rewritten file is private" "$(stat -c %a "$AK")" "600"

before=$(stat -c '%i %Y' "$AK")
purge "$AK" >/dev/null
check "a file with no revoked key is left untouched" "$(stat -c '%i %Y' "$AK")" "$before"

# Sourced directly because in_shell discards what startup prints.
revoked_line 1 > "$AK"
out=$(env INFISICAL_LOAD_AT_STARTUP=0 SSH_AUTHORIZED_KEYS="$AK" \
  zsh -c "setopt noclobber; source $ZSHRC 2>/dev/null" | grep -c 'removed 1 revoked key(s)')
check "a file holding only revoked keys is emptied" "$(wc -c < "$AK" | tr -d ' ')" "0"
check "and the shell says what it removed" "$out" "1"

purge /tmp/c-revoked/absent >/dev/null
check "no authorized_keys is created where there was none" \
  "$([[ -e /tmp/c-revoked/absent ]] && print present || print absent)" "absent"

print "== ssh key files =="

# Last two bytes as hex — proves a trailing newline is present exactly once,
# which ssh-keygen cares about and a naive jq -r would get wrong.
last2() { tail -c2 "$1" | od -An -tx1 | tr -d ' \n' }

SSHD=/tmp/c-sshdir
rm -rf /tmp/c-sshsync "$SSHD"
in_shell /tmp/c-sshsync/env 'true' INFISICAL_SSH_DIR="$SSHD" >/dev/null

check "secret key becomes a file of the same name" \
  "$(ls "$SSHD" 2>/dev/null | sort | tr '\n' ' ')" "config id_rsa id_rsa.pub "

check "private key mode" "$(stat -c %a "$SSHD/id_rsa")" "600"
check "public key mode"  "$(stat -c %a "$SSHD/id_rsa.pub")" "644"
check "config mode"      "$(stat -c %a "$SSHD/config")" "600"
check "ssh dir mode"     "$(stat -c %a "$SSHD")" "700"

# The fixture private key is 4 lines and already newline-terminated, so a
# doubled newline would show as 0a0a and an extra line.
check "multi-line key body intact" "$(wc -l < "$SSHD/id_rsa" | tr -d ' ')" "4"
check "no doubled trailing newline" "$(last2 "$SSHD/id_rsa")" "2d0a"

# The fixture config deliberately has no trailing newline; exactly one is added.
check "missing trailing newline added" "$(last2 "$SSHD/config")" "620a"
check "and only one" "$(wc -l < "$SSHD/config" | tr -d ' ')" "2"

check "sync leaves no staged file" "$(ls -a "$SSHD" | grep -c staged)" "0"
check "sync leaves no fetch temp" "$(ls /tmp/c-sshsync | grep -c ssh-fetch)" "0"

# Overwriting is the point: a stale local file must be replaced, and a loosened
# mode tightened back.
print 'stale' > "$SSHD/id_rsa"
chmod 666 "$SSHD/id_rsa"
rm -f /tmp/c-sshsync/env
in_shell /tmp/c-sshsync/env 'true' INFISICAL_SSH_DIR="$SSHD" >/dev/null
check "existing file is overwritten" "$(wc -l < "$SSHD/id_rsa" | tr -d ' ')" "4"
check "and its mode reset" "$(stat -c %a "$SSHD/id_rsa")" "600"

# Named separately from the in_shell default so the regression is visible: the
# sync reported "no /ssh folder" on every interactive shell until the redirects
# became >|, because > refuses to truncate a file that already exists.
SSHD5=/tmp/c-sshdir-noclobber
rm -rf /tmp/c-sshnc "$SSHD5"
out=$(env INFISICAL_CACHE=/tmp/c-sshnc/env INFISICAL_PROJECT_ID="$PROJECT" \
  INFISICAL_SSH_DIR="$SSHD5" \
  zsh -c "setopt noclobber
          source $ZSHRC >/dev/null 2>&1
          secrets-ssh-sync >/dev/null 2>&1
          print rc=\$?" 2>/dev/null)
check "sync succeeds under noclobber" "$out" "rc=0"
check "and still writes every file" \
  "$(ls "$SSHD5" 2>/dev/null | sort | tr '\n' ' ')" "config id_rsa id_rsa.pub "

print "== a deleted key comes back =="

# Every one of these runs with a max age set, because that is the only
# configuration where the question is interesting: when every shell fetches, a
# deleted key comes back for free. With a max age, deleting a key does not make
# the cache stale, so without the manifest the file stayed missing until the
# cache aged out — up to twelve hours with no key and no explanation.
SSHD6=/tmp/c-sshdir-restore
rm -rf /tmp/c-sshrestore "$SSHD6"
in_shell /tmp/c-sshrestore/env 'true' $TTL INFISICAL_SSH_DIR="$SSHD6" >/dev/null
check "manifest records what was written" \
  "$(sort /tmp/c-sshrestore/ssh-manifest 2>/dev/null | tr '\n' ' ')" "config id_rsa id_rsa.pub "

rm -f "$SSHD6/id_rsa"
in_shell /tmp/c-sshrestore/env 'true' $TTL INFISICAL_SSH_DIR="$SSHD6" >/dev/null
check "deleted key is restored on next shell" \
  "$([[ -f $SSHD6/id_rsa ]] && print yes || print no)" "yes"
check "and at the right mode" "$(stat -c %a "$SSHD6/id_rsa")" "600"

# Restoring must not have been a cache refetch — the cache was still fresh.
rm -rf /tmp/c-sshrestore2 /tmp/c-sshdir-restore2
in_shell /tmp/c-sshrestore2/env 'true' $TTL INFISICAL_SSH_DIR=/tmp/c-sshdir-restore2 \
  STUB_INFISICAL_CALLS=/tmp/c-sshrestore2/log >/dev/null
before=$(grep -c -- '--path=/ --env=' /tmp/c-sshrestore2/log)
rm -f /tmp/c-sshdir-restore2/id_rsa
in_shell /tmp/c-sshrestore2/env 'true' $TTL INFISICAL_SSH_DIR=/tmp/c-sshdir-restore2 \
  STUB_INFISICAL_CALLS=/tmp/c-sshrestore2/log >/dev/null
after=$(grep -c -- '--path=/ --env=' /tmp/c-sshrestore2/log)
check "restoring does not refetch the secrets cache" "$(( after - before ))" "0"

# With everything present, a fresh cache must still cost nothing.
before=$(grep -c -- '--path=/ssh' /tmp/c-sshrestore2/log)
in_shell /tmp/c-sshrestore2/env 'true' $TTL INFISICAL_SSH_DIR=/tmp/c-sshdir-restore2 \
  STUB_INFISICAL_CALLS=/tmp/c-sshrestore2/log >/dev/null
after=$(grep -c -- '--path=/ssh' /tmp/c-sshrestore2/log)
check "nothing missing means no ssh call at all" "$(( after - before ))" "0"

# A key dropped from the project must stop being looked for, or every shell
# would resync forever chasing a file that is never coming back.
check "manifest no longer lists a dropped key" \
  "$(grep -c 'SSH_PRIVATE_KEY' /tmp/c-sshrestore/ssh-manifest 2>/dev/null)" "0"

# The default configuration must restore it too, by simply fetching.
rm -rf /tmp/c-sshrestore3 /tmp/c-sshdir-restore3
in_shell /tmp/c-sshrestore3/env 'true' INFISICAL_SSH_DIR=/tmp/c-sshdir-restore3 >/dev/null
rm -f /tmp/c-sshdir-restore3/id_rsa
in_shell /tmp/c-sshrestore3/env 'true' INFISICAL_SSH_DIR=/tmp/c-sshdir-restore3 >/dev/null
check "and a live-fetching shell restores it as well" \
  "$([[ -f /tmp/c-sshdir-restore3/id_rsa ]] && print yes || print no)" "yes"

print "== a loosened mode is tightened back =="

# ssh refuses a key that others can read, so a file left at the wrong mode is
# as unusable as one that is missing. Modes used to be set only as a side
# effect of *writing* a file, which meant nothing enforced them on the shells
# that do not write: a fresh cache, an unreachable server, an expired session.
# A key chmod'ed 644 by a stray tool or a restored backup then stayed 644.
loosen() { chmod 644 "$1/id_rsa"; chmod 755 "$1" }

# A fresh cache does no fetch at all, so this is repaired locally or not at all.
SSHD7=/tmp/c-sshdir-modes
rm -rf /tmp/c-sshmodes "$SSHD7"
in_shell /tmp/c-sshmodes/env 'true' $TTL INFISICAL_SSH_DIR="$SSHD7" >/dev/null
loosen "$SSHD7"
in_shell /tmp/c-sshmodes/env 'true' $TTL INFISICAL_SSH_DIR="$SSHD7" >/dev/null
check "fresh cache still tightens the key" "$(stat -c %a "$SSHD7/id_rsa")" "600"
check "and the directory" "$(stat -c %a "$SSHD7")" "700"

# A public key is the one file here that is meant to stay readable; tightening
# everything to 600 would be just as wrong as leaving the private key at 644.
chmod 600 "$SSHD7/id_rsa.pub"
in_shell /tmp/c-sshmodes/env 'true' $TTL INFISICAL_SSH_DIR="$SSHD7" >/dev/null
check "public key is restored to 644, not 600" "$(stat -c %a "$SSHD7/id_rsa.pub")" "644"

# Repairing a mode needs no key material, so it must work with no server at
# all — which is exactly when a laptop most needs its key to be usable.
SSHD8=/tmp/c-sshdir-modes-offline
rm -rf /tmp/c-sshmodesoff "$SSHD8"
in_shell /tmp/c-sshmodesoff/env 'true' INFISICAL_SSH_DIR="$SSHD8" >/dev/null
loosen "$SSHD8"
in_shell /tmp/c-sshmodesoff/env 'true' INFISICAL_SSH_DIR="$SSHD8" \
  STUB_INFISICAL_FAIL=1 >/dev/null
check "offline shell tightens the key" "$(stat -c %a "$SSHD8/id_rsa")" "600"
check "and the directory" "$(stat -c %a "$SSHD8")" "700"

loosen "$SSHD8"
in_shell /tmp/c-sshmodesoff/env 'true' INFISICAL_SSH_DIR="$SSHD8" \
  STUB_INFISICAL_EXPIRED=1 >/dev/null
check "expired session tightens the key" "$(stat -c %a "$SSHD8/id_rsa")" "600"

# Cheap enough to do on every shell only if it stays local: no network call.
before=$(grep -c -- '--path=/ssh' /tmp/c-sshrestore2/log)
loosen /tmp/c-sshdir-restore2
in_shell /tmp/c-sshrestore2/env 'true' $TTL INFISICAL_SSH_DIR=/tmp/c-sshdir-restore2 \
  STUB_INFISICAL_CALLS=/tmp/c-sshrestore2/log >/dev/null
after=$(grep -c -- '--path=/ssh' /tmp/c-sshrestore2/log)
check "repairing a mode does not call the server" "$(( after - before ))" "0"

# Files this integration never wrote are none of its business, whatever their
# mode: ~/.ssh routinely holds keys that came from somewhere else.
print 'not ours' > "$SSHD7/id_ed25519"
chmod 644 "$SSHD7/id_ed25519"
in_shell /tmp/c-sshmodes/env 'true' $TTL INFISICAL_SSH_DIR="$SSHD7" >/dev/null
check "a file we never wrote is left alone" "$(stat -c %a "$SSHD7/id_ed25519")" "644"

print "== ssh file names cannot escape =="

SSHD2=/tmp/c-sshdir-hostile
rm -rf /tmp/c-sshhostile "$SSHD2" /pwned
in_shell /tmp/c-sshhostile/env 'true' INFISICAL_SSH_DIR="$SSHD2" \
  STUB_INFISICAL_SSH_HOSTILE=1 >/dev/null

check "the safe key is still written" \
  "$([[ -f $SSHD2/id_rsa ]] && print yes || print no)" "yes"
check "nothing escaped the ssh directory" \
  "$([[ -e /pwned || -e $SSHD2/nested || -e $SSHD2/.bashrc ]] && print escaped || print contained)" \
  "contained"
check "only the safe name was written" \
  "$(ls "$SSHD2" | sort | tr '\n' ' ')" "id_rsa "

out=$(env INFISICAL_CACHE=/tmp/c-sshhostile2/env INFISICAL_PROJECT_ID="$PROJECT" \
  INFISICAL_SSH_DIR=/tmp/c-sshdir-hostile2 STUB_INFISICAL_SSH_HOSTILE=1 \
  zsh -c "source $ZSHRC >/dev/null" 2>&1 | grep -c "unsafe file name")
check "each unsafe name is refused loudly" "$out" "3"

print "== ssh folder is optional =="

SSHD3=/tmp/c-sshdir-none
rm -rf /tmp/c-sshnone "$SSHD3"
out=$(env INFISICAL_CACHE=/tmp/c-sshnone/env INFISICAL_PROJECT_ID="$PROJECT" \
  INFISICAL_SSH_DIR="$SSHD3" STUB_INFISICAL_NO_SSH_FOLDER=1 \
  zsh -c "source $ZSHRC >/dev/null 2>&1; print ok" 2>/dev/null)
check "a project with no ssh folder still loads" "$out" "ok"
check "and no ssh directory is created" \
  "$([[ -e $SSHD3 ]] && print present || print absent)" "absent"

out=$(env INFISICAL_CACHE=/tmp/c-sshnone2/env INFISICAL_PROJECT_ID="$PROJECT" \
  INFISICAL_SSH_DIR=/tmp/c-sshdir-none2 STUB_INFISICAL_NO_SSH_FOLDER=1 \
  zsh -c "source $ZSHRC >/dev/null" 2>&1 | grep -c "ssh:")
check "and it says nothing at startup" "$out" "0"

# Secrets must never be exported into the environment as a side effect.
out=$(in_shell /tmp/c-sshenv/env 'print "${id_rsa:-unset}/${config:-unset}"' \
  INFISICAL_SSH_DIR=/tmp/c-sshdir-env)
check "ssh secrets do not become variables" "$out" "unset/unset"

print "== secrets-ssh-sync on demand =="

SSHD4=/tmp/c-sshdir-cmd
rm -rf /tmp/c-sshcmd "$SSHD4"
out=$(in_shell /tmp/c-sshcmd/env 'secrets-ssh-sync' INFISICAL_SSH_DIR="$SSHD4")
check "reports what it wrote and at which mode" \
  "$(print -r -- "$out" | grep -c 'id_rsa (600).*id_rsa.pub (644)')" "1"
check "wrote the files" \
  "$(ls "$SSHD4" 2>/dev/null | sort | tr '\n' ' ')" "config id_rsa id_rsa.pub "

out=$(in_shell /tmp/c-sshcmd/env 'secrets-ssh-sync 2>&1 >/dev/null' \
  INFISICAL_SSH_DIR=/tmp/c-sshdir-cmd2 STUB_INFISICAL_NO_SSH_FOLDER=1 2>&1)
check "says so when there is no ssh folder" \
  "$(print -r -- "$out" | grep -c 'no /ssh folder')" "1"

print "== missing dependencies degrade quietly =="

# jq is required to parse the export; without it the fragment must stand down
# rather than half-populate the environment.
rm -rf /tmp/c-nocli
out=$(env PATH=/usr/bin:/bin INFISICAL_CACHE=/tmp/c-nocli/env INFISICAL_PROJECT_ID="$PROJECT" \
  zsh -c "source $ZSHRC >/dev/null 2>&1; print ok" 2>/dev/null)
check "shell loads with infisical off PATH" "$out" "ok"
check "and writes no cache" \
  "$([[ -e /tmp/c-nocli/env ]] && print present || print absent)" "absent"

print ""
print "== $pass passed, $fail failed =="
(( fail == 0 ))
