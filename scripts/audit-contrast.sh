#!/bin/bash
# Run the reusable contrast gate against this app's semantic token pairs.
# The skill is installed at ~/.agents/skills/app-release-audit-skill by default.
set -euo pipefail
PROJ="$(cd "$(dirname "$0")/.." && pwd)"
SKILL="${APP_RELEASE_AUDIT_SKILL:-$HOME/.agents/skills/app-release-audit-skill/scripts/contrast_audit.py}"
if [ ! -f "$SKILL" ]; then
  echo "Contrast skill not found at $SKILL" >&2
  echo "Install: cp -R app-release-audit-skill ~/.agents/skills/" >&2
  exit 2
fi
python3 "$SKILL" "$PROJ" --config "$PROJ/contrast-audit.json" --out "$PROJ/audit" "$@"
