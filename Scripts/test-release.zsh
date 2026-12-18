#!/bin/zsh
# 发布脚本的离线测试：appcast.py 自检，再在临时仓库里跑 bin/release 和 bin/publish，确认它们在动手之前就拒绝
# 错的发布目标和没配好的发布配置。不联网、不编译、不碰钥匙串，也不改这个仓库。
#
#   Scripts/test-release.zsh
set -euo pipefail
ROOT="${0:A:h}/.."
python3 -I "$ROOT/Scripts/appcast.py" --self-test

TMP=$(mktemp -d -t openbean-release-test)
trap 'rm -rf "$TMP"' EXIT
failed=0

# 临时仓库：只放发布脚本和它们读的文件。origin 指向参数给的地址（不会被访问）
make_repo() {
  local dir=$1 origin=$2 branch=$3
  mkdir -p "$dir/bin" "$dir/Scripts" "$dir/App"
  cp "$ROOT/bin/release" "$ROOT/bin/publish" "$dir/bin/"
  cp "$ROOT/Scripts/appcast.py" "$dir/Scripts/"
  # 固定在分支版首次发布前，之后改版本、加公钥也能跑这些测试
  cat > "$dir/App/project.yml" <<'YML'
    MARKETING_VERSION: "0.5.0"
    CURRENT_PROJECT_VERSION: "6"
        SUFeedURL: https://raw.githubusercontent.com/Alioun/openbean/master/appcast.xml
        SUEnableAutomaticChecks: false
YML
  echo '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel><link>https://github.com/Alioun/openbean</link>
  </channel></rss>' > "$dir/appcast.xml"
  git -C "$dir" init -q -b "$branch"
  git -C "$dir" remote add origin "$origin"
  git -C "$dir" -c user.email=t@example.com -c user.name=t add -A
  git -C "$dir" -c user.email=t@example.com -c user.name=t commit -q -m init
}

# expect <名字> <退出码要非 0> <输出里要有的文字> -- <命令…>
expect() {
  local name=$1 want=$2; shift 3
  local out code=0
  out=$("$@" 2>&1) || code=$?
  if (( code != 0 )) && [[ "$out" == *"$want"* ]]; then
    echo "  ✓ $name"
  else
    echo "  ✗ $name（退出码 $code，输出里没有「$want」）"; echo "$out" | sed 's/^/      /'
    failed=1
  fi
}

KEY=$(python3 -I -c 'import base64; print(base64.b64encode(bytes(range(32))).decode())')
FORK_ID="Developer ID Application: Test (TEAM123456)"
# 把 project.yml 改成分支版配好的样子：自己的公钥、上游没用过的版本和构建号
configure() {
  python3 -I - "$1/App/project.yml" "$KEY" <<'PY'
import re, sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text()
s = re.sub(r'MARKETING_VERSION: "[^"]+"', 'MARKETING_VERSION: "0.6.0"', s, count=1)
s = re.sub(r'CURRENT_PROJECT_VERSION: "[^"]+"', 'CURRENT_PROJECT_VERSION: "7"', s, count=1)
s = s.replace('        SUEnableAutomaticChecks:', f'        SUPublicEDKey: {sys.argv[2]}\n        SUEnableAutomaticChecks:', 1)
p.write_text(s)
PY
}

echo "▸ bin/release"
R="$TMP/release"; make_repo "$R" https://github.com/Alioun/openbean.git master
expect "没有签名身份就拒绝" "OPENBEAN_TEAM_ID" -- env -u OPENBEAN_TEAM_ID -u OPENBEAN_RELEASE_ID "$R/bin/release"
expect "拒绝上游的团队证书配别的团队 ID" "OPENBEAN_RELEASE_ID" -- \
  env OPENBEAN_TEAM_ID=TEAM123456 OPENBEAN_RELEASE_ID="Developer ID Application: UPTHOS LLC (ZHPS34Z8M9)" "$R/bin/release"
expect "没有分支版公钥就拒绝" "没有 SUPublicEDKey" -- \
  env OPENBEAN_TEAM_ID=TEAM123456 OPENBEAN_RELEASE_ID="$FORK_ID" "$R/bin/release"
expect "拒绝上游发过的版本号" "版本 0.5.0 上游发过" -- \
  env OPENBEAN_TEAM_ID=TEAM123456 OPENBEAN_RELEASE_ID="$FORK_ID" "$R/bin/release"
expect "拒绝不比上游大的构建号" "构建号 6 不比上游发过的 6 大" -- \
  env OPENBEAN_TEAM_ID=TEAM123456 OPENBEAN_RELEASE_ID="$FORK_ID" "$R/bin/release"
configure "$R"
python3 -I "$R/Scripts/appcast.py" --preflight "$R/appcast.xml" "$R/App/project.yml" >/dev/null \
  && echo "  ✓ 配好的分支版通过发布前检查" || { echo "  ✗ 配好的分支版没通过发布前检查"; failed=1; }
cp "$R/App/project.yml" "$TMP/good.yml"
sed -i '' 's#Alioun/openbean/master#imraywang/openbean/master#' "$R/App/project.yml"
expect "拒绝上游的订阅源" "应为发布目标的订阅源" -- \
  env OPENBEAN_TEAM_ID=TEAM123456 OPENBEAN_RELEASE_ID="$FORK_ID" "$R/bin/release"
cp "$TMP/good.yml" "$R/App/project.yml"
python3 -I "$R/Scripts/appcast.py" "$R/appcast.xml" "$R/appcast.xml" --version 0.6.0 --build 7 --length 1 --signature s >/dev/null
expect "拒绝 appcast 里已有的版本" "appcast.xml 里已有版本 0.6.0" -- \
  env OPENBEAN_TEAM_ID=TEAM123456 OPENBEAN_RELEASE_ID="$FORK_ID" "$R/bin/release"
sed -i '' 's#github.com/Alioun/openbean/releases/download#github.com/imraywang/openbean/releases/download#' "$R/appcast.xml"
expect "拒绝指向上游下载地址的 appcast" "的下载地址是 https://github.com/imraywang" -- \
  env OPENBEAN_TEAM_ID=TEAM123456 OPENBEAN_RELEASE_ID="$FORK_ID" "$R/bin/release"

echo "▸ bin/publish"
P="$TMP/publish-upstream"; make_repo "$P" https://github.com/imraywang/openbean.git master
expect "dry-run 也拒绝上游的 origin" "不是发布目标 Alioun/openbean" -- "$P/bin/publish" --dry-run
expect "拒绝上游的 origin" "不是发布目标 Alioun/openbean" -- "$P/bin/publish"
P="$TMP/publish-private"; make_repo "$P" https://github.com/Alioun/openbean-private.git master
expect "拒绝别的仓库" "不是发布目标 Alioun/openbean" -- "$P/bin/publish" --dry-run
P="$TMP/publish-branch"; make_repo "$P" https://github.com/Alioun/openbean.git next
expect "拒绝别的分支" "要在 master 上发布，现在在 next" -- "$P/bin/publish" --dry-run
git -C "$P" remote set-url --push origin https://github.com/imraywang/openbean.git
expect "拒绝单独指向上游的推送地址" "推送地址必须只有" -- "$P/bin/publish" --dry-run
git -C "$P" remote set-url --push --add origin https://github.com/Alioun/openbean.git
expect "拒绝多个推送地址" "推送地址必须只有" -- "$P/bin/publish" --dry-run
P="$TMP/publish-key"; make_repo "$P" git@github.com:Alioun/openbean.git master
expect "没有分支版公钥就拒绝" "App/project.yml 的发布配置不对" -- "$P/bin/publish" --dry-run
P="$TMP/publish-feed"; make_repo "$P" https://github.com/Alioun/openbean.git master
cp "$TMP/good.yml" "$P/App/project.yml"
python3 -I "$P/Scripts/appcast.py" "$P/appcast.xml" "$P/appcast.xml" --version 0.6.0 --build 7 --length 1 --signature s >/dev/null
sed -i '' 's#github.com/Alioun/openbean/releases/download#github.com/imraywang/openbean/releases/download#' "$P/appcast.xml"
expect "拒绝指向上游的 appcast" "appcast.xml 里有不指向 Alioun/openbean 的条目" -- "$P/bin/publish" --dry-run

(( failed == 0 )) && echo "发布脚本测试通过" || { echo "发布脚本测试有失败"; exit 1; }
