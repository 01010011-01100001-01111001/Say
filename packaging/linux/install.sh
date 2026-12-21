#!/bin/sh
# Install the SAY compiler from a release archive.
# Usage: ./install.sh [--prefix DIR]
set -eu

usage() {
    cat <<'EOF'
Usage: ./install.sh [--prefix DIR]

Installs `say` (and its license) from this release archive.
Default prefix: /usr/local when run as root, otherwise ~/.local.
EOF
}

prefix=""
while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)
            [ $# -ge 2 ] || { echo "install.sh: --prefix needs a directory" >&2; exit 2; }
            prefix="$2"
            shift 2
            ;;
        --prefix=*)
            prefix="${1#--prefix=}"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "install.sh: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
binary="$script_dir/say"
if [ ! -f "$binary" ]; then
    echo "install.sh: bundled 'say' binary not found next to this script" >&2
    exit 1
fi

if [ -z "$prefix" ]; then
    if [ "$(id -u)" -eq 0 ]; then
        prefix="/usr/local"
    else
        prefix="${HOME}/.local"
    fi
fi

bindir="$prefix/bin"
licensedir="$prefix/share/licenses/say"
mkdir -p "$bindir" "$licensedir"

if command -v install >/dev/null 2>&1; then
    install -m 0755 "$binary" "$bindir/say"
    if [ -f "$script_dir/LICENSE" ]; then
        install -m 0644 "$script_dir/LICENSE" "$licensedir/LICENSE"
    fi
else
    cp "$binary" "$bindir/say"
    chmod 0755 "$bindir/say"
    if [ -f "$script_dir/LICENSE" ]; then
        cp "$script_dir/LICENSE" "$licensedir/LICENSE"
    fi
fi

installed_version=$("$bindir/say" --version)
echo "Installed $installed_version to $bindir/say"
case ":${PATH:-}:" in
    *":$bindir:"*) ;;
    *) echo "Note: add $bindir to your PATH to run 'say' from any shell." ;;
esac
