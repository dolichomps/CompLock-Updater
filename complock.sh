#!/usr/bin/env bash
# CompLock for Linux: installs the CompLock pack (https://deadlockconfig.com) for Deadlock.
# A shell port of jcStani's CompLock Updater (https://github.com/jcStani/CompLock-Updater), MIT.
# Needs: bash, curl, jq, gzip and the usual coreutils. Never touches game binaries.

set -euo pipefail
export LC_ALL=C
shopt -s nullglob

APP_VERSION=3
APPID=1422450
BASE=${COMPLOCK_SITE:-https://deadlockconfig.com}; BASE=${BASE%/}
DATA=${COMPLOCK_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/CompLock}
UA="CompLock-App/$APP_VERSION"
TICKS0=621355968000000000
PAK_RE='^[Pp][Aa][Kk]([0-9][0-9])_([Dd][Ii][Rr]|[0-9][0-9][0-9])\.[Vv][Pp][Kk]$'
TMP=""

# colours, only when writing to a terminal (NO_COLOR turns them off, CLICOLOR_FORCE forces them on)
C_R=""; C_B=""; C_D=""; C_G=""; C_Y=""; C_E=""; C_C=""; E_E=""; E_R=""
setup_colors() {
    local on=0
    if [ -n "${NO_COLOR:-}" ] || [ "${TERM:-}" = dumb ]; then on=0
    elif [ -n "${CLICOLOR_FORCE:-}" ] || [ -t 1 ]; then on=1; fi
    if [ "$on" = 1 ]; then
        C_R=$'\e[0m'; C_B=$'\e[1m'; C_D=$'\e[2m'; C_G=$'\e[32m'; C_Y=$'\e[33m'; C_E=$'\e[31m'; C_C=$'\e[36m'
    fi
    if [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != dumb ] && { [ -n "${CLICOLOR_FORCE:-}" ] || [ -t 2 ]; }; then E_E=$'\e[1;31m'; E_R=$'\e[0m'; fi
}
say()  { printf '%s\n' "$*"; }
log()  { mkdir -p "$DATA" 2>/dev/null && printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$DATA/log.txt" 2>/dev/null || true; }
die()  { printf '%scomplock:%s %s\n' "$E_E" "$E_R" "$*" >&2; log "error: $*"; exit 1; }
cleanup() { if [ "${MENU_ON:-0}" = 1 ]; then printf '\e[?25h'; fi; if [ -n "$TMP" ] && [ -d "$TMP" ]; then rm -rf -- "$TMP"; fi; if [ -n "${DLTMP:-}" ] && [ -d "$DLTMP" ]; then rm -rf -- "$DLTMP"; fi; }
trap cleanup EXIT

usage() {
    cat <<'EOF'
CompLock for Linux: installs the CompLock pack for Deadlock and keeps it up to date.

  complock status   [CODE]     show what is installed and what would change
  complock install             walk through the options, then install
  complock install  CODE       install exactly that selection, no questions
  complock update              bring the installed selection up to date
  complock options             list the pack's options and their ids
  complock remove              remove the pack and put gameinfo.gi back
  complock find     [DIR]      show where Deadlock was found

Options:
  --game DIR          Deadlock's folder (found through Steam when left out; remembered)
  --with LIST         turn options on, on top of the selection: cloth,particles:reduced,fov:2.30
  --without LIST      turn options off: soundcap,ragdolls
  --video             also set video.txt to the pack's recommended (lowest) settings
  --no-video          stop doing that
  -y, --yes           no questions: install what is installed now, or the site's default

CODE is the pack code from the site's Pack Builder link (?pack=...), for example
"soundcap,particles:reduced,hpbars". "default" is the site's default, "none" only the base.
With no CODE the installed selection is used, or the default on a first install.
EOF
}

need_tools() {
    local t
    for t in curl jq gzip sha256sum od awk sed stat tail head; do
        command -v "$t" >/dev/null 2>&1 || die "this needs '$t', which isn't installed"
    done
}

# ---------------------------------------------------------------- the pack's rules, in jq

read -r -d '' JQLIB <<'JQ' || true
def D: $D[0];
def choices: [(.choice // [])[] | objects];
def defchoice: choices as $c | (first($c[] | select(.default == true)) // $c[0]);
def ison($s; $id): ($s[$id] != null and $s[$id] != false);
def basechoice: [.base[] | objects | select((choices | length) > 0)];
def fovdef: first(.base[] | objects | .fov | objects) // null;
def f2: (. * 100 | round) as $n | "\($n / 100 | floor).\($n % 100 | tostring | if length < 2 then "0" + . else . end)";
def fovvalues: fovdef as $f | if $f == null then [] else
    ["0"] + [range(0; 1000) as $i | (($f.from // 0) + $i * ($f.by // 1)) | select(. <= ($f.to // 0) + 1e-9) | f2] end;
def opt($id): first(D.option[] | objects | select(.id == $id)) // null;
def bopt($id): first(D | basechoice[] | select(.id == $id)) // null;
def addu($v): if any(.[]; . == $v) then . else . + [$v] end;
def addobj($o): . + (($o // {}) | if type == "object" then . else {} end);

def withbase: reduce (D | basechoice[]) as $b (.;
    .[$b.id] as $v | if any($b | choices[]; .id == $v) then . else .[$b.id] = ($b | defchoice.id) end);

def defaults: (reduce (D.option[] | objects | select(.on == true)) as $o ({};
    .[$o.id] = (if ($o | choices | length) > 0 then ($o | defchoice.id) else true end))) | withbase;

def applypart($part; $strict):
    ($part | split(":")) as $kv | ($kv[0] // "") as $id | $kv[1] as $cid
    | ($cid == "off" or $cid == "false") as $off
    | (D | fovdef) as $f
    | if $id == "fov" then
        if $f != null and $cid != null and any(D | fovvalues[]; . == $cid) then (if $cid == $f.default then del(.fov) else .fov = $cid end)
        elif $strict then error("fov takes one of: " + (D | fovvalues | join(" ")))
        else . end
      else (opt($id) // bopt($id)) as $o
        | if $o == null then (if $strict then error("the pack has no option called '" + $id + "' (see: complock options)") else . end)
          elif ($o | has("gameinfo_else")) then .[$id] = ($off | not)
          elif ($o | choices | length) > 0 then
            if $strict and $cid != null and (any($o | choices[]; .id == $cid) | not) then error("'" + $id + "' takes one of: " + ([$o | choices[] | .id] | join(" ")))
            else .[$id] = ((first($o | choices[] | select(.id == $cid)) // ($o | defchoice)).id) end
          elif ($off | not) then .[$id] = true
          else . end
      end;

def decode($text):
    reduce (($text // "") | split(",")[]) as $part
        (reduce (D.option[] | objects | select(has("gameinfo_else"))) as $o ({}; .[$o.id] = true);
         applypart($part; false))
    | withbase;

def turnoff($id):
    if opt($id) == null then error("the pack has no option called '" + $id + "' that can be turned off (see: complock options)")
    elif (opt($id) | has("gameinfo_else")) then .[$id] = false
    else del(.[$id]) end;

def encode: . as $s | (D | fovdef) as $f
    | [ (D | basechoice[] | select($s[.id] != defchoice.id) | "\(.id):\($s[.id])"),
        (D.option[] | objects | select(ison($s; .id) and (has("gameinfo_else") | not)) | if $s[.id] == true then .id else "\(.id):\($s[.id])" end),
        (D.option[] | objects | select(has("gameinfo_else") and (ison($s; .id) | not)) | "\(.id):off"),
        (if $f != null and ($s.fov | type) == "string" then "fov:\($s.fov)" else empty end) ]
    | join(",");

def safeurl: type == "string" and test("^/[A-Za-z0-9._~/?=&%+-]*\\z") and (startswith("//") | not);
def whole: if type == "number" and . >= 0 and . < 9007199254740992 and . == floor then . else error("the pack lists a size that isn't a whole number") end;

def fileof($name):
    (D.files[$name] // error("the pack names \($name), which the site doesn't list")) as $f
    | { file: $name, title: (($f.title // $name) | tostring), num: (($f.num // 0) | whole),
        parts: [ ($f.parts // [])[] | objects | . as $q
            | (if (($q.name // "") | tostring | test("^pak[0-9]{2}_(dir|[0-9]{3})\\.vpk\\z"; "i")) then . else error("pack part has an unsafe file name: \($q.name)") end)
            | (if ($q.url | type) == "string" then [$q.url] else ($q.url // []) end) as $urls
            | (if ($urls | type) != "array" or ($urls | length) == 0 then error("pack part has no download url: \($q.name)") else . end)
            | (if all($urls[]; safeurl) then . else error("pack part has an unsafe download url: \($q.name)") end)
            | (if $q.sha256 != null and ((($q.sha256 | type) != "string") or ($q.sha256 | test("^[0-9a-fA-F]{64}\\z") | not)) then error("pack part has an invalid sha256: \($q.name)") else . end)
            | { name: $q.name, size: ($q.size | whole), csize: ($q.csize | whole), crc: ($q.crc | whole),
                sha256: (($q.sha256 // "") | ascii_downcase), urls: $urls } ] };

def resolve: . as $s
    | [D.option[] | objects | select((.flag | type) == "string" and ison($s; .id)) | .flag] as $oflags
    | (reduce (D | basechoice[]) as $b ({flags: $oflags, lines: {}, off: {}};
        (first($b | choices[] | select(.id == $s[$b.id])) // ($b | defchoice)) as $c
        | (if ($c.flag | type) == "string" then .flags += [$c.flag] else . end)
        | .lines |= addobj($c.gameinfo) | .off |= addobj($c.gameinfo_off))) as $st
    | ($st.flags | sort | join("+")) as $key
    | reduce (D.base[] | objects) as $b ($st + {files: [], by: {}};
        .lines |= addobj($b.gameinfo)
        | (if ($b.pak | type) == "string" then
            (((if $key != "" and ($b.variants | type) == "object" then $b.variants[$key] else null end) | strings) // $b.pak) as $v
            | .files |= addu($v) | .by[$b.id] |= ((. // []) | addu($v))
           else . end)
        | reduce (($b.paks // [])[] | strings) as $m (.; .files |= addu($m) | .by[$b.id] |= ((. // []) | addu($m))))
    | (D | fovdef) as $f
    | (if $f != null and ($s.fov | type) == "string" then .lines[$f.cvar] = $s.fov else . end)
    | reduce (D.option[] | objects) as $o (.;
        (if (ison($s; $o.id) | not) then .lines |= addobj($o.gameinfo_else) else . end)
        | if (ison($s; $o.id) | not) or (($o.included | type) == "string" and ison($s; $o.included)) then .
          else (first($o | choices[] | select(.id == $s[$o.id])) // null) as $c
            | reduce ($o, $c | objects) as $x (.;
                (if ($x.pak | type) == "string" then .files |= addu($x.pak) | .by[$o.id] |= ((. // []) | addu($x.pak)) else . end)
                | reduce (($x.paks // [])[] | strings) as $m (.; .files |= addu($m) | .by[$o.id] |= ((. // []) | addu($m)))
                | .lines |= addobj($x.gameinfo) | .off |= addobj($x.gameinfo_off))
          end)
    | .lines as $l | .off |= with_entries(select(.key as $k | $l | has($k) | not))
    | .paks = ([.files[] as $n | fileof($n)] | sort_by(.num))
    | (if ([.paks[].num] | length) != ([.paks[].num] | unique | length) then error("two paks in the pack have the same number") else . end)
    | {lines, off, by, paks};

def esc: gsub("(?<c>[^A-Za-z0-9_])"; "\\\(.c)");
def rep1($re; f): if test($re) then first(match($re)) as $m | .[:$m.offset] + ($m | f) + .[$m.offset + $m.length:] else . end;

def gameinfo($text; $conv; $off):
    (first($text | match("(?m)^(\\t*)ConVars[ \\t]*\\r?\\n\\1\\{[ \\t]*\\r?\\n")) // error("gameinfo.gi has no ConVars block")) as $m
    | ($m.captures[0].string // "") as $tabs | ($m.offset + $m.length) as $start
    | ((first($text[$start:] | match("\\n" + $tabs + "\\}")) | .offset) // error("gameinfo.gi's ConVars block doesn't end")) as $rel
    | ($start + $rel) as $end
    | reduce ($conv | to_entries[]) as $e ({block: $text[$start:$end], add: ""};
        ("\"" + ($e.key | esc) + "\"") as $name | ($e.value | tostring) as $v
        | ("(?m)^(\\s*" + $name + "\\s+)\"[^\"\\r\\n]*\"") as $re
        | ("(?m)^([ \\t]*)//[ \\t]*(" + $name + "\\s+)\"[^\"\\r\\n]*\"") as $cm
        | if (.block | test($re)) then .block |= rep1($re; .captures[0].string + "\"" + $v + "\"")
          elif (.block | test($cm)) then .block |= rep1($cm; .captures[0].string + .captures[1].string + "\"" + $v + "\"")
          else .add += $tabs + "\t\"" + $e.key + "\" \"" + $v + "\"\n" end)
    | reduce ($off | to_entries[] | select(.key as $k | $conv | has($k) | not)) as $e (.;
        ("\"" + ($e.key | esc) + "\"") as $name
        | ("(?m)^([ \\t]*)(" + $name + "\\s+\"[^\"\\r\\n]*\")") as $re
        | if (.block | test($re)) then .block |= rep1($re; .captures[0].string + "// " + .captures[1].string)
          else .add += $tabs + "\t// \"" + $e.key + "\" \"" + ($e.value | tostring) + "\"\n" end)
    | $text[:$start] + (if .add != "" then $tabs + "\t// CompLock Pack Builder\n" + .add + "\n" else "" end) + .block + $text[$end:];

def modstxt($r; $code):
    [ "CompLock pack, made with the Pack Builder. pak01 loads first, and a lower number wins when two paks",
      "change the same file. Delete these files to remove it, then verify the game files in Steam.",
      "",
      ($r.paks[] | ([.parts[].name] | join(" + ")) + "  " + .title + "  (" + .file + ")"),
      "",
      "gameinfo.gi: CompLock's" + (if (($r.lines | length) + ($r.off | length)) > 0 then ", with" else "" end),
      ($r.lines | to_entries[] | "  \"\(.key)\" \"\(.value)\""),
      ($r.off | to_entries[] | "  // \"\(.key)\" \"\(.value)\"  (commented out)"),
      "",
      "This pack in the Pack Builder: " + $base + "/?pack=" + (if $code != "" then $code else "none" end) + "#build",
      "" ] | join("\r\n");

# gameinfo.gi's SearchPaths block: other mod managers put their own lines there, and those stay.
def spfind:
    (first(match("(?m)^[ \\t]*\"?SearchPaths\"?[ \\t]*(?:\\r?\\n[ \\t]*)?\\{[ \\t]*\\r?\\n")) // null) as $m
    | if $m == null then null else
        ($m.offset + $m.length) as $s
        | ((first(.[$s:] | match("(?m)^[ \\t]*\\}")) | .offset) // null) as $c
        | if $c == null then null else {s: $s, e: ($s + $c)} end
      end;
def entries: [ (split("\n") | to_entries[]) as $l
    | ($l.value | sub("//.*"; "")) as $code
    | [$code | scan("[^ \\t\\r\\n]+")] as $tok
    | select(($tok | length) >= 2)
    | ($tok[0] | gsub("^\"+|\"+\\z"; "")) as $k | ($tok[1] | gsub("^\"+|\"+\\z"; "")) as $p
    | { key: ($k | ascii_downcase), path: ($p | gsub("\\\\"; "/") | ascii_downcase), text: ($k + "\t\t\t\t" + $p),
        line: $l.key, indent: ($l.value | capture("^(?<i>[ \\t]*)").i) } ];
def same($cur; $exp):
    $cur == $exp or (($exp | spfind) as $e | ($cur | spfind) as $c
        | $e != null and $c != null and $cur[:$c.s] == $exp[:$e.s] and $cur[$c.e:] == $exp[$e.e:]
          and any($cur[$c.s:$c.e] | entries[]; .key == "game" and .path == "citadel/addons"));
def keep($exp; $cur):
    ["game_uilanguage citadel_*language*", "game_lowviolence citadel_lv", "game citadel", "game core",
     "mod citadel", "write citadel", "mod core", "write core", "game citadel/addons"] as $known
    | ($exp | spfind) as $e | (if $cur == null then null else ($cur | spfind) end) as $c
    | if $e == null or $c == null then $exp else
        $cur[$c.s:$c.e] as $body | ($body | entries) as $have | ($exp[$e.s:$e.e] | entries) as $want
        | if all($have[]; (.key + " " + .path) as $kp | any($known[]; . == $kp)) then $exp else
            [$want[] | select(. as $w | any($have[]; .key == $w.key and .path == $w.path) | not)] as $missing
            | if ($missing | length) == 0 then $exp[:$e.s] + $body + $exp[$e.e:] else
                (if ($body | contains("\r\n")) then "\r\n" else "\n" end) as $eol
                | (first($have[] | select(.key == "game" and .path == "citadel")) // null) as $at
                | (if $at != null then $at.indent else $have[0].indent end) as $ind
                | ($ind + "// CompLock BEGIN" + $eol + ([$missing[] | $ind + .text + $eol] | add) + $ind + "// CompLock END" + $eol) as $add
                | ($body | split("\n")) as $ls
                | (if $at != null then (($ls[:$at.line] | map(. + "\n") | add) // "") + $add + ($ls[$at.line:] | join("\n"))
                   else $body + (if ($body | length) > 0 and ($body | endswith("\n") | not) then $eol else "" end) + $add end) as $nb
                | $exp[:$e.s] + $nb + $exp[$e.e:]
              end
          end
      end;
JQ

# ---------------------------------------------------------------- small helpers

fsize()  { stat -c %s -- "$1"; }
pad() { # pad TEXT WIDTH: left-aligned, counting characters rather than bytes
    local s=$1 w=$2 n
    n=$( { LC_ALL=C.UTF-8; printf '%s' "${#s}"; } 2>/dev/null ) || n=${#s}
    is_num "$n" || n=${#s}
    printf '%s%*s' "$s" $(( w > n ? w - n : 0 )) ''
}
fticks() { local s; s=$(stat -c '%.7Y' -- "$1"); s=${s/./}; echo $(( 10#$s + TICKS0 )); }
# CRC-32 of a file, read from the trailer gzip writes
crc32_file() { gzip -1c < "$1" | tail -c 8 | od -An -N4 -tu4 | tr -d ' \n'; }
sha256_file() { sha256sum < "$1" | cut -c1-64; }
le32() { local n=$1; printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $((n & 255)) $((n >> 8 & 255)) $((n >> 16 & 255)) $((n >> 24 & 255)))"; }
human() {
    local n=$1
    if   [ "$n" -ge 1048576 ]; then awk -v n="$n" 'BEGIN { v = n / 1048576; printf (v < 10 ? "%.1f MB" : "%.0f MB"), v }'
    elif [ "$n" -ge 1024 ];    then awk -v n="$n" 'BEGIN { v = n / 1024; printf (v < 10 ? "%.1f KB" : "%.0f KB"), v }'
    else printf '%s B' "$n"; fi
}
is_num() { [[ $1 =~ ^[0-9]+$ ]]; }
pak_files() { # the pak files in a folder, names only
    local f n
    for f in "$1"/*; do
        n=${f##*/}
        if [[ $n =~ $PAK_RE ]] && [ -f "$f" ]; then printf '%s\n' "$n"; fi
    done
}

# ---------------------------------------------------------------- finding the game

is_citadel() {
    local d=${1%/}
    [ -f "$d/gameinfo.gi" ] || return 1
    local b=${d##*/}
    [ "${b,,}" = citadel ] || [ -d "$d/addons" ] || [ -f "$d/pak01_dir.vpk" ]
}

citadel_of() { # citadel_of DIR [near]
    local at up sub d; local -a subs
    [ -n "${1:-}" ] || return 1
    at=$(readlink -m -- "$1") || return 1
    for up in 0 1 2 3 4 5; do
        if [ "$up" = 0 ] && [ -n "${2:-}" ]; then
            subs=(game/citadel citadel "" steamapps/common/Deadlock/game/citadel common/Deadlock/game/citadel Deadlock/game/citadel)
        else
            subs=(game/citadel citadel "")
        fi
        for sub in "${subs[@]}"; do
            d=${at%/}${sub:+/$sub}
            if is_citadel "$d"; then readlink -m -- "$d"; return 0; fi
        done
        [ -n "${2:-}" ] || break
        [ "$at" != / ] || break
        at=$(dirname -- "$at")
    done
    return 1
}

steam_roots() {
    if [ -n "${COMPLOCK_STEAM:-}" ]; then printf '%s\n' "$COMPLOCK_STEAM"; return; fi
    local r real seen=$'\n'
    for r in "$HOME/.local/share/Steam" "$HOME/.steam/steam" "$HOME/.steam/root" "$HOME/.steam/debian-installation" \
             "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam" "$HOME/.var/app/com.valvesoftware.Steam/data/Steam" \
             "$HOME/snap/steam/common/.local/share/Steam"; do
        [ -d "$r" ] || continue
        real=$(readlink -f -- "$r") || continue
        case $seen in *$'\n'"$real"$'\n'*) continue ;; esac
        seen+=$real$'\n'
        printf '%s\n' "$real"
    done
}

steam_libraries() {
    local root f
    while IFS= read -r root; do
        for f in "$root/config/libraryfolders.vdf" "$root/steamapps/libraryfolders.vdf"; do
            [ -f "$f" ] || continue
            sed -n 's/^[[:space:]]*"\(path\|[0-9][0-9]*\)"[[:space:]][[:space:]]*"\(\/[^"]*\)".*$/\2/p' "$f" | sed 's/\\\\/\\/g'
        done
        printf '%s\n' "$root"
    done < <(steam_roots) | awk '!seen[$0]++'
}

in_library() {
    local lib=$1 acf n c
    acf="$lib/steamapps/appmanifest_$APPID.acf"
    if [ -f "$acf" ]; then
        n=$(sed -n 's/^[[:space:]]*"installdir"[[:space:]][[:space:]]*"\([^"/]*\)".*$/\1/p' "$acf" | head -n 1)
        if [ -n "$n" ] && c=$(citadel_of "$lib/steamapps/common/$n"); then printf '%s\n' "$c"; return 0; fi
    fi
    if c=$(citadel_of "$lib/steamapps/common/Deadlock"); then printf '%s\n' "$c"; return 0; fi
    return 1
}

find_game() {
    local lib c m n
    while IFS= read -r lib; do
        if c=$(in_library "$lib"); then printf '%s\n' "$c"; return 0; fi
    done < <(steam_libraries)
    [ -z "${COMPLOCK_STEAM:-}" ] || return 1
    for m in /mnt/* /media/* "/media/${USER:-}"/* "/run/media/${USER:-}"/* "$HOME"; do
        [ -d "$m" ] || continue
        for n in SteamLibrary Steam "Steam Library" SteamGames Games/Steam Games/SteamLibrary Games; do
            if c=$(in_library "$m/$n"); then printf '%s\n' "$c"; return 0; fi
        done
    done
    return 1
}

GAME_ARG=""
CITADEL=""; ADDONS=""; GI=""
locate_game() {
    local c
    if [ -n "$GAME_ARG" ]; then
        c=$(citadel_of "$GAME_ARG" near) || die "$GAME_ARG isn't Deadlock's folder: there is no game/citadel/gameinfo.gi in it"
        mkdir -p "$DATA" && printf '%s\n' "$c" > "$DATA/game"
    elif [ -n "${COMPLOCK_GAME:-}" ]; then
        c=$(citadel_of "$COMPLOCK_GAME") || die "$COMPLOCK_GAME isn't Deadlock's folder"
    elif [ -f "$DATA/game" ] && c=$(citadel_of "$(head -n 1 "$DATA/game")"); then :
    elif c=$(find_game); then :
    else
        die "Deadlock's folder wasn't found. Pass it with --game: the folder Steam opens with Manage > Browse local files"
    fi
    CITADEL=$c; ADDONS="$c/addons"; GI="$c/gameinfo.gi"
}

game_running() { # is a process running whose program is the game's exe in this game folder?
    local f a b base p root=${CITADEL%/game/citadel}; local -a args=()
    for f in /proc/[0-9]*/cmdline; do
        args=(); mapfile -d '' -t args < "$f" 2>/dev/null || continue
        for a in "${args[@]}"; do
            b=${a//\\//}; base=${b##*/}
            case ${base,,} in
                deadlock.exe|project8.exe)
                    p=${b#[A-Za-z]:}
                    # a copy of the game somewhere else doesn't count
                    if [[ $p == /* && $p != "$root"/* && -e $p ]]; then continue; fi
                    return 0 ;;
            esac
        done
    done
    return 1
}

# ---------------------------------------------------------------- the site's pack data

PACK=""; LIVE=0
load_pack() {
    mkdir -p "$DATA"
    TMP=$(mktemp -d "${TMPDIR:-/tmp}/complock.XXXXXX")
    local html="$TMP/index.html" fresh="$TMP/pack-data.json" err=""
    local check='type == "object" and (.files | type) == "object" and (.base | type) == "array" and (.option | type) == "array" and (.gameinfo | type) == "string"'
    if curl -fsSL --connect-timeout 20 --max-time 60 -A "$UA" -o "$html" "$BASE/" 2> "$TMP/curl.err"; then
        if jq -Rsj 'capture("<script id=\"pack-data\" type=\"application/json\">(?<j>[\\s\\S]*?)</script>").j' "$html" > "$fresh" 2>/dev/null \
            && [ -s "$fresh" ] && jq -e "$check" "$fresh" >/dev/null 2>&1; then
            cp -f "$fresh" "$DATA/pack-data.json"
            LIVE=1
        else
            err="the site's main page has no pack data in the form this script knows"
        fi
    else
        err=$(tr -d '\r' < "$TMP/curl.err" | tail -n 1)
    fi
    if [ "$LIVE" != 1 ]; then
        log "site: $err"
        if [ -f "$DATA/pack-data.json" ] && jq -e "$check" "$DATA/pack-data.json" >/dev/null 2>&1; then
            say "The site can't be reached ($err): using the last pack that loaded."
        else
            die "couldn't load the pack from ${BASE#https://}: $err"
        fi
    fi
    PACK="$DATA/pack-data.json"
    load_site_parts
    local min
    min=$(jq -r '(.app_min // 0) | floor' "$PACK" 2>/dev/null || echo 0)
    if is_num "$min" && [ "$min" -gt "$APP_VERSION" ]; then
        die "this script is too old for the current pack. Get the new one"
    fi
}

declare -A SITE_PART=() SITE_SIZE=()   # every pak the site lists, as "size:crc"
load_site_parts() {
    local size crc
    SITE_PART=(); SITE_SIZE=()
    while IFS=$'\t' read -r size crc; do
        is_num "$size" && is_num "$crc" || continue
        SITE_PART["$size:$crc"]=1; SITE_SIZE[$size]=1
    done < <(jq -r '.files[]? | objects | .parts[]? | objects | [(.size // -1), (.crc // -1)] | map(floor) | @tsv' "$PACK" 2>/dev/null)
}
is_pack_file() { # is this file, by size and CRC, one the site lists?
    local size; size=$(fsize "$1")
    [ -n "${SITE_SIZE[$size]:-}" ] && [ -n "${SITE_PART["$size:$(crc_cached "$1")"]:-}" ]
}

# ---------------------------------------------------------------- what is installed

declare -A ST_SIZE=() ST_CRC=() ST_MT=() ST_KEEP=()
ST_EXISTS=0; ST_PACK=""; ST_GSIZE=-1; ST_GCRC=0; ST_VIDEO=""
declare -A LISTED=()   # names mods.txt lists
HAVE_MODS=0

load_state() {
    local f="$ADDONS/complock.json" name size crc mt keep
    ST_SIZE=(); ST_CRC=(); ST_MT=(); ST_KEEP=(); LISTED=()
    ST_EXISTS=0; ST_PACK=""; ST_GSIZE=-1; ST_GCRC=0; ST_VIDEO=""; HAVE_MODS=0
    if [ -f "$f" ] && jq -e 'type == "object"' "$f" >/dev/null 2>&1; then
        ST_EXISTS=1
        ST_PACK=$(jq -r '(.pack // "") | tostring' "$f")
        ST_GSIZE=$(jq -r '(.gameinfo.size // -1) | floor' "$f" 2>/dev/null || echo -1)
        ST_GCRC=$(jq -r '(.gameinfo.crc // 0) | floor' "$f" 2>/dev/null || echo 0)
        ST_VIDEO=$(jq -r 'if has("video") then (.video == true | tostring) else "" end' "$f")
        while IFS=$'\t' read -r name size crc mt keep; do
            [[ $name =~ $PAK_RE ]] || continue
            is_num "$size" && is_num "$crc" || continue
            ST_SIZE[$name]=$size; ST_CRC[$name]=$crc; ST_MT[$name]=$mt; ST_KEEP[$name]=$keep
        done < <(jq -r --argjson t0 "$TICKS0" '(.files // {}) | to_entries[] | select(.value | type == "object")
            | [.key, ((.value.size // 0) | floor), ((.value.crc // 0) | floor), ((((.value.mtime // 0) - $t0) / 1000) | floor), (.value.keep == true | tostring)] | @tsv' "$f" 2>/dev/null)
    fi
    local m="$ADDONS/mods.txt"
    if [ -f "$m" ] && [ "$(head -c 8 "$m")" = CompLock ]; then
        HAVE_MODS=1
        while IFS= read -r name; do LISTED[$name]=1; done < <(awk '
            /^pak[0-9][0-9]_/ { split($0, a, "  "); n = split(a[1], b, " \\+ ")
                for (i = 1; i <= n; i++) { gsub(/^[ \t\r]+|[ \t\r]+$/, "", b[i]); if (b[i] ~ /^pak[0-9][0-9]_(dir|[0-9][0-9][0-9])\.vpk$/) print b[i] } }' "$m")
    fi
}

installed_code() { # prints the installed pack code; fails when nothing says
    if [ "$ST_EXISTS" = 1 ]; then printf '%s' "$ST_PACK"; return 0; fi
    if [ "$HAVE_MODS" = 1 ]; then
        local c
        c=$(tr -d '\r' < "$ADDONS/mods.txt" | sed -n 's/.*?pack=\([^#[:space:]]*\).*/\1/p' | head -n 1)
        if [ -n "$c" ]; then [ "$c" = none ] && c=""; printf '%s' "$c"; return 0; fi
    fi
    return 1
}

# CRC of a pak in addons, from the state file when the file is as it was written
crc_cached() {
    local path=$1 name=${1##*/} size mt d
    size=$(fsize "$path")
    if [ -n "${ST_SIZE[$name]:-}" ] && [ "${ST_SIZE[$name]}" = "$size" ] && [[ ${ST_MT[$name]:-} =~ ^-?[0-9]+$ ]]; then
        mt=$(( ($(fticks "$path") - TICKS0) / 1000 )); d=$(( mt - ST_MT[$name] ))
        if [ "${d#-}" -le 1 ]; then printf '%s' "${ST_CRC[$name]}"; return; fi
    fi
    crc32_file "$path"
}

# ---------------------------------------------------------------- the plan: selection against the folder

CODE_ARG=""; HAVE_CODE=0; WITH=""; WITHOUT=""; VIDEO_ARG=""
PLAN=""; CODE=""
declare -a P_NAME=() P_SIZE=() P_CSIZE=() P_CRC=() P_SHA=() P_FILE=() P_URLS=() P_TITLE=() P_ST=()
declare -a STALE=() LEFT=()   # LEFT: named in the pack's records, but not the pack's files any more
declare -A WANTED=()
GI_STATE=""; SAVED=0; VIDEO_ON=0; VIDEO_DIFF=0; VIDEO_UNDO=0; NEED_BYTES=0; N_NEED=0; N_FOREIGN=0
declare -a VIDEO_FILES=(); VIDEO_SEED=""

SEL_MODE=decode; SEL_CODE=""
base_selection() { # the selection to start from: the code given, else what is installed, else the site's default
    local src
    SEL_MODE=decode; SEL_CODE=""
    if [ "$HAVE_CODE" = 1 ]; then
        case $CODE_ARG in default|@default) SEL_MODE=default ;; none) SEL_CODE="" ;; *) SEL_CODE=$CODE_ARG ;; esac
    elif src=$(installed_code); then SEL_CODE=$src
    else SEL_MODE=default; fi
}

make_plan() {
    base_selection
    local mode=$SEL_MODE code=$SEL_CODE
    PLAN="$TMP/plan.json"
    jq -n --slurpfile D "$PACK" --arg mode "$mode" --arg code "$code" --arg base "$BASE" --arg with "$WITH" --arg without "$WITHOUT" "$JQLIB"'
        (if $mode == "default" then defaults else decode($code) end)
        | reduce ($without | split(",")[] | select(. != "")) as $id (.; turnoff($id))
        | reduce ($with | split(",")[] | select(. != "")) as $p (.; applypart($p; true))
        | withbase
        | . as $s | ($s | encode) as $enc | ($s | resolve) as $r
        | { code: $enc, sel: $s, paks: $r.paks, lines: $r.lines, off: $r.off, by: $r.by,
            gameinfo: gameinfo(D.gameinfo; $r.lines; $r.off), mods: modstxt($r; $enc),
            top: ([D.files[] | objects | (.num // 0)] | max // 0 | floor) }' > "$PLAN" 2> "$TMP/jq.err" \
        || die "$(sed -n 's/^jq: error[^:]*: //p; s/ (at <unknown>)$//' "$TMP/jq.err" | head -n 1 | grep . || cat "$TMP/jq.err")"
    CODE=$(jq -r .code "$PLAN")
    jq -j .gameinfo "$PLAN" > "$TMP/gameinfo.expected"
    jq -j .mods "$PLAN" > "$TMP/mods.expected"
    P_NAME=(); P_SIZE=(); P_CSIZE=(); P_CRC=(); P_SHA=(); P_FILE=(); P_URLS=(); P_TITLE=()
    local name size csize crc sha file urls title
    while IFS=$'\t' read -r name size csize crc sha file urls title; do
        [[ $name =~ $PAK_RE ]] || die "pack part has an unsafe file name"
        is_num "$size" && is_num "$csize" && is_num "$crc" || die "the pack lists a size that isn't a whole number"
        P_NAME+=("$name"); P_SIZE+=("$size"); P_CSIZE+=("$csize"); P_CRC+=("$crc"); P_SHA+=("$sha")
        P_FILE+=("$file"); P_URLS+=("$urls"); P_TITLE+=("$title")
    done < <(jq -r '.paks[] | . as $p | .parts[] | [.name, .size, .csize, .crc, (if .sha256 == "" then "-" else .sha256 end),
        ($p.file | gsub("[\\t\\r\\n]"; " ")), (.urls | join(" ")), ($p.title | gsub("[\\t\\r\\n]"; " ") | if . == "" then "-" else . end)] | @tsv' "$PLAN")
}

recount() {
    local i
    NEED_BYTES=0; N_NEED=0
    for i in "${!P_NAME[@]}"; do
        case ${P_ST[$i]} in missing|update|changed|foreign) N_NEED=$((N_NEED + 1)); NEED_BYTES=$((NEED_BYTES + P_CSIZE[$i])) ;; esac
    done
}

look() {
    local i name path size crc mine
    WANTED=(); P_ST=(); STALE=(); LEFT=(); NEED_BYTES=0; N_NEED=0; N_FOREIGN=0
    for i in "${!P_NAME[@]}"; do
        name=${P_NAME[$i]}; path="$ADDONS/$name"; WANTED[$name]=1
        if [ ! -f "$path" ]; then P_ST[$i]=missing
        else
            size=$(fsize "$path"); crc=""
            if [ "$size" = "${P_SIZE[$i]}" ]; then crc=$(crc_cached "$path"); fi
            if [ "$crc" = "${P_CRC[$i]}" ] && { [ "${P_SHA[$i]}" = - ] || [ "$(sha256_file "$path")" = "${P_SHA[$i]}" ]; }; then
                P_ST[$i]=current
            else
                [ -n "$crc" ] || crc=$(crc_cached "$path")
                mine=0
                if [ -n "${ST_SIZE[$name]:-}" ] && [ "${ST_SIZE[$name]}" = "$size" ] && [ "${ST_CRC[$name]}" = "$crc" ]; then mine=1; fi
                if [ "$mine" = 1 ] && [ "${ST_KEEP[$name]:-}" = true ]; then P_ST[$i]=kept
                elif [ "$mine" = 1 ]; then P_ST[$i]=update
                elif [ -n "${ST_SIZE[$name]:-}" ] || [ -n "${LISTED[$name]:-}" ]; then P_ST[$i]=changed
                else P_ST[$i]=foreign; N_FOREIGN=$((N_FOREIGN + 1)); fi
            fi
        fi
    done
    recount
    # paks the pack put there that the selection no longer has
    local -A owned=()
    for name in "${!ST_SIZE[@]}" "${!LISTED[@]}"; do owned[$name]=1; done
    for name in "${!owned[@]}"; do
        [ -z "${WANTED[$name]:-}" ] || continue
        path="$ADDONS/$name"; [ -f "$path" ] || continue
        [ "${ST_KEEP[$name]:-}" != true ] || continue
        if [ -n "${ST_SIZE[$name]:-}" ] && [ "${ST_SIZE[$name]}" = "$(fsize "$path")" ] && [ "${ST_CRC[$name]}" = "$(crc_cached "$path")" ]; then STALE+=("$name")
        elif is_pack_file "$path"; then STALE+=("$name")
        else LEFT+=("$name"); fi
    done
    # gameinfo.gi
    if [ ! -f "$GI" ]; then GI_STATE=reset
    elif jq -n -e --rawfile cur "$GI" --rawfile exp "$TMP/gameinfo.expected" --slurpfile D "$PACK" "$JQLIB"' same($cur; $exp)' >/dev/null 2>&1; then GI_STATE=ok
    elif [ "$ST_EXISTS" = 1 ] && [ "$ST_GSIZE" = "$(fsize "$GI")" ] && [ "$ST_GCRC" = "$(crc32_file "$GI")" ]; then GI_STATE=outdated
    elif grep -Eq '^[[:space:]]*Game[[:space:]]+"?citadel/addons' "$GI"; then GI_STATE=edited
    else GI_STATE=reset; fi
    SAVED=0
    if [ "$ST_EXISTS" = 1 ] && [ "$ST_PACK" = "$CODE" ] && [ -f "$ADDONS/mods.txt" ] && cmp -s "$ADDONS/mods.txt" "$TMP/mods.expected"; then SAVED=1; fi
    # video.txt
    case $VIDEO_ARG in on) VIDEO_ON=1 ;; off) VIDEO_ON=0 ;; *) if [ "$ST_VIDEO" = true ]; then VIDEO_ON=1; else VIDEO_ON=0; fi ;; esac
    video_targets
    VIDEO_DIFF=0; VIDEO_UNDO=0
    local f rc
    if [ "$VIDEO_ON" = 0 ] && { [ "$ST_VIDEO" = true ] || [ "$VIDEO_ARG" = off ]; }; then
        while IFS= read -r f; do [ ! -e "$f.complock-bak" ] || VIDEO_UNDO=1; done < <(user_video_files; printf '%s\n' "$CITADEL/cfg/video.txt")
    fi
    if [ "$VIDEO_ON" = 1 ]; then
        for f in "${VIDEO_FILES[@]}"; do
            if [ -f "$f" ]; then
                rc=0; video_min < "$f" > /dev/null || rc=$?
                [ "$rc" = 0 ] || VIDEO_DIFF=1
            elif [ -n "$VIDEO_SEED" ]; then VIDEO_DIFF=1; fi
        done
    fi
}

up_to_date() {
    [ "$N_NEED" = 0 ] && [ "${#STALE[@]}" = 0 ] && [ "$GI_STATE" = ok ] && [ "$SAVED" = 1 ] && [ "$VIDEO_DIFF" = 0 ] \
        && [ "$VIDEO_UNDO" = 0 ] && { [ "$VIDEO_ON" = 1 ] || [ "$ST_VIDEO" != true ]; }
}

# ---------------------------------------------------------------- video.txt

# Reads video.txt on stdin, writes it with the quality options at the game's lowest. Exits 10 when that changed something.
video_min() {
    awk '
    function norm(v) { gsub(/^[ \t]+|[ \t\r]+$/, "", v); v = tolower(v); return v == "false" ? "0" : v == "true" ? "1" : v }
    BEGIN {
        n = split("setting.mat_viewportscale=1 setting.r_citadel_ssao_quality=0 setting.r_effects_bloom=false setting.r_post_bloom=false " \
                  "setting.r_citadel_antialiasing=0 setting.r_citadel_upscaling=0 setting.r_depth_of_field=false setting.r_arealights=false " \
                  "setting.r_texture_stream_mip_bias=2 setting.r_dashboard_render_quality=0 setting.shaderquality=0 setting.r_citadel_fog_quality=0 " \
                  "setting.r_citadel_motion_blur=0 setting.r_citadel_shadow_quality=0 setting.useadvanced=1", kv, " ")
        for (i = 1; i <= n; i++) { split(kv[i], a, "="); K[i] = a[1]; V[a[1]] = a[2] }
        changed = 0; eol = "\n"
    }
    {
        line = $0
        if (line ~ /\r$/) eol = "\r\n"
        if (match(line, /^[ \t]*"[^"]*"[ \t]+"/)) {
            head = substr(line, 1, RLENGTH); rest = substr(line, RLENGTH + 1)
            key = head; sub(/^[ \t]*"/, "", key); sub(/".*$/, "", key); key = tolower(key)
            q = index(rest, "\"")
            if (q > 0 && (key in V) && !(key in seen)) {
                seen[key] = 1; val = substr(rest, 1, q - 1); same = 0
                if (key == "setting.mat_viewportscale") {
                    t = val; gsub(/^[ \t]+|[ \t]+$/, "", t)
                    if (t ~ /^[-+]?[0-9]*\.?[0-9]+([eE][-+]?[0-9]+)?$/ && (t + 0) - 1 < 0.005 && 1 - (t + 0) < 0.005) same = 1
                } else if (norm(val) == norm(V[key])) same = 1
                if (!same) { line = head V[key] substr(rest, q); changed = 1 }
            }
        }
        L[NR] = line
    }
    END {
        add = ""
        for (i = 1; i <= n; i++) if (!(K[i] in seen)) add = add "\t\"" K[i] "\"\t\t\"" V[K[i]] "\"" eol
        if (add != "") {
            last = 0
            for (i = NR; i >= 1; i--) if (index(L[i], "}")) { last = i; break }
            if (!last) exit 3
            changed = 1
        }
        for (i = 1; i <= NR; i++) { if (add != "" && i == last) printf "%s", add; printf "%s\n", L[i] }
        exit changed ? 10 : 0
    }'
}

user_video_files() {
    local root f
    while IFS= read -r root; do
        for f in "$root"/userdata/*/"$APPID"/local/cfg/video.txt; do
            [ -f "$f" ] && printf '%s\t%s\n' "$(stat -c %Y -- "$f")" "$f"
        done
    done < <(steam_roots) | sort -rn | cut -f2- | awk '!seen[$0]++'
}

video_targets() {
    VIDEO_FILES=(); VIDEO_SEED=""
    local -a user=(); local f
    while IFS= read -r f; do user+=("$f"); done < <(user_video_files)
    if grep -Eiq '^[[:space:]]*"UserSettingsPathID"[[:space:]]+"USRLOCAL"' "$TMP/gameinfo.expected"; then
        VIDEO_FILES=("${user[@]}")
    else
        VIDEO_FILES=("$CITADEL/cfg/video.txt")
        if [ ! -f "$CITADEL/cfg/video.txt" ] && [ "${#user[@]}" -gt 0 ]; then VIDEO_SEED=${user[0]}; fi
    fi
}

write_keeping_readonly() { # write_keeping_readonly SRC DEST
    local src=$1 dest=$2 ro=0
    if [ -f "$dest" ] && [ ! -w "$dest" ]; then ro=1; chmod u+w -- "$dest"; fi
    cat -- "$src" > "$dest"
    if [ "$ro" = 1 ]; then chmod a-w -- "$dest"; fi
}

video_apply() { # returns 0 when a file was written
    local f from rc any=1
    for f in "${VIDEO_FILES[@]}"; do
        from=$f; [ -f "$f" ] || from=$VIDEO_SEED
        [ -n "$from" ] && [ -f "$from" ] || continue
        rc=0; video_min < "$from" > "$TMP/video.new" || rc=$?
        if [ "$rc" = 3 ]; then die "video.txt isn't in the form the game writes: $from"; fi
        if [ -f "$f" ] && [ "$rc" = 0 ]; then continue; fi
        if [ -f "$f" ] && [ ! -e "$f.complock-bak" ]; then cp -p -- "$f" "$f.complock-bak"; fi
        mkdir -p -- "$(dirname -- "$f")"
        write_keeping_readonly "$TMP/video.new" "$f"
        any=0
    done
    return $any
}

video_restore() {
    local f any=1
    while IFS= read -r f; do
        [ -e "$f.complock-bak" ] || continue
        write_keeping_readonly "$f.complock-bak" "$f"
        rm -f -- "$f.complock-bak"
        any=0
    done < <(user_video_files; printf '%s\n' "$CITADEL/cfg/video.txt")
    return $any
}

# ---------------------------------------------------------------- downloads

DLTMP=""
fetch_part() { # fetch_part INDEX: downloads, unpacks and checks one pak into $DLTMP
    local i=$1 name size csize crc sha url n=0 got=0 dest hex want
    name=${P_NAME[$i]}; size=${P_SIZE[$i]}; csize=${P_CSIZE[$i]}; crc=${P_CRC[$i]}; sha=${P_SHA[$i]}
    dest="$DLTMP/$name"
    local -a pieces=() proto=(--proto '=https' --proto-redir '=https') bar=(-sS)
    case $BASE in http://*) proto=(--proto '=http,https' --proto-redir '=http,https') ;; esac
    if [ -t 2 ]; then bar=(-S -#); fi
    local -a urls=()
    read -r -a urls <<< "${P_URLS[$i]}"   # not word-split in place: a "?" in a url would be taken for a file pattern
    [ "${#urls[@]}" -gt 0 ] || die "pack part has no download url: $name"
    for url in "${urls[@]}"; do
        [[ $url =~ ^/[A-Za-z0-9._~/?=\&%+-]*$ ]] && [[ $url != //* ]] || die "refused unsafe site path: $url"
        curl -f -L "${bar[@]}" "${proto[@]}" -A "$UA" -H 'Accept-Encoding: identity' --connect-timeout 30 --speed-limit 1 --speed-time 30 \
            --max-filesize $(( csize - got > 0 ? csize - got : 1 )) --retry 3 --retry-delay 1 -C - -o "$dest.z$n" "$BASE$url" || die "couldn't download ${P_TITLE[$i]}. Check your connection and try again"
        got=$(( got + $(fsize "$dest.z$n") ))
        [ "$got" -le "$csize" ] || die "$name: the download is larger than the site says; nothing replaced"
        pieces+=("$dest.z$n"); n=$((n + 1))
    done
    [ "$got" = "$csize" ] || die "$name didn't check out; nothing replaced"
    # The site serves raw deflate. Wrapped in a gzip header and a trailer made from the CRC and size the site
    # lists, gzip itself refuses anything that isn't exactly that file.
    if ! { printf '\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03'; cat -- "${pieces[@]}"; le32 "$crc"; le32 $((size & 0xFFFFFFFF)); } \
            | gzip -dc 2>/dev/null | head -c $((size + 1)) > "$dest"; then
        rm -f -- "$dest"; die "$name didn't check out; nothing replaced"
    fi
    rm -f -- "${pieces[@]}"
    [ "$(fsize "$dest")" = "$size" ] || die "$name didn't check out; nothing replaced"
    if [[ ${name,,} == *_dir.vpk ]] && [ "$(od -An -N4 -tx1 "$dest" | tr -d ' \n')" != 3412aa55 ]; then die "$name isn't a pak; nothing replaced"; fi
    hex=$(sha256_file "$dest")
    if [[ ${urls[0]%%\?*} =~ \.([0-9a-f]{10})(\.[0-9]+)?\.z$ ]]; then
        want=${BASH_REMATCH[1]}
        [ "${hex:0:10}" = "$want" ] || die "$name didn't check out; nothing replaced"
    fi
    if [ "$sha" != - ] && [ "$hex" != "$sha" ]; then die "$name didn't check out; nothing replaced"; fi
}

free_number() { # free_number "taken numbers": a pak number above the pack's that nothing uses
    local top n name; local -A used=()
    top=$(jq -r .top "$PLAN"); is_num "$top" || top=0
    for n in $1; do used[$((10#$n))]=1; done
    while IFS= read -r name; do [[ $name =~ $PAK_RE ]] && used[$((10#${BASH_REMATCH[1]}))]=1; done < <(pak_files "$ADDONS"; [ -d "$ADDONS/.disabled" ] && pak_files "$ADDONS/.disabled")
    for (( n = top + 1; n < 100; n++ )); do
        if [ -z "${used[$n]:-}" ]; then printf '%02d' "$n"; return 0; fi
    done
    die "no free pak number left in addons"
}

# ---------------------------------------------------------------- the walkthrough

ANS=""; PICK=""; ASSUME_YES=0
interactive() { [ "$ASSUME_YES" = 0 ] && { [ -t 0 ] || [ -n "${COMPLOCK_ASK:-}" ]; }; }
ask() { ANS=""; if ! IFS= read -r -p "$1" ANS; then say; die "cancelled; nothing changed"; fi; }
yesno() { # yesno QUESTION DEFAULT(1|0) [YES-LABEL NO-LABEL]: a menu on a terminal, typed otherwise
    if can_menu; then
        if [ -z "${3:-}" ]; then say "$1"; fi
        menu "$([ "$2" = 1 ] && echo 1 || echo 2)" "${3:-Yes}" "${4:-No}"
        [ "$MENU_I" = 1 ]; return
    fi
    local hint="[y/N]"; [ "$2" = 1 ] && hint="[Y/n]"
    while :; do
        ask "$1 $hint "
        case ${ANS,,} in
            "") [ "$2" = 1 ]; return ;;
            y|yes) return 0 ;;
            n|no) return 1 ;;
            *) say "    ${C_E}Answer y or n, or press Enter for the default.${C_R}" ;;
        esac
    done
}
MENU_I=1; MENU_ON=0
can_menu() { [ -t 0 ] && [ -t 1 ] && [ "${TERM:-dumb}" != dumb ]; }
menu() { # menu CURRENT(1-based) LABEL...: arrow keys and Enter; sets MENU_I
    local cur=$1; shift
    local -a items=("$@"); local n=${#items[@]} i key rest rows vis top=1 mark
    [ "$cur" -ge 1 ] && [ "$cur" -le "$n" ] || cur=1
    # a list taller than the window scrolls inside it
    rows=$(stty size 2>/dev/null | cut -d' ' -f1); is_num "${rows:-}" || rows=24
    vis=$(( rows - 3 )); [ "$vis" -ge 3 ] || vis=3; [ "$vis" -le "$n" ] || vis=$n
    printf '\e[?25l'; MENU_ON=1
    while :; do
        if [ "$cur" -lt "$top" ]; then top=$cur; fi
        if [ "$cur" -ge $(( top + vis )) ]; then top=$(( cur - vis + 1 )); fi
        for (( i = top; i < top + vis; i++ )); do
            mark=" "
            if [ "$i" = "$top" ] && [ "$top" -gt 1 ]; then mark="^"; fi
            if [ "$i" = $(( top + vis - 1 )) ] && [ $(( top + vis - 1 )) -lt "$n" ]; then mark="v"; fi
            if [ "$i" = "$cur" ]; then printf '   %s%s%s>%s %s%s%s\e[K\n' "$C_D" "$mark" "$C_R" "$C_C$C_B" "$C_R$C_B" "${items[$((i - 1))]}" "$C_R"
            else printf '   %s%s%s  %s\e[K\n' "$C_D" "$mark" "$C_R" "${items[$((i - 1))]}"; fi
        done
        if ! IFS= read -rsn1 key; then printf '\e[?25h'; MENU_ON=0; say; die "cancelled; nothing changed"; fi
        case $key in
            $'\e') rest=""; IFS= read -rsn2 -t 0.2 rest || true
                   case $rest in '[A'|OA) cur=$(( cur > 1 ? cur - 1 : n )) ;; '[B'|OB) cur=$(( cur < n ? cur + 1 : 1 )) ;; esac ;;
            k|K) cur=$(( cur > 1 ? cur - 1 : n )) ;;
            j|J) cur=$(( cur < n ? cur + 1 : 1 )) ;;
            [1-9]) if [ "$key" -le "$n" ]; then cur=$key; fi ;;
            $'\x04'|q|Q) printf '\e[?25h'; MENU_ON=0; die "cancelled; nothing changed" ;;   # Ctrl-D arrives as a plain key here
            "") break ;;
        esac
        printf '\e[%dA' "$vis"
    done
    # fold the list away, leaving the choice
    printf '\e[%dA\e[J' "$vis"
    printf '    %s>%s %s%s%s\n' "$C_G$C_B" "$C_R" "$C_B" "${items[$((cur - 1))]}" "$C_R"
    printf '\e[?25h'; MENU_ON=0
    MENU_I=$cur
}

pick() { # pick CURRENT "id=title<1e>id=title...": sets PICK to the chosen id
    local cur=$1 n=0 def=1 it; local -a items=() ids=() labels=()
    IFS=$'\x1e' read -r -a items <<< "$2"
    for it in "${items[@]}"; do
        n=$((n + 1)); ids+=("${it%%=*}")
        if [ "${it%%=*}" = "$cur" ]; then def=$n; fi
        it=${it#*=}
        if [[ $it == *"   ("* ]]; then it="${it%%   (*}   ${C_G}(${it#*   (}${C_R}"; fi
        labels+=("$it")
    done
    if can_menu; then menu "$def" "${labels[@]}"; PICK=${ids[$((MENU_I - 1))]}; return; fi
    for (( n = 1; n <= ${#ids[@]}; n++ )); do
        if [ "$n" = "$def" ] && [ "${ids[$((n - 1))]}" = "$cur" ]; then printf '      %s%d)%s %s  %s(current)%s\n' "$C_B" "$n" "$C_R" "${labels[$((n - 1))]}" "$C_D" "$C_R"
        else printf '      %s%d)%s %s\n' "$C_B" "$n" "$C_R" "${labels[$((n - 1))]}"; fi
    done
    n=${#ids[@]}
    while :; do
        ask "    Which one? [$def] "
        [ -n "$ANS" ] || ANS=$def
        if [[ $ANS =~ ^[0-9]+$ ]] && [ "$ANS" -ge 1 ] && [ "$ANS" -le "$n" ]; then PICK=${ids[$((ANS - 1))]}; return; fi
        for it in "${ids[@]}"; do if [ "$it" = "$ANS" ]; then PICK=$it; return; fi; done
        say "    ${C_E}Type a number from 1 to $n.${C_R}"
    done
}

walkthrough() {
    base_selection
    local row group="" v; local -a rows=() f=()
    mapfile -t rows < <(jq -rn --slurpfile D "$PACK" --arg mode "$SEL_MODE" --arg code "$SEL_CODE" "$JQLIB"'
        def fps: [(.avg // empty | "avg " + tostring), (.low // empty | "1% low " + tostring)] | join(", ");
        def list: [choices[] | .id + "=" + ((.title // .id) | tostring) + (fps | if . != "" then "   (" + . + ")" else "" end)] | join("\u001e");
        (if $mode == "default" then defaults else decode($code) end) as $s
        | ( (D | basechoice[] | ["C", .id, (.title // .id), fps, (.text // ""), (.choice_label // "Choice"), $s[.id], list]),
            (D | fovdef | objects | ["F", ($s.fov // .default), .default, (D | fovvalues | join(" "))]),
            ([D.group[]? | objects | .id] as $g
             | (D.option | to_entries | map(select(.value | type == "object")) | sort_by([(.value.group as $x | $g | index($x)) // 999, .key]) | .[].value) | . as $o
                | ["O", .id, (.title // .id), fps, (.text // ""), (.warn // ""), (if ison($s; .id) then "1" else "0" end),
                   ($s[.id] | if type == "string" then . else ($o | defchoice.id // "") end), list,
                   (first(D.group[]? | objects | select(.id == $o.group) | .title) // "")]) )
        | map(tostring | gsub("[\\t\\r\\n\u001f]"; " ")) | join("\u001f")')
    [ "${#rows[@]}" -gt 0 ] || die "couldn't read the pack's options"
    say "${C_B}Choose what goes in your pack.${C_R} Press Enter to keep what is there now."
    if can_menu; then say "${C_D}Up/Down to move, Enter to choose.${C_R}"; fi
    for row in "${rows[@]}"; do
        IFS=$'\x1f' read -r -a f <<< "$row"
        case ${f[0]} in
            C)  say; say "  ${C_B}${f[2]}${C_R}  ${C_G}${f[3]:+(${f[3]})}${C_R}  ${C_D}always in the pack${C_R}"
                [ -z "${f[4]:-}" ] || say "    ${C_D}${f[4]}${C_R}"
                say "    ${f[5]}:"
                pick "${f[6]:-}" "${f[7]:-}"
                WITH+="${WITH:+,}${f[1]}:$PICK" ;;
            F)  say; say "  ${C_B}Field of view${C_R}"
                v=${f[3]#0 }
                say "    ${C_D}0 keeps the game's own; otherwise ${v%% *} to ${v##* } in steps of 0.05. CompLock's is ${f[2]}.${C_R}"
                if can_menu; then
                    v=""
                    for row in ${f[3]}; do
                        if [ "$row" = 0 ]; then v+="0=0   (the game's own)"$'\x1e'
                        elif [ "$row" = "${f[2]}" ]; then v+="$row=$row   (CompLock's)"$'\x1e'
                        else v+="$row=$row"$'\x1e'; fi
                    done
                    pick "${f[1]}" "${v%$'\x1e'}"; v=$PICK
                else while :; do
                    ask "    Field of view? [${f[1]}] "
                    v=${ANS:-${f[1]}}
                    if [[ $v =~ ^[0-9]+(\.[0-9]+)?$ ]] && [ "$v" != 0 ]; then v=$(printf '%.2f' "$v"); fi
                    case " ${f[3]} " in *" $v "*) break ;; esac
                    say "    ${C_E}That isn't one of the values.${C_R}"
                done; fi
                WITH+="${WITH:+,}fov:$v" ;;
            O)  if [ "${f[9]:-}" != "$group" ]; then group=${f[9]:-}; say; say "${C_B}${C_C}${group:-Other}${C_R}"; fi
                say; say "  ${C_B}${f[2]}${C_R}${f[3]:+  ${C_G}(${f[3]})${C_R}}"
                [ -z "${f[4]:-}" ] || say "    ${C_D}${f[4]}${C_R}"
                [ -z "${f[5]:-}" ] || say "    ${C_Y}Note: ${f[5]}${C_R}"
                if yesno "    Turn on?" "${f[6]}" On Off; then
                    if [ -n "${f[8]:-}" ]; then pick "${f[7]:-}" "${f[8]}"; WITH+="${WITH:+,}${f[1]}:$PICK"
                    else WITH+="${WITH:+,}${f[1]}"; fi
                else WITHOUT+="${WITHOUT:+,}${f[1]}"; fi ;;
        esac
    done
    if [ -z "$VIDEO_ARG" ]; then
        say; say "${C_B}${C_C}This PC${C_R}"; say
        say "  ${C_B}Recommended video settings${C_R}"
        say "    ${C_D}Sets the quality options in video.txt to the game's lowest and the render scale to 100%.${C_R}"
        say "    ${C_D}Resolution and window mode stay as they are. The old file is kept.${C_R}"
        if yesno "    Turn on?" "$([ "$ST_VIDEO" = true ] && echo 1 || echo 0)" On Off; then VIDEO_ARG=on; else VIDEO_ARG=off; fi
    fi
    say
}

# ---------------------------------------------------------------- commands

show_plan() {
    local i st col
    local row="  ${C_B}%-16s${C_R} %s %s%s${C_R}\n"
    say "${C_D}Game folder:${C_R} ${CITADEL%/game/citadel}"
    say "${C_D}Pack:${C_R}        ${C_B}${CODE:-none}${C_R}   ${C_D}($BASE/?pack=${CODE:-none}#build)${C_R}"
    say
    for i in "${!P_NAME[@]}"; do
        col=$C_Y
        case ${P_ST[$i]} in
            current) st="installed"; col=$C_G ;;
            missing) st="to install ($(human "${P_CSIZE[$i]}"))" ;;
            update)  st="update available ($(human "${P_CSIZE[$i]}"))" ;;
            changed) st="changed since it was installed: install asks first, or moves your copy aside ($(human "${P_CSIZE[$i]}"))" ;;
            kept|keepnew) st="kept as yours"; col=$C_D ;;
            foreign) st="another mod has this file name: it will be moved to a free number ($(human "${P_CSIZE[$i]}"))" ;;
        esac
        printf "$row" "${P_NAME[$i]}" "$(pad "${P_TITLE[$i]}" 48)" "$col" "$st"
    done
    for i in "${STALE[@]}"; do printf "$row" "$i" "$(pad "no longer in your selection" 48)" "$C_E" "to remove"; done
    for i in "${LEFT[@]}"; do printf "$row" "$i" "$(pad "not the pack's file any more" 48)" "$C_D" "left alone"; done
    col=$C_Y
    case $GI_STATE in
        ok)       st="installed"; col=$C_G ;;
        outdated) st="to update for this pack" ;;
        edited)   st="differs from the pack's: will be rewritten" ;;
        reset)    st="the game's own: will be replaced (the old one is kept as gameinfo.gi.complock-bak)" ;;
    esac
    printf "$row" "gameinfo.gi" "$(pad "CompLock's engine settings" 48)" "$col" "$st"
    if [ "$VIDEO_ON" = 1 ]; then
        col=$C_Y
        if [ "${#VIDEO_FILES[@]}" = 0 ] || { [ ! -f "${VIDEO_FILES[0]}" ] && [ -z "$VIDEO_SEED" ]; }; then st="no video.txt yet: start the game once, then run install again"
        elif [ "$VIDEO_DIFF" = 1 ]; then st="to set to the lowest settings"
        else st="installed"; col=$C_G; fi
        printf "$row" "video.txt" "$(pad "Recommended video settings" 48)" "$col" "$st"
    elif [ "$VIDEO_UNDO" = 1 ]; then
        printf "$row" "video.txt" "$(pad "Recommended video settings" 48)" "$C_Y" "to put back as it was"
    fi
    say
}

cmd_status() {
    locate_game; load_pack; load_state; make_plan; look
    show_plan
    local hint="complock install"
    if [ "$HAVE_CODE" = 1 ]; then hint+=" $CODE_ARG"; fi
    if [ -n "$WITH" ]; then hint+=" --with $WITH"; fi
    if [ -n "$WITHOUT" ]; then hint+=" --without $WITHOUT"; fi
    case $VIDEO_ARG in on) hint+=" --video" ;; off) hint+=" --no-video" ;; esac
    if up_to_date; then say "${C_G}${C_B}Up to date.${C_R}"
    elif [ "$ST_EXISTS" = 0 ] && [ "$HAVE_MODS" = 0 ]; then say "${C_Y}Not installed yet.${C_R} Run: ${C_B}$hint${C_R}   ($(human "$NEED_BYTES") to download)"
    else say "${C_Y}Changes to make.${C_R} Run: ${C_B}$hint${C_R}   ($(human "$NEED_BYTES") to download)"; fi
}

cmd_install() { # cmd_install [walk]
    locate_game; load_pack; load_state
    local asked=0
    if [ "${1:-}" = walk ] && interactive && [ "$HAVE_CODE" = 0 ] && [ -z "$WITH$WITHOUT" ]; then walkthrough; asked=1; fi
    make_plan; look
    show_plan
    if up_to_date; then say "${C_G}${C_B}Up to date.${C_R}"; return 0; fi
    if game_running; then die "Deadlock is running. Close it first"; fi
    # paks changed by hand since the pack put them there are never silently overwritten
    local i
    for i in "${!P_NAME[@]}"; do
        [ "${P_ST[$i]}" = changed ] || continue
        if interactive; then
            say "${C_Y}${P_NAME[$i]}${C_R} (${P_TITLE[$i]}) was changed since CompLock installed it."
            if yesno "Replace it with the pack's?" 0 "Replace it with the pack's" "Keep mine (CompLock leaves it alone while it stays as it is)"; then P_ST[$i]=update
            else P_ST[$i]=keepnew; fi
        else
            P_ST[$i]=foreign   # no one to ask: the copy is moved to a free number, like another mod's
        fi
    done
    recount
    if [ "$asked" = 1 ] && ! yesno "${C_B}Go ahead${C_R} ($(human "$NEED_BYTES") to download)?" 1; then say "${C_D}Nothing changed.${C_R}"; return 0; fi
    mkdir -p "$DATA"
    exec 9> "$DATA/install.lock"
    if command -v flock >/dev/null 2>&1 && ! flock -n 9; then die "CompLock is already installing in another terminal"; fi

    mkdir -p -- "$ADDONS"
    DLTMP="$ADDONS/.complock-tmp"
    rm -rf -- "$DLTMP"; mkdir -p -- "$DLTMP"
    local i name n nn free taken="" f to any
    local -a todo=() updated=() removed=() moved=()
    for i in "${!P_NAME[@]}"; do
        case ${P_ST[$i]} in missing|update|changed|foreign) todo+=("$i") ;; esac
    done
    if [ "${#todo[@]}" -gt 0 ] && [ "$LIVE" != 1 ]; then die "the site can't be reached, so the paks can't be downloaded. Try again later"; fi
    # 1. download and check everything before anything in the game folder changes
    n=0
    for i in "${todo[@]}"; do
        n=$((n + 1))
        say "${C_C}Downloading${C_R} ${C_B}${P_TITLE[$i]}${C_R} ${C_D}($n of ${#todo[@]}, $(human "${P_CSIZE[$i]}"))${C_R}"
        fetch_part "$i"
    done
    # 2. other mods under the pack's file names move, with their chunks, to free numbers
    for i in "${todo[@]}"; do
        [ "${P_ST[$i]}" = foreign ] || continue
        [[ ${P_NAME[$i]} =~ $PAK_RE ]]; nn=${BASH_REMATCH[1]}
        free=$(free_number "$taken"); taken+=" $free"
        while IFS= read -r name; do
            [[ $name =~ $PAK_RE ]] || continue
            [ "${BASH_REMATCH[1]}" = "$nn" ] || continue
            to="pak${free}_${BASH_REMATCH[2]}.vpk"
            mv -n -- "$ADDONS/$name" "$ADDONS/$to"
            [ ! -e "$ADDONS/$name" ] || die "couldn't move $name out of the way"
            moved+=("$name to $to")
        done < <(pak_files "$ADDONS")
    done
    # 3. the new paks go in
    for i in "${todo[@]}"; do
        mv -f -- "$DLTMP/${P_NAME[$i]}" "$ADDONS/${P_NAME[$i]}"
        any=0; for f in "${updated[@]}"; do [ "$f" = "${P_TITLE[$i]}" ] && any=1; done
        [ "$any" = 1 ] || updated+=("${P_TITLE[$i]}")
    done
    # 4. paks of options that were turned off go
    for name in "${STALE[@]}"; do rm -f -- "${ADDONS:?}/${name:?}"; removed+=("$name"); done
    # 5. gameinfo.gi
    local backed=0 wrote_gi=0
    if [ "$GI_STATE" != ok ]; then
        if [ -f "$GI" ]; then
            jq -n -j --rawfile cur "$GI" --rawfile exp "$TMP/gameinfo.expected" --slurpfile D "$PACK" "$JQLIB"' keep($exp; $cur)' > "$TMP/gameinfo.new" \
                || die "couldn't work out the new gameinfo.gi"
            if [ "$GI_STATE" = reset ] || { [ "$GI_STATE" = edited ] && [ ! -e "$GI.complock-bak" ]; }; then cp -f -- "$GI" "$GI.complock-bak"; backed=1; fi
        else
            cp -f -- "$TMP/gameinfo.expected" "$TMP/gameinfo.new"
        fi
        [ -s "$TMP/gameinfo.new" ] || die "couldn't work out the new gameinfo.gi"
        cat -- "$TMP/gameinfo.new" > "$GI"
        wrote_gi=1
        cp -f -- "$GI" "$TMP/gameinfo.state"
    else
        cp -f -- "$TMP/gameinfo.expected" "$TMP/gameinfo.state"
    fi
    # 6. video.txt, only when asked for
    local video_set=0
    if [ "$VIDEO_ON" = 1 ] && video_apply; then video_set=1; fi
    # 7. mods.txt and the state file
    cat -- "$TMP/mods.expected" > "$ADDONS/mods.txt"
    : > "$TMP/files.tsv"
    for i in "${!P_NAME[@]}"; do
        name=${P_NAME[$i]}; f="$ADDONS/$name"
        [ -f "$f" ] && [ "${P_ST[$i]}" != kept ] || continue
        if [ "${P_ST[$i]}" = keepnew ]; then printf '%s\t-\t%s\t%s\t%s\t1\n' "$name" "$(fsize "$f")" "$(crc32_file "$f")" "$(fticks "$f")" >> "$TMP/files.tsv"
        else printf '%s\t%s\t%s\t%s\t%s\t0\n' "$name" "${P_FILE[$i]}" "$(fsize "$f")" "${P_CRC[$i]}" "$(fticks "$f")" >> "$TMP/files.tsv"; fi
    done
    local old='{}'
    if [ "$ST_EXISTS" = 1 ]; then old=$(jq -c '(.files // {}) | with_entries(select((.value | type) == "object" and .value.keep == true))' "$ADDONS/complock.json" 2>/dev/null || echo '{}'); fi
    jq -Rn --arg pack "$CODE" --argjson app "$APP_VERSION" --argjson old "$old" --argjson video "$([ "$VIDEO_ON" = 1 ] && echo true || echo false)" \
        --argjson gsize "$(fsize "$TMP/gameinfo.state")" --argjson gcrc "$(crc32_file "$TMP/gameinfo.state")" '
        ([inputs | split("\t") | {key: .[0], value: ({src: (if .[5] == "1" then "" else .[1] end), size: (.[2] | tonumber), crc: (.[3] | tonumber), mtime: (.[4] | tonumber)}
            + (if .[5] == "1" then {keep: true} else {} end))}] | from_entries) as $files
        | {app: $app, pack: $pack, files: ($old + $files), gameinfo: {size: $gsize, crc: $gcrc}, video: $video}
        | if $video then .render_scale = 100 else . end' < "$TMP/files.tsv" > "$TMP/complock.json"
    cat -- "$TMP/complock.json" > "$ADDONS/complock.json"
    rm -rf -- "$DLTMP"; DLTMP=""
    if [ "$VIDEO_UNDO" = 1 ] && video_restore; then say "video.txt is the one from before again."; fi

    local IFS_=$IFS; IFS=,
    log "installed: ${updated[*]:-no pak}$([ "$wrote_gi" = 1 ] && echo ', gameinfo.gi')$([ "$video_set" = 1 ] && echo ', video.txt at the lowest settings')${removed:+; removed ${removed[*]}}${moved:+; moved ${moved[*]}}"
    IFS=$IFS_
    for f in "${moved[@]}"; do say "${C_Y}Moved another mod:${C_R} $f"; done
    for f in "${removed[@]}"; do say "${C_E}Removed:${C_R} $f"; done
    if [ "$backed" = 1 ]; then say "The gameinfo.gi from before is kept as gameinfo.gi.complock-bak."; fi
    if [ "$video_set" = 1 ]; then say "Video settings are set (the video.txt from before is kept beside it as video.txt.complock-bak)."; fi
    say "${C_G}${C_B}Installed.${C_R} Start Deadlock."
}

cmd_remove() {
    locate_game; load_pack; load_state
    if game_running; then die "Deadlock is running. Close it first"; fi
    local name path any=0 restored=0
    local -A owned=()
    for name in "${!ST_SIZE[@]}"; do [ "${ST_KEEP[$name]:-}" = true ] || owned[$name]=1; done
    for name in "${!LISTED[@]}"; do [ "${ST_KEEP[$name]:-}" = true ] || owned[$name]=1; done
    for name in "${!owned[@]}"; do
        path="${ADDONS:?}/${name:?}"; [ -f "$path" ] || continue
        # only what is still the pack's file goes: as it was written, or one the site lists
        if { [ -n "${ST_SIZE[$name]:-}" ] && [ "${ST_SIZE[$name]}" = "$(fsize "$path")" ] && [ "${ST_CRC[$name]}" = "$(crc_cached "$path")" ]; } || is_pack_file "$path"; then
            rm -f -- "${ADDONS:?}/${name:?}"; say "${C_E}Removed:${C_R} $name"; any=1
        else
            say "${C_Y}Left alone:${C_R} $name isn't the pack's file any more (it was changed or replaced)"
        fi
    done
    if [ "$HAVE_MODS" = 1 ]; then rm -f -- "${ADDONS:?}/mods.txt"; fi
    rm -f -- "${ADDONS:?}/complock.json"
    if [ -f "$GI.complock-bak" ]; then cat -- "$GI.complock-bak" > "$GI"; rm -f -- "$GI.complock-bak"; restored=1; fi
    local video=0
    if video_restore; then video=1; fi
    log "removed$([ "$restored" = 1 ] && echo ', gameinfo.gi restored')$([ "$video" = 1 ] && echo ', video.txt restored')"
    if [ "$any" = 0 ] && [ "$restored" = 0 ]; then say "The pack's files weren't there."; fi
    if [ "$restored" = 1 ]; then say "${C_G}${C_B}Removed.${C_R} gameinfo.gi is the one from before the pack again."
    else say "${C_G}${C_B}Removed.${C_R} To get the game's own gameinfo.gi back, verify the game files in Steam."; fi
    if [ "$video" = 1 ]; then say "video.txt is the one from before again."; fi
}

cmd_options() {
    load_pack
    local code="" mode=default src
    CITADEL=""
    if [ -n "$GAME_ARG" ] || [ -f "$DATA/game" ] || find_game >/dev/null 2>&1; then
        locate_game; load_state
        if src=$(installed_code); then code=$src; mode=decode; fi
    fi
    if [ "$HAVE_CODE" = 1 ]; then
        case $CODE_ARG in default|@default) mode=default ;; none) code=""; mode=decode ;; *) code=$CODE_ARG; mode=decode ;; esac
    fi
    jq -rn --slurpfile D "$PACK" --arg mode "$mode" --arg code "$code" --arg R "$C_R" --arg B "$C_B" --arg G "$C_G" --arg Y "$C_Y" --arg Dm "$C_D" --arg C "$C_C" "$JQLIB"'
        def pad($n): . + (" " * ([0, $n - length] | max));
        def fps: $G + ([(.avg // empty | "avg " + .), (.low // empty | "1% low " + .)] | join(", ")) + $R;
        def pick($s): if (choices | length) == 0 then empty else
            "      " + $Dm + (.choice_label // "choices") + ":" + $R + " " + ([. as $o | choices[] | if $s[$o.id] == .id then $G + $B + .id + "*" + $R else .id end] | join("  ")) end;
        (if $mode == "default" then defaults else decode($code) end) as $s
        | $Dm + "Selection: " + $R + $B + (($s | encode) | if . == "" then "none" else . end) + $R + (if $mode == "default" then "   (the site'"'"'s default)" else "" end),
          "",
          $B + $C + "Always in the pack" + $R,
          (D.base[] | objects | "  [" + $G + "x" + $R + "] " + $B + (.id | pad(18)) + $R + (.title // "" | pad(30)) + fps, pick($s)),
          (D | fovdef | objects | "      " + $Dm + "fov:" + $R + " 0 (stock) or " + (.from | tostring) + " to " + (.to | tostring) + " in steps of " + (.by | tostring)
              + "; now " + ($s.fov // .default) + (if $s.fov == null then " (CompLock'"'"'s)" else "" end)),
          "",
          $B + $C + "Options" + $R,
          (D.option[] | objects | "  [" + (if ison($s; .id) then $G + "x" + $R else " " end) + "] " + $B + (.id | pad(18)) + $R + (.title // "" | pad(30)) + fps,
              pick($s), (.warn // empty | "      " + $Y + "note: " + . + $R)),
          "",
          $Dm + "Change them with the walkthrough (complock install), or directly:" + $R,
          "  complock install --with cloth,particles:reduced --without soundcap"'
}

cmd_find() {
    local c
    if [ -n "${1:-}" ]; then
        if c=$(citadel_of "$1" near); then say "found: $c"; else say "found: nothing (there is no game/citadel/gameinfo.gi in $1)"; exit 3; fi
    elif c=$(find_game); then say "found: $c"
    else say "found: nothing"; exit 3; fi
}

# ---------------------------------------------------------------- command line

main() {
    local cmd="" ; local -a rest=()
    while [ $# -gt 0 ]; do
        case $1 in
            --game) [ $# -ge 2 ] || die "--game needs a folder"; GAME_ARG=$2; shift 2 ;;
            --game=*) GAME_ARG=${1#*=}; shift ;;
            --with) [ $# -ge 2 ] || die "--with needs a list"; WITH+="${WITH:+,}$2"; shift 2 ;;
            --with=*) WITH+="${WITH:+,}${1#*=}"; shift ;;
            --without) [ $# -ge 2 ] || die "--without needs a list"; WITHOUT+="${WITHOUT:+,}$2"; shift 2 ;;
            --without=*) WITHOUT+="${WITHOUT:+,}${1#*=}"; shift ;;
            --video) VIDEO_ARG=on; shift ;;
            --no-video) VIDEO_ARG=off; shift ;;
            -y|--yes) ASSUME_YES=1; shift ;;
            -h|--help|help) usage; exit 0 ;;
            -*) die "unknown option $1 (see: complock --help)" ;;
            *) if [ -z "$cmd" ]; then cmd=$1; else rest+=("$1"); fi; shift ;;
        esac
    done
    [ -n "$cmd" ] || { usage; exit 0; }
    setup_colors
    need_tools
    if [ "$cmd" != find ] && [ "${#rest[@]}" -gt 0 ]; then CODE_ARG=${rest[0]}; HAVE_CODE=1; fi
    if [ "${#rest[@]}" -gt 1 ]; then die "too many arguments (see: complock --help)"; fi
    case $cmd in
        status|look) cmd_status ;;
        install|apply) cmd_install walk ;;
        update) [ "$HAVE_CODE" = 0 ] || die "update takes no pack code; use install to change the selection"; cmd_install ;;
        remove|uninstall) [ "$HAVE_CODE" = 0 ] || die "remove takes no arguments"; cmd_remove ;;
        options|list) cmd_options ;;
        find) cmd_find "${rest[0]:-}" ;;
        *) die "unknown command '$cmd' (see: complock --help)" ;;
    esac
}

main "$@"
