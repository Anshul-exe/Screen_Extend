#!/bin/sh
# ============================================================================
# render.sh -- expand config/**/*.tmpl into build/, substituting config.env.
#
#   ./render.sh            render, then show what changed vs the live machines
#   ./render.sh --quiet    render only (used by install.sh and sync.sh)
#
# build/ is generated and gitignored. It holds the EXACT bytes that install.sh
# copies out, so `diff build/<path> <live file>` is always a fair comparison.
#
# A template uses {{VAR}} for any key in config.env, plus these derived keys:
#   MAIN_SIDE          the side main sits on, opposite LAPTOP_SIDE
#   LAPTOP_SSH         LAPTOP_USER@LAPTOP_IP
#   LAPTOP_SSH_TS      LAPTOP_USER@LAPTOP_TS_IP
#   MAIN_HOME          /home/MAIN_USER
#   LAPTOP_HOME        /home/LAPTOP_USER
#   CLIPBOARD_SIZE_MB  CLIPBOARD_SIZE_KB / 1024, for comments
# An unknown {{VAR}} is a hard error -- a typo can never reach a live machine.
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1
REPO=$(pwd)
QUIET=0; [ "${1:-}" = "--quiet" ] && QUIET=1

[ -f config.env ] || { echo "render.sh: no config.env next to this script" >&2; exit 1; }
. ./config.env

# ---- derived values -------------------------------------------------------
case "$LAPTOP_SIDE" in
  right) MAIN_SIDE=left  ;;
  left)  MAIN_SIDE=right ;;
  *) echo "render.sh: LAPTOP_SIDE must be 'left' or 'right', got '$LAPTOP_SIDE'" >&2; exit 1 ;;
esac
LAPTOP_SSH="$LAPTOP_USER@$LAPTOP_IP"
LAPTOP_SSH_TS="$LAPTOP_USER@$LAPTOP_TS_IP"
MAIN_HOME="/home/$MAIN_USER"
LAPTOP_HOME="/home/$LAPTOP_USER"
CLIPBOARD_SIZE_MB=$((CLIPBOARD_SIZE_KB / 1024))

# The substitution table: every key render.sh will replace. Built from
# config.env itself so a new variable there needs no change here.
vars_file=$(mktemp) || exit 1
trap 'rm -f "$vars_file"' EXIT INT TERM
sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p' config.env | while read -r k; do
    eval "v=\${$k}"
    printf '%s\t%s\n' "$k" "$v"
done > "$vars_file"
for k in MAIN_SIDE LAPTOP_SSH LAPTOP_SSH_TS MAIN_HOME LAPTOP_HOME CLIPBOARD_SIZE_MB; do
    eval "v=\${$k}"
    printf '%s\t%s\n' "$k" "$v" >> "$vars_file"
done

render_one() {  # $1 = template path, $2 = output path
    mkdir -p "$(dirname "$2")"
    awk -v vf="$1" '
        BEGIN {
            FS = "\t"
            while ((getline line < ENVIRON["VARS_FILE"]) > 0) {
                split(line, a, "\t"); val[a[1]] = a[2]
            }
        }
        {
            out = ""; rest = $0
            while (match(rest, /\{\{[A-Z_][A-Z0-9_]*\}\}/)) {
                key = substr(rest, RSTART + 2, RLENGTH - 4)
                if (!(key in val)) {
                    printf("render.sh: %s line %d: {{%s}} is not in config.env\n", vf, NR, key) > "/dev/stderr"
                    bad = 1
                }
                out = out substr(rest, 1, RSTART - 1) val[key]
                rest = substr(rest, RSTART + RLENGTH)
            }
            print out rest
        }
        END { if (bad) exit 1 }
    ' "$1" > "$2.part" || { rm -f "$2.part"; return 1; }
    mv "$2.part" "$2"
}
export VARS_FILE="$vars_file"

rendered=0; failed=0
for tmpl in $(find config -name '*.tmpl' | sort); do
    out="build/${tmpl%.tmpl}"
    if render_one "$tmpl" "$out"; then
        rendered=$((rendered+1))
        [ $QUIET -eq 0 ] && echo "  rendered  $out"
    else
        failed=$((failed+1))
        echo "  FAILED    $tmpl" >&2
    fi
done

if [ $failed -gt 0 ]; then
    echo >&2
    echo "render.sh: $failed template(s) failed -- nothing was installed." >&2
    exit 1
fi

[ $QUIET -eq 0 ] && {
    echo
    echo "$rendered template(s) rendered into $REPO/build"
    echo "Next: ./sync.sh (compare with the live machines) or ./install.sh --apply"
}
exit 0
