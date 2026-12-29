#!/bin/sh
# ============================================================================
# Compare the live config on both machines with what config.env + the
# templates say it should be, so the two cannot silently drift.
#   ./sync.sh              show what differs (dry run)
#   ./sync.sh --apply      pull live copies of NON-templated files into the repo
#   ./sync.sh --tailscale  reach the laptop over the tailnet instead of the LAN
# Then review with `git diff` and commit.
#
# Templated files are never pulled back: the repo's version of them is
# config.env plus a .tmpl, and a rendered file cannot be un-rendered. For those
# this script shows a diff and tells you to fix the source instead.
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1
REPO=$(pwd)
MANIFEST="$REPO/config/MANIFEST"

APPLY=0; TS=0
for a in "$@"; do
    case "$a" in
      --apply)     APPLY=1 ;;
      --tailscale) TS=1 ;;
      *) echo "usage: $0 [--apply] [--tailscale]"; exit 1 ;;
    esac
done

[ -f config.env ] || { echo "sync.sh: no config.env"; exit 1; }
. ./config.env

# Everything machine-specific comes from config.env -- there is nothing to
# scrape out of another file any more. (README drift playbook.)
if [ $TS -eq 1 ]; then
    LAPTOP="$LAPTOP_USER@$LAPTOP_TS_IP"
    SSH="ssh -n -o BatchMode=yes -o ConnectTimeout=8 -o HostKeyAlias=$LAPTOP_IP"
else
    LAPTOP="$LAPTOP_USER@$LAPTOP_IP"
    SSH="ssh -n -o BatchMode=yes -o ConnectTimeout=6"
fi

./render.sh --quiet || exit 1

[ $APPLY -eq 0 ] && echo "*** DRY RUN - nothing will be written. Use --apply. ***"
echo "laptop: $LAPTOP"
echo

differ=0; same=0; skipped=0; unread=0; blocked=0

while read -r machine repo_path install_path flags <&3; do
    case "$machine" in ''|\#*) continue ;; esac

    # A 'link' target IS the repo file, so there is nothing to pull back.
    case ",$flags," in *,link,*)
        echo "  --  $repo_path  (symlinked; always in sync)"
        skipped=$((skipped+1)); continue ;;
    esac

    # For a template, the thing to compare against is the rendered output.
    is_tmpl=0
    compare_to="$repo_path"
    case ",$flags," in *,tmpl,*)
        is_tmpl=1
        compare_to="build/${repo_path%.tmpl}"
        [ -f "$compare_to" ] || { echo "  ??  $repo_path  (not rendered)"; unread=$((unread+1)); continue; }
        ;;
    esac

    tmp=$(mktemp) || exit 1
    if [ "$machine" = main ]; then
        target=$(eval echo "$install_path")
        if [ -r "$target" ]; then cp "$target" "$tmp"; else rm -f "$tmp"; tmp=""; fi
    else
        # install_path may be ~-relative (remote $HOME) or absolute.
        if ! $SSH "$LAPTOP" "cat ${install_path}" > "$tmp" 2>/dev/null; then
            rm -f "$tmp"; tmp=""
        fi
    fi

    if [ -z "$tmp" ]; then
        echo "  ??  $repo_path  (could not read live file on $machine)"
        unread=$((unread+1)); continue
    fi

    if cmp -s "$tmp" "$compare_to"; then
        same=$((same+1))
    else
        differ=$((differ+1))
        if [ $is_tmpl -eq 1 ]; then
            echo "  !!  $install_path on $machine DIFFERS from $compare_to"
            echo "      (generated file -- fix config.env or $repo_path, then ./install.sh --apply)"
            diff -u "$compare_to" "$tmp" 2>/dev/null | sed -n '3,12p' | sed 's/^/        /'
            blocked=$((blocked+1))
        else
            echo "  !!  $repo_path  DIFFERS from live $machine copy"
            if [ $APPLY -eq 1 ]; then
                cp "$tmp" "$repo_path"
                case ",$flags," in *,exec,*) chmod +x "$repo_path" ;; esac
                echo "      updated in repo"
            fi
        fi
    fi
    rm -f "$tmp"
done 3< "$MANIFEST"

echo
echo "in sync: $same   differing: $differ   symlinked: $skipped   unreadable: $unread"
if [ $blocked -gt 0 ]; then
    echo "$blocked of those are generated from config.env and were NOT pulled back."
    echo "  -> ./install.sh --apply   to push config.env out over them"
fi
if [ $differ -gt $blocked ] && [ $APPLY -eq 0 ]; then
    echo "run ./sync.sh --apply to bring the repo up to date, then: git diff"
fi
