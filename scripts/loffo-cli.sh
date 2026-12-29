#!/bin/sh
# loffo — Open a repository folder, file, or file:line in Loffo.app.
# Examples:
#   loffo
#   loffo .
#   loffo --diff
#   loffo path/to/File.swift:142
set -eu

diff_flag="0"
target="."
has_target="0"

for arg in "$@"; do
    case "$arg" in
        -h|--help)
            cat <<'EOF'
Usage: loffo [--diff] [folder | file[:line]]

Open a local repository or jump directly to a file and line in Loffo (read-only).

Options:
  -d, --diff    Open directly in Git Changes review mode
  -h, --help    Show this help message
EOF
            exit 0
            ;;
        -d|--diff)
            diff_flag="1"
            ;;
        *)
            target="$arg"
            has_target="1"
            ;;
    esac
done

cwd=$(pwd -P)
app_path=""
if [ -d "/Applications/Loffo.app" ]; then
    app_path="/Applications/Loffo.app"
elif [ -d "${HOME}/Applications/Loffo.app" ]; then
    app_path="${HOME}/Applications/Loffo.app"
fi

url=$(python3 - "$target" "$cwd" "$diff_flag" <<'PY'
import sys, urllib.parse
target, cwd, diff = sys.argv[1], sys.argv[2], sys.argv[3]
params = urllib.parse.urlencode({"target": target, "cwd": cwd, "diff": diff})
print(f"loffo://open?{params}")
PY
)

if [ -n "$app_path" ]; then
    open -a "$app_path" "$url"
else
    open -b "app.loffo.Loffo" "$url" 2>/dev/null || {
        printf 'loffo: Loffo.app not found in /Applications or ~/Applications.\n' >&2
        exit 1
    }
fi
