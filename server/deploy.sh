#!/usr/bin/env bash
#
# Deploy the server to production, with a way back.
#
# Before this existed, deployment was an rsync typed from memory and there was no way
# back at all: /root/nursecall_backend is not a git repository, so a bad release could
# only be fixed by remembering what the good one looked like. That is a bad position to
# be in at 2am with four wards running.
#
# What it does, in order, stopping at the first failure:
#   1. refuses to run with uncommitted changes or a red test suite
#   2. snapshots the live code and the database
#   3. rsyncs the new code
#   4. installs the pinned dependencies (requirements.lock) into the server's venv
#   5. runs migrations
#   6. restarts and health-checks
#   7. on any failure after step 3, puts the old code back and restarts
#
# Step 4 is the one thing a rollback does not undo: the venv is not snapshotted, so a
# rolled-back release runs the old code against the newly installed packages. That is
# the right way round -- the lock only ever moves forward with the code that needs it --
# but it is why the lock must stay installable on the server's Python.
#
#   ./server/deploy.sh              # the whole thing
#   ./server/deploy.sh --dry-run    # show what would be copied, change nothing
#   ./server/deploy.sh --rollback   # go back to the most recent snapshot
#
set -euo pipefail

HOST="${NURSECALL_HOST:-root@67.205.171.93}"
SSH_KEY="${NURSECALL_SSH_KEY:-$HOME/docean}"
REMOTE_DIR=/root/nursecall_backend
SNAPSHOT_DIR=/root/nursecall_releases
HEALTH_URL="${NURSECALL_HEALTH_URL:-https://nurcecall.boos.uz/health}"
KEEP_SNAPSHOTS=5

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SSH=(ssh -i "$SSH_KEY" "$HOST")

# Never overwrite what only lives on the server: its secrets, its uploads, its venv,
# and the dashboard build (which this script builds and sends separately).
RSYNC_EXCLUDES=(
  --exclude='.venv/'
  --exclude='__pycache__/'
  --exclude='.env'
  --exclude='*.log'
  --exclude='static/'
  --exclude='dashboard/'
  --exclude='firebase-service-account.json'
  --exclude='tests/'
  --exclude='.pytest_cache/'
  --exclude='backups_dump/'
)

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31mXATO: %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- rollback

rollback_to_latest() {
  say "Oldingi versiyaga qaytarilmoqda"
  "${SSH[@]}" bash -se <<REMOTE
set -euo pipefail
latest=\$(find "$SNAPSHOT_DIR" -mindepth 2 -maxdepth 2 -name .snapshot-complete -print 2>/dev/null | sort | tail -1 || true)
latest=\${latest%/.snapshot-complete}/
[ "\$latest" != "/" ] || { echo "snapshot topilmadi"; exit 1; }
[ -f "\${latest}.snapshot-complete" ] || { echo "snapshot tugallanmagan"; exit 1; }
echo "qaytarilmoqda: \$latest"
rsync -a --delete \
  --exclude='.venv/' --exclude='.env' --exclude='static/' --exclude='db.sql.gz' --exclude='.snapshot-complete' --exclude='.static-files' \
  --exclude='firebase-service-account.json' \
  "\$latest" "$REMOTE_DIR/"
# Restore static assets without deleting APKs uploaded after the snapshot.
rsync -a --files-from="\${latest}.static-files" "\${latest}static/" "$REMOTE_DIR/static/"
systemctl restart nursecall-api
REMOTE
  sleep 3
  check_health || fail "qaytarilgandan keyin ham sog'lik tekshiruvi o'tmadi — qo'lda ko'rish kerak"
  say "Qaytarildi va ishlayapti"
}

check_health() {
  # /health executes SELECT 1; authentication failures cannot prove DB health.
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$HEALTH_URL" || echo 000)
  [[ "$code" == "200" ]]
}

if [[ "${1:-}" == "--rollback" ]]; then
  rollback_to_latest
  exit 0
fi

DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true

# ------------------------------------------------------------ preflight

say "Tekshiruvlar"

cd "$REPO_ROOT"
if [[ -n "$(git status --porcelain -- server web-dashboard)" ]]; then
  git status --short -- server web-dashboard
  $DRY_RUN || fail "commit qilinmagan o'zgarishlar bor — avval commit qiling"
fi

GIT_SHA=$(git rev-parse --short HEAD)
echo "commit: $GIT_SHA"

if [[ -d server/.venv ]]; then
  ( cd server && .venv/bin/python -m pytest -q ) || fail "server testlari o'tmadi"
else
  fail "server/.venv yo‘q — testlarsiz deploy qilinmaydi"
fi

say "Dashboard yig'ilmoqda"
( cd web-dashboard && npm run build >/dev/null ) || fail "dashboard yig'ilmadi"

if $DRY_RUN; then
  say "DRY RUN — yuborilmaydi, faqat farqlar"
  rsync -rcni "${RSYNC_EXCLUDES[@]}" -e "ssh -i $SSH_KEY" server/ "$HOST:$REMOTE_DIR/"
  exit 0
fi

# ------------------------------------------------------------- snapshot

STAMP=$(date +%Y%m%d_%H%M%S)
say "Zaxira nusxa olinmoqda ($STAMP)"
"${SSH[@]}" bash -se <<REMOTE
set -euo pipefail
mkdir -p "$SNAPSHOT_DIR/$STAMP"
rsync -a --exclude='.venv/' --exclude='__pycache__/' "$REMOTE_DIR/" "$SNAPSHOT_DIR/$STAMP/"
# A database snapshot too: a migration is the one step a code rollback cannot undo.
PGPASSFILE=/root/.pgpass pg_dump -h 127.0.0.1 -U nursecall nursecall_db \
  | gzip > "$SNAPSHOT_DIR/$STAMP/db.sql.gz"
ls -1d "$SNAPSHOT_DIR"/*/ | sort | head -n -$KEEP_SNAPSHOTS | xargs -r rm -rf
REMOTE

# Only source-controlled assets are restored; uploaded APKs are never overwritten.
( cd "$REPO_ROOT/server/static" && git ls-files ) \
  | "${SSH[@]}" "cat > '$SNAPSHOT_DIR/$STAMP/.static-files'"
"${SSH[@]}" "touch '$SNAPSHOT_DIR/$STAMP/.snapshot-complete'"

# ---------------------------------------------------------------- deploy

# Covers rsync and static uploads as well as migration/restart failures. The DB
# is never restored automatically: doing so would erase calls arriving meanwhile.
deploy_failed() {
  local code="$1"
  trap - ERR INT TERM
  rollback_to_latest
  fail "deploy xato ($code): kod qaytarildi; baza migratsiyalari saqlanadi"
}
trap 'deploy_failed $?' ERR
trap 'deploy_failed 130' INT
trap 'deploy_failed 143' TERM

say "Kod yuborilmoqda"
rsync -rc --delete "${RSYNC_EXCLUDES[@]}" -e "ssh -i $SSH_KEY" server/ "$HOST:$REMOTE_DIR/"
rsync -rc --delete -e "ssh -i $SSH_KEY" web-dashboard/dist/ "$HOST:$REMOTE_DIR/dashboard/"

# static/ is excluded above and then handled here, separately and WITHOUT --delete.
# The directory holds two different kinds of thing: files that live in git (the
# landing page, the favicons) and files that only ever exist on the server (the
# APKs, which are 50MB and are uploaded after a build). Excluding the whole
# directory protected the second kind and silently never deployed the first --
# which is how an edited landing page sat in git for a day without reaching
# production. Listing git's own files is what keeps the two apart.
# `git ls-files` run from inside the directory already prints paths relative to
# it, so no rewriting is needed. The first version of this piped through `sed -z`,
# which exists in GNU sed and not in the BSD sed macOS ships -- it failed on the
# machine that runs this script, which is the only machine that runs this script.
say "static/ dagi versiyalangan fayllar"
( cd "$REPO_ROOT/server/static" && git ls-files ) \
  | rsync -rc --files-from=- -e "ssh -i $SSH_KEY" \
      "$REPO_ROOT/server/static/" "$HOST:$REMOTE_DIR/static/"

say "Kutubxonalar, migratsiya va qayta ishga tushirish"
if ! "${SSH[@]}" bash -se <<REMOTE
set -euo pipefail
cd "$REMOTE_DIR"
# Before this step existed a release that added a dependency only worked if somebody
# had remembered to pip install it on the server by hand. Pinned to the lock, so the
# server runs what the tests ran; a no-op (a few seconds) when nothing changed.
.venv/bin/python -m pip install --quiet --disable-pip-version-check -r requirements.lock
.venv/bin/alembic upgrade head
systemctl restart nursecall-api
REMOTE
then
  deploy_failed 1
fi

say "Sog'lik tekshiruvi"
for attempt in 1 2 3 4 5; do
  sleep 2
  if check_health; then
    say "Tayyor — $GIT_SHA ishlayapti"
    "${SSH[@]}" "echo '$(date -Iseconds) $GIT_SHA' >> $SNAPSHOT_DIR/deployed.log"
    trap - ERR INT TERM
    exit 0
  fi
  echo "  urinish $attempt: hali javob yo'q"
done

deploy_failed 1
