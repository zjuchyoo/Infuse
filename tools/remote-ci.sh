#!/usr/bin/env bash
# 「云端会话遥控」（.github/workflows/remote.yml）的执行脚本。
# 云端会话没有 gh、看不到 Actions 时：把请求写进 ci-request.txt，提交并推到工作分支（不能是 main），
# 这里启动对应的工作流、等它跑完，把结论写进同一分支的 ci-status/latest.md 并推回去。
# 云端会话之后 `git pull --rebase` 就能读到结果（先看文件里的「请求提交」是不是自己刚推的那个）。
#
# ci-request.txt 每行一个请求，从上到下依次执行；# 开头是注释。
# 每次请求都改一下文件里的注释（比如编号），保证文件有变化，否则不会触发。
#   ping                       只回一句「通道正常」，确认这条路是通的
#   logic                      跑「逻辑测试」（Linux，几乎不花额度）
#   build <版本号>             编译 IPA（Intel Mac，约 3 分钟），不发布
#   build <版本号> publish     编译并发布 Release（要先推好 release-notes/v<版本号>.md）
#   uitest                     跑「界面自动测试」（Intel Mac，25～35 分钟，最花额度，每个版本最多一轮）
set -uo pipefail

REPO="$GITHUB_REPOSITORY"
OUT=ci-status/latest.md
mkdir -p ci-status
: > "$OUT"
ok=true

say() { printf '%s\n' "$*" | tee -a "$OUT"; }

# 找刚启动的那次运行：同一工作流、同一分支、创建时间不早于 $2，最多等 5 分钟。
find_run() {
  local wf="$1" since="$2" id="" i
  for i in $(seq 1 30); do
    id=$(gh run list -R "$REPO" --workflow "$wf" --branch "$BRANCH" -L 10 --json databaseId,createdAt \
      --jq "[.[] | select(.createdAt >= \"$since\")] | last | .databaseId // empty" < /dev/null 2>/dev/null)
    [ -n "$id" ] && break
    sleep 10
  done
  printf '%s' "$id"
}

# 等运行结束，写结论；没成功时附上出错的行和日志结尾。成功返回 0。
wait_and_report() {
  local label="$1" id="$2" concl
  say ""
  if [ -z "$id" ]; then
    say "## $label：没找到运行记录（5 分钟内没出现）"
    return 1
  fi
  gh run watch "$id" -R "$REPO" --interval 30 < /dev/null > /dev/null 2>&1
  concl=$(gh run view "$id" -R "$REPO" --json conclusion --jq .conclusion < /dev/null)
  say "## $label：$concl"
  say ""
  say "- 运行：https://github.com/$REPO/actions/runs/$id"
  if [ "$concl" != "success" ]; then
    gh run view "$id" -R "$REPO" --log-failed < /dev/null > /tmp/failed.log 2>&1
    say ""
    say "出错的行（最多 80 行）："
    say '```'
    grep -E 'error:|Error:| error |failed|FAILED|Failing|XCTAssert|fatal|✘' /tmp/failed.log | cut -f3- | cut -c1-300 | head -n 80 >> "$OUT"
    say '```'
    say ""
    say "日志最后 150 行："
    say '```'
    cut -f3- /tmp/failed.log | cut -c1-300 | tail -n 150 >> "$OUT"
    say '```'
    return 1
  fi
  return 0
}

# 下载编好的 IPA，核对包名、版本号、编译号、最低系统，以及测试专用的代码有没有混进去。
verify_ipa() {
  local id="$1" aid
  aid=$(gh api "repos/$REPO/actions/runs/$id/artifacts" --jq '.artifacts[0].id' < /dev/null)
  if ! gh api "repos/$REPO/actions/artifacts/$aid/zip" < /dev/null > /tmp/artifact.bin; then
    say "- 下载安装包失败，没核对"
    return
  fi
  python3 - /tmp/artifact.bin >> "$OUT" 2>&1 <<'PY'
import io, re, sys, zipfile, plistlib
data = open(sys.argv[1], 'rb').read()
z = zipfile.ZipFile(io.BytesIO(data))
names = z.namelist()
if not any(n.startswith('Payload/') for n in names):
    inner = [n for n in names if n.endswith('.ipa')]
    data = z.read(inner[0])
    z = zipfile.ZipFile(io.BytesIO(data))
    names = z.namelist()
info = next(n for n in names if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n))
p = plistlib.loads(z.read(info))
print()
print('安装包核对：')
print(f'- 大小：{len(data)} 字节')
for k in ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion', 'MinimumOSVersion', 'UIDeviceFamily'):
    print(f'- {k} = {p.get(k)}')
exe = z.read(info.rsplit('/', 1)[0] + '/' + p['CFBundleExecutable'])
for s in ('uiTestingStartPaused', 'player.probe', 'seeks='):
    print(f'- 测试专用字符串「{s}」：{exe.count(s.encode())} 处（应为 0）')
PY
}

say "# 遥控结果"
say ""
say "- 请求提交：\`$SHA\`（分支 \`$BRANCH\`）"
say "- 开始：$(date -u '+%F %T') UTC"

REQ=$(git show "$SHA:ci-request.txt" 2>/dev/null || cat ci-request.txt)
mapfile -t LINES <<< "$REQ"
for line in "${LINES[@]}"; do
  read -r what a b _ <<< "$line"
  case "${what:-}" in
    ''|\#*) continue ;;
    ping)
      say ""
      say "## ping：通道正常" ;;
    logic)
      since=$(date -u -d '-30 sec' +%FT%TZ)
      gh workflow run core-tests.yml -R "$REPO" --ref "$BRANCH" < /dev/null
      wait_and_report "逻辑测试" "$(find_run core-tests.yml "$since")" || ok=false ;;
    build)
      pub=false
      [ "${b:-}" = "publish" ] && pub=true
      since=$(date -u -d '-30 sec' +%FT%TZ)
      gh workflow run ios.yml -R "$REPO" --ref "$BRANCH" -f version="$a" -f publish="$pub" -f runner=macos-26-intel < /dev/null
      id=$(find_run ios.yml "$since")
      if wait_and_report "编译安装包 $a（发布：$pub）" "$id"; then
        verify_ipa "$id"
        [ "$pub" = true ] && say "- Release：https://github.com/$REPO/releases/tag/v$a"
      else
        ok=false
      fi ;;
    uitest)
      since=$(date -u -d '-30 sec' +%FT%TZ)
      gh workflow run ui-tests.yml -R "$REPO" --ref "$BRANCH" -f runner=macos-26-intel < /dev/null
      wait_and_report "界面自动测试" "$(find_run ui-tests.yml "$since")" || ok=false ;;
    *)
      say ""
      say "## 不认识的请求：$what"
      ok=false ;;
  esac
done

say ""
say "- 结束：$(date -u '+%F %T') UTC"

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add "$OUT"
git commit -q -m "遥控结果：$(grep -v '^\s*#' <<< "$REQ" | tr '\n' ' ' | cut -c1-60)"
for i in 1 2 3 4 5; do
  if git pull -q --rebase origin "$BRANCH" && git push -q origin "HEAD:$BRANCH"; then
    echo "结果已写回 $BRANCH 的 $OUT"
    break
  fi
  sleep 5
done

$ok
