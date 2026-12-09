#!/usr/bin/env bash
# Smoke tests after every deployment, on staging and on prod (Auftrag 324-3, Teil 2):
# does the environment run at all, with the expected versions? Read-only.
#
# Usage: deploy/checks/smoke-test.sh <backend-version> <frontend-version> <report-dir>
# Needs FRONTEND_URL and WEB_CONSOLE_URL of the environment (GitHub Environment vars).
# Backend and frontend can expect different versions: only changed parts are deployed.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

backend=$1
frontend=$2
CHECKS_TITLE="Smoke-Tests ${ENVIRONMENT:-} (Backend $backend, Frontend $frontend)"
chrome=${CHROME:-google-chrome}

# a few attempts: right after a restart nginx or S3 may need a moment
get() { curl -fsS --max-time 10 --retry 5 --retry-delay 3 --retry-all-errors "$@"; }

page_has_version_fields() {
  get "$FRONTEND_URL" | grep -q 'id="frontend-version"' && echo "index.html mit Versionsanzeige"
}

config_points_to_web_console() {
  get "${FRONTEND_URL}config.js" | grep -qF "webConsoleUrl: \"$WEB_CONSOLE_URL\"" \
    && echo "webConsoleUrl = $WEB_CONSOLE_URL" \
    || { echo "config.js zeigt nicht auf $WEB_CONSOLE_URL"; return 1; }
}

version_json() { get "${FRONTEND_URL}version.json" | sed -n 's/.*"version" *: *"\([^"]*\)".*/\1/p'; }

web_console_answers() {
  get "$WEB_CONSOLE_URL" | grep -qi '<html' && echo "HTTP 200, Terminal-Seite"
}

# What a player sees: the page rendered by a real browser (headless Chrome), with
# app.js, config.js, version.json and the backend's /version loaded.
shown_versions() {
  local dom shown_frontend shown_backend
  dom=$("$chrome" --headless=new --no-sandbox --disable-gpu --virtual-time-budget=15000 \
    --dump-dom "$FRONTEND_URL" 2>/dev/null) || { echo "Browser konnte die Seite nicht laden"; return 1; }
  shown_frontend=$(sed -n 's/.*id="frontend-version">\([^<]*\)<.*/\1/p' <<< "$dom")
  shown_backend=$(sed -n 's/.*id="backend-version">\([^<]*\)<.*/\1/p' <<< "$dom")
  [[ "$shown_frontend" == "$frontend" && "$shown_backend" == "$backend" ]] \
    && echo "Seite zeigt Frontend $shown_frontend · Backend $shown_backend" \
    || { echo "Seite zeigt Frontend '$shown_frontend' · Backend '$shown_backend'"; return 1; }
}

checks_begin smoke "$3"
check "Frontend erreichbar" page_has_version_fields
check "config.js der Umgebung zeigt auf ihre Web-Konsole" config_points_to_web_console
check "Frontend meldet Version $frontend (version.json)" expect_equal "$frontend" "$(version_json)"
check "Web-Konsole erreichbar" web_console_answers
check "Backend meldet Version $backend (/version)" expect_equal "$backend" "$(get "${WEB_CONSOLE_URL}version")"
check "Frontend zeigt im Browser die erwarteten Versionen" shown_versions
checks_end
