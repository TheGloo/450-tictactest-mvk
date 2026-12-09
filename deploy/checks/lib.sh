# Small test runner for checks against a running environment (sourced, not executed).
# Every check is one command: exit 0 = passed. The checks only read, they never change
# anything in the environment.
#
#   source deploy/checks/lib.sh
#   checks_begin smoke "$report_dir"
#   check "Backend meldet 1.7.0" expect_equal 1.7.0 "$(curl ...)"
#   checks_end            # writes <dir>/<suite>.md and <dir>/<suite>.xml, exit 1 on failure

checks_begin() {
  suite=$1
  report_dir=$2
  mkdir -p "$report_dir"
  check_names=() check_results=() check_details=() check_seconds=()
}

# check <name> <command> [args...]
check() {
  local name=$1 output result start=$SECONDS
  shift
  if output=$("$@" 2>&1); then result=passed; else result=failed; fi
  check_names+=("$name")
  check_results+=("$result")
  check_details+=("$(tr '\n|' ' /' <<< "$output" | cut -c1-300)")
  check_seconds+=($((SECONDS - start)))
  if [[ $result == passed ]]; then
    echo "PASS  $name"
  else
    echo "FAIL  $name: $output"
  fi
}

expect_equal() { # expect_equal <expected> <actual>
  [[ "$1" == "$2" ]] && echo "$2" || { echo "erwartet '$1', erhalten '$2'"; return 1; }
}

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' <<< "$1"; }

checks_end() {
  local i failed=0 md="$report_dir/$suite.md" xml="$report_dir/$suite.xml"
  for i in "${!check_names[@]}"; do [[ ${check_results[$i]} == failed ]] && failed=$((failed + 1)); done

  {
    echo "### ${CHECKS_TITLE:-$suite}"
    echo
    echo "| | Prüfung | Ergebnis |"
    echo "|---|---|---|"
    for i in "${!check_names[@]}"; do
      echo "| ${check_results[$i]/passed/✅} | ${check_names[$i]} | ${check_details[$i]} |" | sed 's/| failed |/| ❌ |/'
    done
    echo
    echo "${#check_names[@]} Prüfungen, $failed fehlgeschlagen."
  } > "$md"

  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo "<testsuite name=\"$(xml_escape "${CHECKS_TITLE:-$suite}")\" tests=\"${#check_names[@]}\" failures=\"$failed\" timestamp=\"$(date -u +%Y-%m-%dT%H:%M:%S)\">"
    for i in "${!check_names[@]}"; do
      echo "  <testcase classname=\"$suite\" name=\"$(xml_escape "${check_names[$i]}")\" time=\"${check_seconds[$i]}\">"
      [[ ${check_results[$i]} == failed ]] && echo "    <failure message=\"$(xml_escape "${check_details[$i]}")\"/>"
      echo "  </testcase>"
    done
    echo "</testsuite>"
  } > "$xml"

  [[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && cat "$md" >> "$GITHUB_STEP_SUMMARY"
  [[ $failed == 0 ]]
}
