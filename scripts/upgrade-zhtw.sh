#!/usr/bin/env bash
# 繁中版一鍵升級：把原專案（origin）的新版本合併進來，補齊繁中翻譯，
# 重建內嵌前端的後端與本地映像 pojun-local:zhtw，再用 docker compose 重啟。
#
# 用法（在專案根目錄）：
#   scripts/upgrade-zhtw.sh                 升級到原專案 main 上最新的版本 tag
#   scripts/upgrade-zhtw.sh --version v0.4.150   升級到指定版本
#   scripts/upgrade-zhtw.sh --check         只檢查環境並顯示會升級到哪個版本，不做任何修改
#   scripts/upgrade-zhtw.sh --rebuild       不合併程式碼，只用目前程式碼重建映像並重啟
#
# 其他選項：
#   --no-restart    建好映像但不重啟容器（之後自行執行 docker compose up -d）
#   --skip-backup   不備份資料庫、不保留舊映像標籤
#   --push          完成後執行 git push fork main
#   -h, --help      顯示說明
#
# 環境變數：
#   POJUN_UPSTREAM_REMOTE   原專案 remote 名稱（預設 origin）
#   POJUN_FORK_REMOTE       自己 fork 的 remote 名稱（預設 fork，只在 --push 用到）
#   POJUN_BASE_IMAGE        官方映像（預設 ghcr.io/chu0119/pojun）
#   POJUN_LOCAL_IMAGE       本地繁中映像名稱（預設 pojun-local）
#   POJUN_BACKUP_DIR        資料庫備份目錄（預設 ~/pojun-backups）
#
# 合併有衝突時腳本會停下來並列出衝突檔案：解完衝突、git add、git commit 後，
# 重新執行同一個指令即可，已合併的部分會自動略過。
set -euo pipefail

UPSTREAM="${POJUN_UPSTREAM_REMOTE:-origin}"
FORK="${POJUN_FORK_REMOTE:-fork}"
BASE_IMAGE="${POJUN_BASE_IMAGE:-ghcr.io/chu0119/pojun}"
LOCAL_IMAGE="${POJUN_LOCAL_IMAGE:-pojun-local}"
LOCAL_TAG="zhtw"
BACKUP_DIR="${POJUN_BACKUP_DIR:-$HOME/pojun-backups}"

TARGET_TAG=""
MODE="upgrade" # upgrade | check | rebuild
RESTART=1
BACKUP=1
PUSH=0

info() { printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok() { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*" >&2; }
die() { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
step() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --version) [ $# -ge 2 ] || die "--version 需要版本號，例如 v0.4.150"; TARGET_TAG="$2"; shift ;;
    --version=*) TARGET_TAG="${1#--version=}" ;;
    --check) MODE="check" ;;
    --rebuild) MODE="rebuild" ;;
    --no-restart) RESTART=0 ;;
    --skip-backup) BACKUP=0 ;;
    --push) PUSH=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知選項：$1（用 --help 看說明）" ;;
  esac
  shift
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# ---------------------------------------------------------------- 1. 環境檢查
step "1. 環境檢查"
for cmd in git node npm go docker rsync curl; do
  command -v "$cmd" >/dev/null 2>&1 || die "找不到指令 $cmd，請先安裝"
done
docker info >/dev/null 2>&1 || die "Docker 沒有在執行，請先啟動 Docker Desktop"
[ -f scripts/gen-zh-tw.mjs ] || die "找不到 scripts/gen-zh-tw.mjs：這份程式碼不是繁中版"
git remote get-url "$UPSTREAM" >/dev/null 2>&1 || die "找不到原專案 remote「$UPSTREAM」"

branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$branch" = "main" ] || die "目前在分支 $branch，請先 git switch main"
[ -f .git/MERGE_HEAD ] && die "上次合併還沒完成：請解完衝突、git add、git commit 後再執行"

# 只允許 docker-compose.yml 有未 commit 的修改（本機連接埠設定），其他修改要先處理。
dirty="$(git status --porcelain --untracked-files=no | awk '{print $2}' | grep -v '^docker-compose.yml$' || true)"
[ -z "$dirty" ] || die "有未 commit 的修改，請先 commit 或 stash：
$dirty"

case "$(docker info --format '{{.Architecture}}')" in
  aarch64|arm64) ARCH="arm64" ;;
  x86_64|amd64) ARCH="amd64" ;;
  *) die "不支援的 Docker 架構：$(docker info --format '{{.Architecture}}')" ;;
esac

if [ -f .env ]; then
  env_tag="$(grep -E '^POJUN_TAG=' .env | tail -1 | cut -d= -f2- || true)"
  env_img="$(grep -E '^POJUN_IMAGE=' .env | tail -1 | cut -d= -f2- || true)"
  if [ "$env_tag" != "$LOCAL_TAG" ] || [ "$env_img" != "$LOCAL_IMAGE" ]; then
    warn ".env 沒有設定 POJUN_IMAGE=$LOCAL_IMAGE、POJUN_TAG=$LOCAL_TAG，docker compose 不會使用繁中版"
  fi
fi
ok "環境正常（架構 linux/$ARCH）"

# ---------------------------------------------------------------- 2. 決定版本
step "2. 決定目標版本"
info "從 $UPSTREAM 取得最新程式碼與版本標籤…"
git -c http.proxy= -c https.proxy= fetch "$UPSTREAM" --tags --quiet || die "git fetch $UPSTREAM 失敗（網路或代理問題，可稍後重試）"

if [ "$MODE" = "rebuild" ]; then
  TARGET_TAG="$(git describe --tags --abbrev=0 HEAD 2>/dev/null || true)"
  [ -n "$TARGET_TAG" ] || die "目前程式碼找不到版本標籤，請用 --version 指定"
elif [ -z "$TARGET_TAG" ]; then
  TARGET_TAG="$(git describe --tags --abbrev=0 "$UPSTREAM/main")"
fi
case "$TARGET_TAG" in v*) ;; *) TARGET_TAG="v$TARGET_TAG" ;; esac
git rev-parse -q --verify "refs/tags/$TARGET_TAG" >/dev/null || die "找不到版本標籤 $TARGET_TAG"
VER="${TARGET_TAG#v}"
BUILD_VERSION="$VER-zhtw"

current_tag="$(git describe --tags --abbrev=0 HEAD 2>/dev/null || echo '未知')"
info "目前程式碼版本：$current_tag"
info "目標版本：      $TARGET_TAG（映像版本將是 $BUILD_VERSION）"
# 淺層 clone（git clone --depth）可能缺少共同祖先，合併會被拒絕：先補抓完整歷史。
if ! git merge-base HEAD "$TARGET_TAG" >/dev/null 2>&1; then
  if [ "$(git rev-parse --is-shallow-repository)" = "true" ]; then
    info "本機是淺層 clone，補抓完整歷史（只需一次）…"
    git -c http.proxy= -c https.proxy= fetch --unshallow "$UPSTREAM" --tags --quiet \
      || die "補抓歷史失敗：請執行 git fetch --unshallow $UPSTREAM 後再試"
  fi
  git merge-base HEAD "$TARGET_TAG" >/dev/null 2>&1 \
    || die "目前程式碼和 $TARGET_TAG 沒有共同歷史，無法合併"
fi
NEED_MERGE=1
if git merge-base --is-ancestor "$TARGET_TAG" HEAD; then
  NEED_MERGE=0
  info "程式碼已包含 $TARGET_TAG，略過合併"
else
  git --no-pager log --oneline "HEAD..$TARGET_TAG" | head -20
fi

if [ "$MODE" = "check" ]; then
  ok "檢查完成（--check 模式，沒有做任何修改）"
  exit 0
fi

# ---------------------------------------------------------------- 3. 備份
step "3. 備份"
if [ "$BACKUP" = "1" ]; then
  stamp="$(date +%Y%m%d-%H%M%S)"
  if docker compose ps --status running --services 2>/dev/null | grep -qx postgres; then
    mkdir -p "$BACKUP_DIR" && chmod 700 "$BACKUP_DIR"
    dump="$BACKUP_DIR/pojun-$stamp-before-$TARGET_TAG.sql"
    info "備份資料庫到 $dump"
    # 備份含完整資料（含敏感內容）：只允許自己讀寫。
    (umask 077 && docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' >"$dump") \
      || die "資料庫備份失敗（可用 --skip-backup 略過，不建議）"
    ok "資料庫備份完成（$(du -h "$dump" | cut -f1)）"
  else
    warn "postgres 容器沒有在執行，略過資料庫備份"
  fi
  if docker image inspect "$LOCAL_IMAGE:$LOCAL_TAG" >/dev/null 2>&1; then
    docker tag "$LOCAL_IMAGE:$LOCAL_TAG" "$LOCAL_IMAGE:$LOCAL_TAG-backup-$stamp"
    ok "舊映像另存為 $LOCAL_IMAGE:$LOCAL_TAG-backup-$stamp（回滾用）"
  fi
else
  warn "依 --skip-backup 略過備份"
fi

# ---------------------------------------------------------------- 4. 合併
step "4. 合併原專案程式碼"
if [ "$NEED_MERGE" = "1" ]; then
  stashed=0
  if ! git diff --quiet -- docker-compose.yml; then
    git stash push --quiet -m "upgrade-zhtw: 本機 docker-compose.yml" -- docker-compose.yml
    stashed=1
    info "暫存本機 docker-compose.yml 修改"
  fi
  if ! git merge --no-edit "$TARGET_TAG"; then
    conflicts="$(git diff --name-only --diff-filter=U)"
    [ "$stashed" = "1" ] && warn "本機 docker-compose.yml 修改暫存在 git stash，重新執行本腳本時會自動取回"
    [ -n "$conflicts" ] || die "git merge 失敗（原因見上方訊息），程式碼沒有被修改"
    warn "合併有衝突，衝突檔案："
    printf '%s\n' "$conflicts" >&2
    die "請解完衝突（兩邊都保留：原專案內容 + zh-TW 相關行；zh-TW.json 以原專案為準即可，之後會自動補齊），
git add 衝突檔案、git commit，再重新執行本腳本"
  fi
  if [ "$stashed" = "1" ]; then
    git stash pop --quiet || die "還原 docker-compose.yml 時有衝突，請手動處理 git stash 後再執行"
    info "已還原本機 docker-compose.yml 修改"
  fi
  ok "已合併 $TARGET_TAG"
else
  info "不需要合併"
fi
# 上次因衝突中斷時，本機 docker-compose.yml 修改還留在 stash：合併完成後自動取回。
if git stash list -n 1 --format=%gs | grep -q "upgrade-zhtw: 本機 docker-compose.yml" \
  && git diff --quiet -- docker-compose.yml; then
  git stash pop --quiet || die "還原 docker-compose.yml 時有衝突，請手動處理 git stash 後再執行"
  info "已取回上次暫存的本機 docker-compose.yml 修改"
fi

# ---------------------------------------------------------------- 5. 翻譯
step "5. 補齊繁中翻譯"
node scripts/gen-zh-tw.mjs
node scripts/sync-i18n.mjs >/dev/null
node scripts/i18n-check.mjs
if ! git diff --quiet -- i18n/locales/zh-TW.json web/src/lib/i18n/dictionaries/; then
  git add i18n/locales/zh-TW.json web/src/lib/i18n/dictionaries/
  git commit --quiet -m "chore(i18n): 同步 $TARGET_TAG 繁中翻譯"
  ok "已 commit 新增的繁中翻譯（可用 git show HEAD 檢視，不滿意就改 i18n/locales/zh-TW.json）"
else
  info "翻譯沒有變動"
fi

# ---------------------------------------------------------------- 6. 後端檢查
step "6. 檢查後端"
go build ./...
go test ./i18n/ -count=1
ok "後端建置與 i18n 測試通過"

# ---------------------------------------------------------------- 7. 前端
step "7. 建置前端"
(
  cd web
  npm ci --no-audit --no-fund
  NEXT_EXPORT=1 npx next build
  npx tsc --noEmit # 放在 build 之後：build 會產生 tsc 需要的型別宣告
)
ok "前端建置完成"

# ---------------------------------------------------------------- 8. 後端程式
step "8. 建置內嵌前端的後端程式（linux/$ARCH，版本 $BUILD_VERSION）"
mkdir -p server/webui/dist
rsync -a --delete web/out/ server/webui/dist/
POJUN_SKIP_FRONTEND=1 POJUN_SKIP_NPM_CI=1 POJUN_COMPRESS=off POJUN_PACKAGE=0 \
  POJUN_BUILD_VERSION="$BUILD_VERSION" ./build.sh --target "linux/$ARCH"
bin_dir="dist/pojun-linux-$ARCH"
[ -x "$bin_dir/pojun" ] && [ -x "$bin_dir/pojun-hostd" ] || die "找不到建置產物 $bin_dir/pojun"

# ---------------------------------------------------------------- 9. 映像
step "9. 建置繁中映像"
base="$BASE_IMAGE:$TARGET_TAG"
info "下載官方映像 $base（當作底層，工具與啟動腳本與新版本一致）"
docker pull "$base" || die "下載 $base 失敗；若官方還沒發布這個版本的映像，請稍後再試"
img_dir="dist/zhtw-image"
rm -rf "$img_dir"
mkdir -p "$img_dir"
cp "$bin_dir/pojun" "$bin_dir/pojun-hostd" "$img_dir/"
cat >"$img_dir/Dockerfile" <<EOF
# 由 scripts/upgrade-zhtw.sh 產生：官方 $TARGET_TAG 映像 + 繁中版 pojun / pojun-hostd
FROM $base
COPY pojun /app/pojun
COPY pojun-hostd /app/pojun-hostd
RUN chmod +x /app/pojun /app/pojun-hostd
EOF
docker build -t "$LOCAL_IMAGE:$LOCAL_TAG" -t "$LOCAL_IMAGE:$LOCAL_TAG-$VER" "$img_dir"
ok "映像完成：$LOCAL_IMAGE:$LOCAL_TAG（另有版本標籤 $LOCAL_IMAGE:$LOCAL_TAG-$VER）"

# ---------------------------------------------------------------- 10. 重啟
step "10. 重啟容器"
if [ "$RESTART" = "1" ]; then
  warn "重啟會讓執行中的任務跟著重啟一次（資料不會遺失）"
  docker compose up -d
  hostport="$(docker compose port pojun 8787 2>/dev/null | tail -1 || true)"
  url="http://${hostport:-127.0.0.1:8787}/"
  info "等待服務啟動：$url"
  code=""
  for _ in $(seq 1 60); do
    code="$(curl -s -o /dev/null -w '%{http_code}' "$url" || true)"
    [ "$code" = "200" ] && break
    sleep 2
  done
  [ "$code" = "200" ] || die "服務沒有在 2 分鐘內回應，請查看：docker compose logs pojun"
  running="$(docker compose logs pojun 2>&1 | grep -o "版本 [^ ]*" | tail -1 || true)"
  ok "服務已啟動：$url（$running）"
else
  info "依 --no-restart 不重啟；要套用請執行：docker compose up -d"
fi

# ---------------------------------------------------------------- 11. 推送
step "11. 推送到 fork"
if [ "$PUSH" = "1" ]; then
  git -c http.proxy= -c https.proxy= push "$FORK" main
  ok "已推送到 $FORK"
else
  info "要推送到你的 fork 請執行：git push $FORK main"
fi

printf '\n'
ok "完成：$TARGET_TAG 繁中版"
cat <<EOF

出問題要回滾：
  1. 把 .env 的 POJUN_TAG 改成之前的備份標籤（docker images $LOCAL_IMAGE 可列出），再 docker compose up -d
  2. 若新版本改了資料庫結構，先用 $BACKUP_DIR 裡的備份還原資料庫
資料庫備份每次約數百 MB，確認升級沒問題後可刪除 $BACKUP_DIR 裡的舊備份。
EOF
