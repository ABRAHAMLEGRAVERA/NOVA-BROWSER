#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PBXPROJ="$ROOT_DIR/NOVABrowser.xcodeproj/project.pbxproj"

if [[ ! -f "$PBXPROJ" ]]; then
  echo "Error: no se encontró $PBXPROJ" >&2
  exit 1
fi

CURRENT_BUILD=$(grep -m1 'CURRENT_PROJECT_VERSION = ' "$PBXPROJ" | sed -E 's/.*CURRENT_PROJECT_VERSION = ([0-9]+);/\1/')
CURRENT_MARKETING=$(grep -m1 'MARKETING_VERSION = ' "$PBXPROJ" | sed -E 's/.*MARKETING_VERSION = ([^;]+);/\1/')

NEW_BUILD="${1:-$((CURRENT_BUILD + 1))}"
NEW_MARKETING="${2:-$CURRENT_MARKETING}"

if ! [[ "$NEW_BUILD" =~ ^[0-9]+$ ]]; then
  echo "Error: el número de build debe ser entero positivo (recibido: $NEW_BUILD)" >&2
  exit 1
fi

python3 - "$PBXPROJ" "$NEW_BUILD" "$NEW_MARKETING" <<'PY'
import re
import sys

pbxproj_path, new_build, new_marketing = sys.argv[1], sys.argv[2], sys.argv[3]
with open(pbxproj_path, "r", encoding="utf-8") as f:
    content = f.read()

updated, build_count = re.subn(
    r"(CURRENT_PROJECT_VERSION = )[^;]+;",
    rf"\g<1>{new_build};",
    content,
)
updated, marketing_count = re.subn(
    r"(MARKETING_VERSION = )[^;]+;",
    rf"\g<1>{new_marketing};",
    updated,
)

if build_count < 2 or marketing_count < 2:
    raise SystemExit(
        f"Unexpected replacement counts: build={build_count}, marketing={marketing_count}"
    )

with open(pbxproj_path, "w", encoding="utf-8") as f:
    f.write(updated)
PY

echo "Versión actualizada en project.pbxproj: MARKETING_VERSION=$NEW_MARKETING, CURRENT_PROJECT_VERSION=$NEW_BUILD"
