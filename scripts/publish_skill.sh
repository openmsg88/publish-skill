#!/usr/bin/env bash
# publish_skill.sh — 一键发布本地 Agent 技能到 GitHub
# 用法:
#   publish_skill.sh <技能名> [--public|--private] [--dry-run]
#   publish_skill.sh --list                    # 列出可发布的技能
#   publish_skill.sh --scan <技能名>            # 只做凭据安全扫描
# 特性:
#   - 自动凭据安全扫描(高危密钥串即中止, 红线)
#   - token 来源: $GH_TOKEN > ~/.github_token(600) > 设备码授权(首次自动引导, 授权后留存复用)
#   - 已存在仓库自动跳过建仓、直接增量推送
#   - 排除 .git/__pycache__/*.pyc/node_modules 等杂物
# 凭据边界: token 全程不回显、不进 git、不写进仓库文件。

set -euo pipefail

SKILLS_DIR="${SKILLS_DIR:-$HOME/.codebuddy/skills}"
TOKEN_FILE="$HOME/.github_token"
CLIENT_ID="178c6fc778ccc68e1d6a"   # gh CLI 公开 client_id
API="https://api.github.com"

RED=$'\033[31m'; GRN=$'\033[32m'; YLW=$'\033[33m'; NC=$'\033[0m'

die()  { echo "${RED}✗ $*${NC}" >&2; exit 1; }
ok()   { echo "${GRN}✓ $*${NC}"; }
warn() { echo "${YLW}⚠ $*${NC}"; }

# ---------- 凭据安全扫描 ----------
scan_secrets() {
  local dir="$1" hits=0
  echo "── 凭据安全扫描 ──"
  # 高危密钥串格式(误报率低): GitHub PAT / JWT / 通用密钥头 / 长十六进制 / 私钥块
  local pats=(
    'ghp_[A-Za-z0-9]{20,}'
    'github_pat_[A-Za-z0-9_]{20,}'
    'xox[baprs]-[A-Za-z0-9-]{10,}'
    'sk-[A-Za-z0-9]{20,}'
    'AKID[A-Za-z0-9]{10,}'
    'eyJ[A-Za-z0-9_-]{20,}\.'
    'BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY'
    'Authorization:[[:space:]]*Bearer[[:space:]]+[A-Za-z0-9_\-\.]{16,}'
    '\b[0-9a-fA-F]{40,}\b'
  )
  for pat in "${pats[@]}"; do
    local f
    f=$(grep -rIlE "$pat" "$dir" \
        --exclude-dir=.git --exclude-dir=__pycache__ --exclude-dir=node_modules \
        --exclude='*.pyc' --exclude='.DS_Store' 2>/dev/null || true)
    if [ -n "$f" ]; then
      warn "命中高危模式 [$pat]:"
      echo "$f" | while IFS= read -r x; do echo "    $x"; done
      hits=$((hits+1))
    fi
  done
  if [ -f "$dir/.env" ]; then warn "目录内含 .env 文件, 人工确认后再发布"; hits=$((hits+1)); fi
  if [ $hits -gt 0 ]; then
    die "安全扫描发现 $1 处疑似凭据/密钥, 已中止发布(红线: 凭据不上 GitHub)。请人工清理后重试。"
  fi
  ok "扫描通过: 未发现凭据/密钥串"
}

# ---------- token 获取(不回显) ----------
get_token() {
  if [ -n "${GH_TOKEN:-}" ]; then
    echo "$GH_TOKEN"; return 0
  fi
  if [ -s "$TOKEN_FILE" ]; then
    cat "$TOKEN_FILE"; return 0
  fi
  echo "首次发布: 需 GitHub 设备码授权(约 30 秒)" >&2
  local meta dc uc
  meta=$(curl -sS -m 15 -X POST "https://github.com/login/device/code" \
          -H 'Accept: application/json' -d "client_id=$CLIENT_ID&scope=repo" ) \
          || die "获取设备码失败, 检查网络"
  dc=$(echo "$meta" | python3 -c "import json,sys;print(json.load(sys.stdin)['device_code'])")
  uc=$(echo "$meta" | python3 -c "import json,sys;print(json.load(sys.stdin)['user_code'])")
  echo "  1) 打开 https://github.com/login/device" >&2
  echo "  2) 输入一次性代码: $uc" >&2
  echo "  3) 确认账号 → Authorize" >&2
  echo "  等待授权中(有效期 15 分钟)..." >&2
  local resp interval=5
  while true; do
    resp=$(curl -sS -m 15 -X POST "https://github.com/login/oauth/access_token" \
            -H 'Accept: application/json' \
            -d "client_id=$CLIENT_ID&device_code=$dc&grant_type=urn:ietf:params:oauth:grant-type:device_code")
    if echo "$resp" | grep -q '"access_token"'; then
      echo "$resp" | python3 -c "import json,sys;print(json.load(sys.stdin)['access_token'])" > "$TOKEN_FILE"
      chmod 600 "$TOKEN_FILE"
      echo "  授权成功, token 已存 $TOKEN_FILE(600, 不回显), 下次直接一键发布" >&2
      cat "$TOKEN_FILE"; return 0
    elif echo "$resp" | grep -q 'authorization_pending'; then
      sleep $interval
    elif echo "$resp" | grep -q 'slow_down'; then
      interval=$((interval+5)); sleep $interval
    else
      die "授权失败: $(echo "$resp" | head -c 150)"
    fi
  done
}

gh_api() {
  local tok="$1" path="$2" data="${3:-}" code
  if [ -n "$data" ]; then
    code=$(curl -sS -m 20 -o /tmp/.pub_resp.json -w "%{http_code}" -X POST \
      -H "Authorization: Bearer $tok" -H 'Accept: application/vnd.github+json' \
      "$API$path" -d "$data")
  else
    code=$(curl -sS -m 20 -o /tmp/.pub_resp.json -w "%{http_code}" \
      -H "Authorization: Bearer $tok" -H 'Accept: application/vnd.github+json' "$API$path")
  fi
  echo "$code"
}

# ---------- 主流程 ----------
publish() {
  local name="$1" vis="${2:-public}" dry="${3:-}"
  local dir="$SKILLS_DIR/$name"
  [ -d "$dir" ] || die "技能不存在: $dir"
  [ -f "$dir/SKILL.md" ] || die "$dir 缺少 SKILL.md, 不是合法技能目录"

  echo "═══ 发布技能: $name (可见性: $vis, 模式: ${dry:+dry-run}${dry:-真实发布}) ═══"
  scan_secrets "$dir"

  echo "── 文件清单 ──"
  (cd "$dir" && find . -type f \
     ! -path './.git/*' ! -path './__pycache__/*' ! -name '*.pyc' \
     ! -path './node_modules/*' ! -name '.DS_Store' ! -name '.env' | sed 's|^\./|  |')
  if [ -n "$dry" ]; then
    ok "dry-run 完成: 扫描与清单如上, 未建仓未推送"
    return 0
  fi

  local tok owner
  tok=$(get_token)
  owner=$(curl -sS -m 15 -H "Authorization: Bearer $tok" "$API/user" \
          | python3 -c "import json,sys;print(json.load(sys.stdin)['login'])") || die "获取账号失败"
  echo "── 账号: $owner ──"

  local code
  code=$(gh_api "$tok" "/repos/$owner/$name")
  if [ "$code" = "200" ]; then
    ok "远端仓库已存在: $owner/$name, 跳过建仓"
  elif [ "$code" = "404" ]; then
    code=$(gh_api "$tok" "/user/repos" \
      "{\"name\":\"$name\",\"private\":$( [ "$vis" = private ] && echo true || echo false ),\"auto_init\":false,\"description\":\"Agent skill: $name (auto-published by publish_skill.sh)\"}")
    [ "$code" = "201" ] && ok "仓库已创建: $owner/$name ($vis)" || die "建仓失败 HTTP $code: $(head -c 200 /tmp/.pub_resp.json)"
  else
    die "查询仓库异常 HTTP $code"
  fi

  echo "── 打包提交 ──"
  local tmp
  tmp=$(mktemp -d "/tmp/publish_${name}_XXXXXX")
  (cd "$dir" && tar cf - --exclude=.git --exclude=__pycache__ --exclude='*.pyc' \
     --exclude=node_modules --exclude='.DS_Store' --exclude='.env' .) | (cd "$tmp" && tar xf -)
  git -C "$tmp" init -q -b main
  git -C "$tmp" -c user.name="$owner" -c user.email="$owner@users.noreply.github.com" add -A
  git -C "$tmp" -c user.name="$owner" -c user.email="$owner@users.noreply.github.com" \
    commit -q -m "publish: $name ($(date +%Y-%m-%d_%H:%M)) via publish_skill.sh" \
    || ok "无变更需要推送"
  git -C "$tmp" push -q "https://x-access-token:${tok}@github.com/$owner/$name.git" "HEAD:refs/heads/main" \
    --force 2>&1 | sed "s/${tok}/[REDACTED]/g" || die "推送失败"
  rm -rf "$tmp"
  ok "已推送 main"

  echo "── 回读核验 ──"
  local files
  files=$(curl -sS -m 15 -H "Authorization: Bearer $tok" "$API/repos/$owner/$name/contents/" \
    | python3 -c "import json,sys;d=json.load(sys.stdin);print(', '.join(x['name'] for x in d) if isinstance(d,list) else d.get('message',''))")
  ok "远端文件: $files"
  echo "${GRN}═══ 完成: https://github.com/$owner/$name ═══${NC}"
}

list_skills() {
  echo "可发布技能($SKILLS_DIR):"
  local d
  for d in "$SKILLS_DIR"/*/; do
    d=$(basename "$d")
    [ -f "$SKILLS_DIR/$d/SKILL.md" ] && echo "  $d" || echo "  $d ${YLW}(缺 SKILL.md, 跳过)${NC}"
  done
}

case "${1:-}" in
  --list) list_skills ;;
  --scan) [ -n "${2:-}" ] || die "用法: publish_skill.sh --scan <技能名>"; scan_secrets "$SKILLS_DIR/$2" ;;
  -h|--help|"") grep '^#   publish_skill.sh' "$0" | sed 's/^# *//'; exit 0 ;;
  *)
    name="$1"; shift
    vis="public"; dry=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --public)  vis="public" ;;
        --private) vis="private" ;;
        --dry-run) dry="1" ;;
        *) die "未知参数: $1" ;;
      esac; shift
    done
    publish "$name" "$vis" "$dry"
    ;;
esac
