#!/usr/bin/env bash
# Applies Gladia's security floor to a wandb source tree (an upstream release tag) and stamps the
# version with a local label (0.30.0 -> 0.30.0+gladia.1). Run from the source root, Go on PATH.
#
# The floor: the Go toolchain wandb-core is built with (the `go` line of core/go.mod, which the
# release build downloads) and the Go modules it links, raised only when the tag is below them.
# Add a line here when an image scan flags a new fixable finding in wandb-core, then bump REV in
# .github/workflows/release.yml to rebuild the current release.
set -euo pipefail

LABEL="${1:?usage: patch.sh <local version label, e.g. gladia.1>}"
GO_MIN=1.27.5                       # CVE-2026-78667, CVE-2026-78669, CVE-2026-97031, CVE-2026-111943 (eMudhra), CVE-2026-97044, CVE-2026-97047, CVE-2026-97048, CVE-2026-97049, CVE-2026-97050, CVE-2026-97053 (Go stdlib)
MODULES=(
    "golang.org/x/net@v0.64.0"      # CVE-2026-78669, CVE-2026-78661, CVE-2026-97044, CVE-2026-97047
)

# true when version $1 < version $2 (both without a leading v)
lt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }

cd core
before="$(go list -mod=mod -m all)"
have_go="$(go mod edit -json | python3 -c 'import json,sys; print(json.load(sys.stdin)["Go"])')"
if lt "$have_go" "$GO_MIN"; then
    echo "go directive: $have_go -> $GO_MIN"
    go mod edit -go="$GO_MIN" -toolchain=none
fi
for spec in "${MODULES[@]}"; do
    mod="${spec%@*}" want="${spec#*@}"
    have="$(go list -mod=mod -m -f '{{.Version}}' "$mod")"
    if lt "${have#v}" "${want#v}"; then
        echo "$mod: $have -> $want"
        go get "$spec"
    fi
done
go mod tidy
# wandb-core builds with -mod=vendor, and upstream patched some vendored code by hand (arrow-go): a
# full `go mod vendor` would drop that. Only the modules whose version changed are re-vendored.
after="$(go list -mod=mod -m all)"
fresh="$(mktemp -d)/vendor"
go mod vendor -o "$fresh"
for mod in $(comm -13 <(sort <<<"$before") <(sort <<<"$after") | cut -d' ' -f1); do
    rm -rf "vendor/$mod"
    if [ -d "$fresh/$mod" ]; then
        mkdir -p "vendor/$(dirname "$mod")"
        cp -R "$fresh/$mod" "vendor/$mod"
        echo "re-vendored $mod"
    fi
done
cp "$fresh/modules.txt" vendor/modules.txt
rm -rf "$(dirname "$fresh")"
go build -mod=vendor -tags "disable_grpc_modules parquet_read_only" -o /dev/null ./cmd/wandb-core
cd ..

base="$(sed -n 's/^__version__ = "\(.*\)"$/\1/p' wandb/__init__.py)"
new="${base}+${LABEL}"
sed -i.bak "s/^__version__ = \"$base\"/__version__ = \"$new\"/" wandb/__init__.py
sed -i.bak "s/__version__: str = \"$base\"/__version__: str = \"$new\"/" wandb/__init__.pyi wandb/__init__.template.pyi
sed -i.bak "s/Version = \"$base\"/Version = \"$new\"/" core/internal/version/version.go
rm -f wandb/__init__.py.bak wandb/__init__.pyi.bak wandb/__init__.template.pyi.bak core/internal/version/version.go.bak
grep -q "\"$new\"" wandb/__init__.py core/internal/version/version.go
echo "version: $new"
