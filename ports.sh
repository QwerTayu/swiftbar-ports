#!/bin/bash
# <xbar.title>localhost ports</xbar.title>
# <xbar.desc>localhost で待ち受け中のポートと、その持ち主（プロセス・プロジェクト・docker コンテナ）を一覧にする</xbar.desc>
# <xbar.dependencies>bash,lsof</xbar.dependencies>
# <swiftbar.refreshOnOpen>true</swiftbar.refreshOnOpen>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>

# ---- 設定 -------------------------------------------------------------
# 「開発用」から外すもの。外れたものは Other に入る。
# コマンド名（lsof の COMMAND）。空白区切りで、* などのワイルドカードが使える。
# docker のコンテナのポートは、持ち主のコマンド名（OrbStack Helper など）にかかわらず開発用にする。
EXCLUDE_COMMANDS="ControlCenter rapportd steam_osx Spotify Discord* LINE OrbStack* com.docker.* claude"
# ポート番号。空白区切り。
EXCLUDE_PORTS=""
# 作業ディレクトリがこの下にあるプロセス。空白区切り（パスに空白は使えない）。
EXCLUDE_DIRS="$HOME/Library"
# クリックで開くブラウザ（open -a に渡すアプリ名。例: "Google Chrome"）。空ならデフォルトのブラウザで開く。
BROWSER=""
# 常時動かしていて、自分で開くもの（ピン留め）の一覧。1 行に「ポート 名前」を書く（名前は省ける。# の行は無視）。
# 人によって違うので、リポジトリの外に置く。SwiftBar のプラグインフォルダに置くとプラグインとして実行されるので避ける。
PINNED_FILE="$HOME/.config/swiftbar-ports/pinned"
# ----------------------------------------------------------------------

# 除外リストの * をファイル名に展開させない
set -f

# SwiftBar から起動すると PATH が狭いので、docker・git などが見つかるように足す
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.orbstack/bin:$PATH"

# 一括 kill: ports.sh --kill <見出し> <ポート>:<pid|docker>:<PID かコンテナ名>:<表示名>...
# メニューの「Kill …」から呼ばれる。確認ダイアログで OK されたら、まとめて止める。
if [ "${1:-}" = "--kill" ]; then
  heading="$2"
  shift 2
  pids=""
  names=""
  list=""
  for spec in "$@"; do
    port="${spec%%:*}"; rest="${spec#*:}"
    kind="${rest%%:*}"; rest="${rest#*:}"
    id="${rest%%:*}"; name="${rest#*:}"
    list+=":$port  $name"$'\n'
    if [ "$kind" = docker ]; then
      case " $names " in *" $id "*) ;; *) names+=" $id" ;; esac
    else
      case " $pids " in *" $id "*) ;; *) pids+=" $id" ;; esac
    fi
  done
  message="Kill $# ports ($heading)?"$'\n\n'"$list"
  osascript -e 'on run argv' \
    -e 'display dialog (item 1 of argv) with title "Kill ports" buttons {"Cancel", "Kill"} default button "Kill" cancel button "Cancel" with icon caution' \
    -e 'end run' "$message" >/dev/null 2>&1 || exit 0
  # shellcheck disable=SC2086
  [ -n "$names" ] && docker stop $names >/dev/null
  # shellcheck disable=SC2086
  [ -n "$pids" ] && kill $pids
  exit 0
fi

# 一括 kill のとき SwiftBar から呼び直すための、このスクリプトのパス
case "$0" in
  /*) SELF="$0" ;;
  *) SELF="$PWD/${0#./}" ;;
esac

# メニューの文字に | や改行が入ると SwiftBar の書式が崩れるので置き換える（tooltip 用に " も ' にする）
# 速さのため、外部コマンドを使わずに bash の中で置き換え、結果は変数 cleaned に入れる
clean() {
  cleaned="${1//|//}"
  cleaned="${cleaned//$'\n'/ }"
  cleaned="${cleaned//\"/\'}"
}

# 1. 待ち受けポートを集める（"ポート<TAB>PID<TAB>コマンド名"、IPv4 と IPv6 の重なりは 1 つにまとめる）
listeners="$(
  lsof -nP -iTCP -sTCP:LISTEN -F pcn 2>/dev/null | awk '
    /^p/ { pid = substr($0, 2) }
    /^c/ { cmd = substr($0, 2) }
    /^n/ {
      port = substr($0, 2); sub(/.*:/, "", port)
      if (!seen[port]++) printf "%s\t%s\t%s\n", port, pid, cmd
    }' | sort -n
)"

# 2. docker のコンテナ（"ホスト側のポート<TAB>コンテナ名<TAB>フォルダ<TAB>compose のプロジェクト名"）。
#    docker が応答するときだけ。フォルダは compose（か supabase CLI）を実行したフォルダ。そのラベルがない
#    コンテナ（worktree で立てたものなど）は、$HOME の下にある最初のバインドマウントのフォルダを使う。
DOCKER="$(command -v docker)"
containers=""
if [ -n "$DOCKER" ]; then
  ps_out="$("$DOCKER" ps --format '{{.Names}}	{{.Ports}}	{{.Label "com.docker.compose.project.working_dir"}}	{{.Label "com.docker.compose.project"}}	{{.Label "com.supabase.cli.workdir"}}' 2>/dev/null)"
  # フォルダのラベルがないコンテナだけ、docker inspect でバインドマウントを調べる（"コンテナ名<TAB>マウント元..."）
  missing="$(printf '%s\n' "$ps_out" | awk -F'\t' '$1 != "" && $3 == "" && $5 == "" { print $1 }')"
  mounts=""
  if [ -n "$missing" ]; then
    # shellcheck disable=SC2086
    mounts="$("$DOCKER" inspect --format '{{.Name}}{{range .Mounts}}{{if eq .Type "bind"}}	{{.Source}}{{end}}{{end}}' $missing 2>/dev/null)"
  fi
  # 例: "0.0.0.0:8004->3000/tcp, [::]:8004->3000/tcp"、"0.0.0.0:8000-8001->8000-8001/tcp"
  containers="$(
    {
      printf '%s\n' "$mounts" | sed 's/^/M\t/'
      printf '%s\n' "$ps_out" | sed 's/^/P\t/'
    } | awk -F'\t' -v home="$HOME/" '
      $1 == "M" {
        name = $2; sub(/^\//, "", name)
        for (i = 3; i <= NF; i++) if (index($i, home) == 1) { mdir[name] = $i; break }
        next
      }
      $1 == "P" && $2 != "" {
        dir = ($4 != "") ? $4 : ($6 != "") ? $6 : mdir[$2]
        n = split($3, maps, ", ")
        for (i = 1; i <= n; i++) {
          if (maps[i] !~ /->/) continue
          host = maps[i]; sub(/->.*/, "", host); sub(/.*:/, "", host)
          lo = host; hi = host
          if (host ~ /-/) { split(host, r, "-"); lo = r[1]; hi = r[2] }
          for (p = lo; p <= hi; p++) if (!seen[p]++) printf "%s\t%s\t%s\t%s\n", p, $2, dir, $5
        }
      }'
  )"
fi

# 3. 各プロセスの作業ディレクトリ（"PID<TAB>cwd"）。lsof は 1 回だけ呼ぶ。
pids="$(printf '%s\n' "$listeners" | cut -f2 | sort -un | paste -sd, -)"
cwds=""
if [ -n "$pids" ]; then
  cwds="$(
    lsof -a -p "$pids" -d cwd -Fpn 2>/dev/null | awk '
      /^p/ { pid = substr($0, 2) }
      /^n/ { printf "%s\t%s\n", pid, substr($0, 2) }'
  )"
fi

# フォルダのプロジェクト名を変数 project に入れる。git リポジトリならトップレベルのフォルダ名、
# そうでなければそのフォルダ名。git worktree の中なら、変数 worktree を 1 にする（元のチェックアウトなら 0）。
# 同じフォルダは 1 回だけ git に聞く（compose のコンテナはフォルダが重なりやすい）。
project_cache=$'\n'
project_of() {
  local dir="$1" out top gitdir
  case "$project_cache" in
    *$'\n'"$dir"$'\t'*)
      project="${project_cache#*$'\n'"$dir"$'\t'}"
      project="${project%%$'\n'*}"
      worktree="${project%%$'\t'*}"
      project="${project#*$'\t'}"
      return
      ;;
  esac
  out="$(git -C "$dir" rev-parse --show-toplevel --absolute-git-dir 2>/dev/null)"
  top="${out%%$'\n'*}"
  gitdir="${out#*$'\n'}"
  top="${top:-$dir}"
  project="${top##*/}"
  # worktree の git ディレクトリは、元のリポジトリの .git/worktrees/<名前> にある
  worktree=0
  case "$gitdir" in
    */worktrees/.git) ;;
    */worktrees/"${gitdir##*/}") worktree=1 ;;
  esac
  project_cache+="$dir"$'\t'"$worktree"$'\t'"$project"$'\n'
}

matches_any() {
  local value="$1" pattern
  for pattern in $2; do
    # shellcheck disable=SC2053
    [[ "$value" == $pattern ]] && return 0
  done
  return 1
}

in_dirs() {
  local dir="$1" d
  for d in $2; do
    [[ "$dir" == "$d" || "$dir" == "$d"/* ]] && return 0
  done
  return 1
}

# 4. ポートごとに、PID・コマンド名・cwd・コンテナの情報を 1 行にまとめる（awk 1 回で突き合わせる）。
#    空の欄があっても列がずれないよう、区切りはタブではなく \037（Unit Separator）にする。
US=$'\037'
rows="$(
  {
    printf '%s\n' "$cwds" | sed 's/^/C\t/'
    printf '%s\n' "$containers" | sed 's/^/D\t/'
    printf '%s\n' "$listeners" | sed 's/^/L\t/'
  } | awk -F'\t' -v OFS="$US" '
    $1 == "C" { cwd[$2] = $3 }
    $1 == "D" { name[$2] = $3; dir[$2] = $4; proj[$2] = $5 }
    $1 == "L" && $2 != "" { print $2, $3, $4, cwd[$3], name[$2], dir[$2], proj[$2] }'
)"

# ピン留めの一覧を読む（pinned は "<改行>ポート<TAB>名前<改行>..."）
pinned=$'\n'
if [ -r "$PINNED_FILE" ]; then
  while read -r port name || [ -n "$port" ]; do
    case "$port" in
      '' | *[!0-9]*) continue ;;
    esac
    pinned+="$port"$'\t'"$name"$'\n'
  done < "$PINNED_FILE"
fi

# 5. メニューの行を組み立てる
pinned_lines=""
other_lines=""
dev_count=0
other_count=0

while IFS="$US" read -r port pid cmd cwd container compose_dir compose_project; do
  [ -n "$port" ] || continue
  url="http://localhost:$port"
  if [ -n "$BROWSER" ]; then
    open_action="bash=/usr/bin/open param1=-a param2=\"$BROWSER\" param3=$url terminal=false"
  else
    open_action="bash=/usr/bin/open param1=$url terminal=false"
  fi

  worktree=0
  if [ -n "$container" ]; then
    project="$compose_project"
    [ -d "$compose_dir" ] && project_of "$compose_dir"
    owner="$container${project:+ · $project} (docker)"
    tooltip="docker: $container / ${compose_dir:-?} / PID $pid ($cmd)"
    stop_action="bash=$DOCKER param1=stop param2=$container terminal=false refresh=true"
    kill_spec="$port:docker:$container:$container"
    is_dev=1
  else
    is_dev=0
    if [[ "$cwd" == "$HOME"/* ]] && ! in_dirs "$cwd" "$EXCLUDE_DIRS" &&
      ! matches_any "$cmd" "$EXCLUDE_COMMANDS"; then
      is_dev=1
    fi
    # git でプロジェクト名を調べるのは開発用だけ。~/Library/Containers などで git を動かすと、
    # macOS のアクセス保護の確認で 1 回に数秒かかる。
    project=""
    [ "$is_dev" = 1 ] && project_of "$cwd"
    owner="$cmd${project:+ · $project}"
    tooltip="PID $pid / $cmd / ${cwd:-?}"
    stop_action="bash=/bin/kill param1=$pid terminal=false refresh=true"
    kill_spec="$port:pid:$pid:$cmd"
  fi
  matches_any "$port" "$EXCLUDE_PORTS" && is_dev=0

  # ピン留めしたポートは、開発用の判定より優先する。kill は付けず、Kill all にも数えない。
  is_pinned=0
  if [[ "$pinned" == *$'\n'"$port"$'\t'* ]]; then
    is_pinned=1
    name="${pinned#*$'\n'"$port"$'\t'}"
    name="${name%%$'\n'*}"
    owner="${name:-$owner}"
  fi

  clean "$owner"
  printf -v label ':%-5s  %s' "$port" "$cleaned"
  clean "$tooltip"
  tooltip="tooltip=\"$cleaned\""
  if [ "$is_pinned" = 1 ]; then
    pinned_lines+="$label | $open_action $tooltip font=Menlo"$'\n'
  elif [ "$is_dev" = 1 ]; then
    # 開発用の行は、プロジェクトごとの一括 kill を作るため、いったん配列にためて後で出す
    clean "$kill_spec"
    dev_label[dev_count]="$label | $open_action $tooltip font=Menlo"
    dev_stop[dev_count]="$stop_action"
    dev_spec[dev_count]="$cleaned"
    clean "$project"
    dev_project[dev_count]="$cleaned"
    dev_worktree[dev_count]="$worktree"
    dev_count=$((dev_count + 1))
  else
    other_count=$((other_count + 1))
    other_lines+="--$label | $open_action $tooltip font=Menlo"$'\n'
  fi
done <<< "$rows"

# kill_params <見出し> <添字...>: 一括 kill の SwiftBar の動作を組み立てて変数 kill_params に入れる
kill_params() {
  local n=3 i
  kill_params="bash=\"$SELF\" param1=--kill param2=\"$1\""
  shift
  for i in "$@"; do
    kill_params+=" param$n=\"${dev_spec[i]}\""
    n=$((n + 1))
  done
  kill_params+=" terminal=false refresh=true"
}

# 6. 開発用の行を組み立てる。クリックでブラウザで開き、サブメニューで止める。
#    親の行に動作がないと、SwiftBar が一覧を作り直したときにグレーの押せない行になり、
#    サブメニューも開けなくなるので、親の行には必ず動作（ここでは開く）を付ける。
#    同じプロジェクトの行が 2 つ以上あれば、サブメニューに「kill all in <プロジェクト>」を足す。
#    worktree で動いているものは別の欄に分け、Kill all とメニューバーの数字に入れない
#    （サブエージェントが worktree で動かしているものを、まとめて止めてしまわないため）。
dev_lines=""
worktree_lines=""
main_indexes=""
main_count=0
i=0
while [ "$i" -lt "$dev_count" ]; do
  lines="${dev_label[i]}"$'\n'
  lines+="--kill | ${dev_stop[i]}"$'\n'
  if [ -n "${dev_project[i]}" ]; then
    same=""
    j=0
    while [ "$j" -lt "$dev_count" ]; do
      [ "${dev_project[j]}" = "${dev_project[i]}" ] &&
        [ "${dev_worktree[j]}" = "${dev_worktree[i]}" ] && same+=" $j"
      j=$((j + 1))
    done
    # shellcheck disable=SC2086
    set -- $same
    if [ "$#" -ge 2 ]; then
      kill_params "${dev_project[i]}" "$@"
      lines+="--kill all in ${dev_project[i]} ($#) | $kill_params"$'\n'
    fi
  fi
  if [ "${dev_worktree[i]}" = 1 ]; then
    worktree_lines+="$lines"
  else
    dev_lines+="$lines"
    main_indexes+=" $i"
    main_count=$((main_count + 1))
  fi
  i=$((i + 1))
done

# 7. メニューを出す
echo "$main_count | sfimage=network"
echo "---"
if [ "$main_count" = 0 ]; then
  echo "No dev ports"
else
  printf '%s' "$dev_lines"
  echo "---"
  # shellcheck disable=SC2086
  kill_params "all dev ports" $main_indexes
  echo "Kill all ($main_count) | $kill_params"
fi
if [ -n "$pinned_lines" ]; then
  echo "---"
  printf '%s' "$pinned_lines"
fi
if [ -n "$worktree_lines" ]; then
  echo "---"
  printf '%s' "$worktree_lines"
fi
echo "---"
# 開発用の行と同じ理由で、この親の行にも動作を付ける（開くものがないので更新にする）
echo "Other ($other_count) | refresh=true"
printf '%s' "$other_lines"
echo "---"
echo "Refresh | refresh=true"
