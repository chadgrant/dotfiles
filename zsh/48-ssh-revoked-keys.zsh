# A key that has been retired must stop opening this machine, and nothing else
# takes it out of ~/.ssh/authorized_keys: the Infisical sync only ever writes
# files, and setup.sh runs once. So every shell strips the keys listed in
# ssh-revoked-keys, after 47-infisical so a synced authorized_keys that still
# carries one is cleaned in the same start.
#
# It needs no server and no login, only the two files, so it runs whether or
# not secrets are loaded. A machine whose only authorized key is revoked is
# left with none.
: ${SSH_AUTHORIZED_KEYS:=$HOME/.ssh/authorized_keys}

_ssh_revoked_keys_file=${${(%):-%N}:A:h}/ssh-revoked-keys

# The base64 key body is what identifies a key; the comment after it is free
# text and the options before it vary per machine.
_ssh_revoked_key_bodies() {
  local line
  local -a fields
  reply=()
  for line in ${(f)"$(<$_ssh_revoked_keys_file)"}; do
    [[ $line == \#* ]] && continue
    fields=( ${=line} )
    (( ${#fields} >= 2 )) && reply+=( $fields[2] )
  done
}

# True when any word of an authorized_keys line is a revoked key body.
_ssh_line_is_revoked() {
  local field
  for field in ${=1}; do
    (( ${revoked[(Ie)$field]} )) && return 0
  done
  return 1
}

_ssh_remove_revoked_keys() {
  [[ -f $SSH_AUTHORIZED_KEYS && -r $_ssh_revoked_keys_file ]] || return 0

  local -a reply revoked lines kept
  _ssh_revoked_key_bodies
  revoked=( $reply )

  local line
  lines=( "${(@f)$(<$SSH_AUTHORIZED_KEYS)}" )
  for line in "${lines[@]}"; do
    _ssh_line_is_revoked "$line" || kept+=( "$line" )
  done

  local -i removed=$(( ${#lines} - ${#kept} ))
  (( removed )) || return 0

  # Staged at its final mode and renamed into place, so sshd never reads a
  # half-written file. >| because an interactive shell usually has noclobber.
  local staged="$SSH_AUTHORIZED_KEYS.staged.$$"
  {
    : >| "$staged" && chmod 600 "$staged" || return 1
    (( ${#kept} )) && print -rl -- "${kept[@]}" >| "$staged"
    mv -f "$staged" "$SSH_AUTHORIZED_KEYS" || return 1
  } always {
    rm -f "$staged"
  }

  print "ssh: removed $removed revoked key(s) from $SSH_AUTHORIZED_KEYS"
}

_ssh_remove_revoked_keys \
  || print -u2 "ssh: could not remove revoked keys from $SSH_AUTHORIZED_KEYS"
