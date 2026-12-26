#!/bin/bash
# UPDATE TOOLKIT, OR GO BACK. Run on REACT-NODES:
#   bash ~/REPOS_PROD/toolkit/update-toolkit.sh dev         newest code from GitHub
#   bash ~/REPOS_PROD/toolkit/update-toolkit.sh staging     newest code from GitHub
#   bash ~/REPOS_PROD/toolkit/update-toolkit.sh prod        the version that runs on STAGING, after a backup
#   bash ~/REPOS_PROD/toolkit/update-toolkit.sh prod undo   back to the version before the last update (also: dev, staging)
#
# The old version keeps running while the new one is built. If the new one does not
# become healthy, the old one is put back by itself.
set -euo pipefail

site=${1:-}
action=${2:-update}
usage() { sed -n '3,6s/^# *//p' "$0"; exit 1; }
case "$site" in
  dev)     host=horror-pops;   address=dev.toolkit.pit;     services="web worker tailwind" ;;
  staging) host=horror-pops;   address=staging.toolkit.pit; services="web worker" ;;
  prod)    host=django-models; address=toolkit.pit;         services="web worker" ;;
  *) usage ;;
esac
case "$action" in update | undo) ;; *) usage ;; esac

on() { ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 "$@"; }
healthy() { [ "$(curl -s -o /dev/null -m 10 -w '%{http_code}' "https://$1/health/")" = 200 ]; }

want=main
if [ "$action" = update ] && [ "$site" = prod ]; then
  healthy staging.toolkit.pit || { echo "STOPPED: STAGING is not healthy, so PROD was not changed."; exit 1; }
  want=$(on -n horror-pops "sudo -n -iu toolkit git -C /srv/toolkit/staging rev-parse HEAD")
  have=$(on -n "$host" "sudo -n -iu toolkit sh -c 'cd /srv/toolkit/prod && cat .git/toolkit-running 2>/dev/null || git -C /srv/toolkit/prod rev-parse HEAD'")
  if [ "$want" != "$have" ]; then
    echo "=== BACKUP FIRST ==="
    bash ~/backup-toolkit-prod.sh
  fi
fi

status=0
on "$host" "sudo -n -iu toolkit bash -s -- $site $action $want $services" <<'HOST' || status=$?
main() {
  site=$1 action=$2 want=$3
  shift 3
  cd "/srv/toolkit/$site" || return 1
  log=/tmp/toolkit-$site-update.log
  state=.git/toolkit-before-update
  # The version that really runs. After an interrupted update the code in this
  # folder can already be newer than that.
  running=.git/toolkit-running
  [ -s "$running" ] || git rev-parse HEAD > "$running"
  : > "$log"
  migrations() { docker compose exec -T db psql -U postgres -X -qAt -c "select count(*) from django_migrations"; }
  images() { for s in "$@"; do if [ "$s" != tailwind ] || [ "$site" = dev ]; then echo "toolkit-$site-$s"; fi; done; }
  start() { docker compose up -d --no-build --wait --wait-timeout 300 "$@" >> "$log" 2>&1; }
  # Each kept image is labelled with the full commit it was built from, so code and
  # image can never be mixed up, not even after a failed update.
  use_images() { local v=$1 i; shift; for i in $(images "$@"); do docker tag "$i:$v" "$i:latest" || return 1; done; }
  go_back() { local v=$1; shift; use_images "$v" "$@" && git reset -q --hard "$v" && start "$@" && echo "$v" > "$running"; }

  if [ "$action" = undo ]; then
    [ -s "$state" ] || { echo "Nothing to undo: there is no earlier version of $site."; return 1; }
    read -r old count < "$state"
    echo "=== BACK TO THE VERSION BEFORE THE LAST UPDATE ==="
    git --no-pager log -1 --format="now:  %h %s" "$(cat "$running")"
    git --no-pager log -1 --format="back: %h %s" "$old"
    changed=$(migrations)
    if go_back "$old" "$@"; then echo "START OK"; else echo "START FAILED"; tail -n 20 "$log"; docker compose logs --tail 25 web; return 1; fi
    rm "$state"
    if [ "$changed" != "$count" ]; then echo "NOTE: the update also changed the database, and that is still there."; return 3; fi
    return 0
  fi

  git fetch -q origin main || { echo "STOPPED: GitHub did not answer. Nothing was changed."; return 1; }
  [ "$want" != main ] || want=$(git rev-parse origin/main)
  old=$(cat "$running")
  if [ "$old" = "$want" ]; then echo "Already up to date: $(git log -1 --format='%h %s')"; return 0; fi
  git merge-base --is-ancestor "$old" "$want" || { echo "STOPPED: $site has a version that is not part of the new one. Nothing was changed."; return 1; }
  echo "=== WHAT IS NEW ==="
  git --no-pager log --oneline "$old..$want"
  count=$(migrations)
  [ -n "$count" ] || { echo "STOPPED: the database did not answer. Nothing was changed."; return 1; }
  for i in $(images "$@"); do docker image inspect "$i:$old" > /dev/null 2>&1 || docker tag "$i:latest" "$i:$old" || return 1; done
  git merge -q --ff-only "$want" || { echo "STOPPED: git could not switch to the new version. The old one is still running."; return 1; }

  echo "=== BUILD, THE OLD VERSION KEEPS RUNNING ==="
  docker compose --progress plain build "$@" >> "$log" 2>&1 &
  job=$!
  while kill -0 $job 2> /dev/null; do
    sleep 15
    echo "$(date +%T) building: $(tail -n 1 "$log" | cut -c1-90)"
  done
  if ! wait $job; then
    echo "BUILD FAILED. The old version is still running and was not touched."
    tail -n 25 "$log"
    git reset -q --hard "$old"
    use_images "$old" "$@"
    return 1
  fi

  echo "=== START THE NEW VERSION ==="
  if start "$@" && { [ "$site" != dev ] || docker compose exec -T web uv run --no-sync -m manage migrate --noinput >> "$log" 2>&1; }; then
    # Only the version before this one is kept. Drop the label of the one before that.
    if [ -s "$state" ]; then
      read -r older _ < "$state"
      if [ "$older" != "$old" ]; then for i in $(images "$@"); do docker image rm "$i:$older" > /dev/null 2>&1; done; fi
    fi
    echo "$old $count" > "$state"
    echo "$want" > "$running"
    echo "START OK"
    docker compose ps --format "{{.Name}} | {{.Status}}"
    echo "Now running: $(git log -1 --format='%h %s')"
    return 0
  fi
  echo "THE NEW VERSION DID NOT START. Putting the old one back."
  docker compose logs --tail 25 web
  if go_back "$old" "$@"; then echo "THE OLD VERSION RUNS AGAIN: $(git log -1 --format='%h %s')"; else echo "THE OLD VERSION DID NOT START EITHER"; tail -n 20 "$log"; fi
  if [ "$(migrations)" != "$count" ]; then echo "NOTE: the update also changed the database, and that is still there."; return 3; fi
  return 1
}
main "$@" < /dev/null 2>&1
HOST

if healthy "$address"; then echo "https://$address is healthy"; else echo "https://$address IS NOT HEALTHY"; status=1; fi
if [ "$status" = 3 ]; then
  echo "If something does not work, the database may need to go back too:"
  echo "  bash ~/restore-horror-pops.sh restore toolkit-$site"
  if [ "$site" = prod ]; then echo "It offers the backup that was made just before the update."; fi
  echo "Anything added since that backup is then lost."
fi
if [ "$status" = 0 ] || { [ "$status" = 3 ] && [ "$action" = undo ]; }; then
  echo "ALL DONE"
else
  echo "NOT DONE. Paste this output into Claude."
fi
exit "$status"
