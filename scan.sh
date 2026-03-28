#!/usr/bin/env bash
set -euo pipefail

# SiteShadow SAST Scanner for GitHub Actions
# Scans changed files in a PR against the SiteShadow API

API_URL="https://api.siteshadow.com/analyze"
SARIF_URL="https://api.siteshadow.com/analyze/sarif"
CHANGED_FILES="/tmp/ss-changed-files.txt"
SARIF_OUT="/tmp/ss-results.sarif"
RESULTS_DIR="/tmp/ss-results"
mkdir -p "$RESULTS_DIR"

# Supported file extensions
SUPPORTED_EXT="py|js|jsx|mjs|ts|tsx|java|cs|go|rb|php|ps1|psm1|graphql|gql|proto|razor"
SUPPORTED_CONFIG="Dockerfile|docker-compose\.ya?ml|\.ya?ml|\.json|\.tf|\.hcl"

# Severity ordering for fail-on comparison
severity_rank() {
  case "$1" in
    critical) echo 4 ;;
    high)     echo 3 ;;
    medium)   echo 2 ;;
    low)      echo 1 ;;
    *)        echo 0 ;;
  esac
}

FAIL_RANK=$(severity_rank "${FAIL_ON:-critical}")

# Filter to scannable files
SCAN_FILES=()
while IFS= read -r file; do
  [[ -z "$file" ]] && continue
  [[ ! -f "$file" ]] && continue
  if echo "$file" | grep -qE "\.($SUPPORTED_EXT)$|($SUPPORTED_CONFIG)$"; then
    SCAN_FILES+=("$file")
  fi
done < "$CHANGED_FILES"

echo "::group::SiteShadow Scan"
echo "Files to scan: ${#SCAN_FILES[@]}"

if [[ ${#SCAN_FILES[@]} -eq 0 ]]; then
  echo "No scannable files changed."
  echo "findings-count=0" >> "$GITHUB_OUTPUT"
  echo "critical-count=0" >> "$GITHUB_OUTPUT"
  echo "high-count=0" >> "$GITHUB_OUTPUT"
  # Write empty SARIF
  cat > "$SARIF_OUT" << 'EMPTYSARIF'
{"version":"2.1.0","$schema":"https://json.schemastore.org/sarif-2.1.0.json","runs":[{"tool":{"driver":{"name":"SiteShadow","version":"1.0.0","informationUri":"https://siteshadow.com"}},"results":[]}]}
EMPTYSARIF
  echo "sarif-file=$SARIF_OUT" >> "$GITHUB_OUTPUT"
  echo "::endgroup::"
  exit 0
fi

# Scan each file
TOTAL_FINDINGS=0
CRITICAL_COUNT=0
HIGH_COUNT=0
MEDIUM_COUNT=0
LOW_COUNT=0
FAIL=false
ALL_SARIF_RESULTS="[]"
SUMMARY_LINES=""
FILE_COUNT=0

for file in "${SCAN_FILES[@]}"; do
  FILE_COUNT=$((FILE_COUNT + 1))
  echo "  [$FILE_COUNT/${#SCAN_FILES[@]}] $file"

  # Read file content
  CONTENT=$(cat "$file")

  # Detect language from extension
  LANG=""
  case "$file" in
    *.py)       LANG="python" ;;
    *.js|*.jsx|*.mjs) LANG="javascript" ;;
    *.ts|*.tsx) LANG="typescript" ;;
    *.java)     LANG="java" ;;
    *.cs)       LANG="csharp" ;;
    *.go)       LANG="go" ;;
    *.rb)       LANG="ruby" ;;
    *.php)      LANG="php" ;;
    *.ps1|*.psm1) LANG="powershell" ;;
  esac

  # Call SiteShadow API
  RESPONSE=$(curl -s -w "\n%{http_code}" -X POST "$API_URL" \
    -H "X-Api-Key: $SITESHADOW_API_KEY" \
    -H "Content-Type: application/json" \
    -H "User-Agent: SiteShadow-Action/1.0" \
    --data @<(jq -n \
      --arg text "$CONTENT" \
      --arg filename "$file" \
      --arg language "${LANG:-}" \
      '{text: $text, filename: $filename, language: $language}') \
    2>/dev/null) || true

  HTTP_CODE=$(echo "$RESPONSE" | tail -1)
  BODY=$(echo "$RESPONSE" | sed '$d')

  if [[ "$HTTP_CODE" != "200" ]]; then
    echo "    WARNING: API returned $HTTP_CODE for $file"
    continue
  fi

  # Extract failing results
  FINDINGS=$(echo "$BODY" | jq '[.results[] | select(.status == "fail")]')
  COUNT=$(echo "$FINDINGS" | jq 'length')

  if [[ "$COUNT" -gt 0 ]]; then
    TOTAL_FINDINGS=$((TOTAL_FINDINGS + COUNT))

    # Count by severity
    C=$(echo "$FINDINGS" | jq '[.[] | select(.severity == "critical")] | length')
    H=$(echo "$FINDINGS" | jq '[.[] | select(.severity == "high")] | length')
    M=$(echo "$FINDINGS" | jq '[.[] | select(.severity == "medium")] | length')
    L=$(echo "$FINDINGS" | jq '[.[] | select(.severity == "low")] | length')
    CRITICAL_COUNT=$((CRITICAL_COUNT + C))
    HIGH_COUNT=$((HIGH_COUNT + H))
    MEDIUM_COUNT=$((MEDIUM_COUNT + M))
    LOW_COUNT=$((LOW_COUNT + L))

    echo "    Found $COUNT findings ($C critical, $H high, $M medium, $L low)"

    # Check fail threshold
    for sev in critical high medium low; do
      SEV_COUNT=$(echo "$FINDINGS" | jq "[.[] | select(.severity == \"$sev\")] | length")
      if [[ "$SEV_COUNT" -gt 0 ]] && [[ $(severity_rank "$sev") -ge $FAIL_RANK ]]; then
        FAIL=true
      fi
    done

    # Build summary line for PR comment
    SUMMARY_LINES+="| \`$file\` | $C | $H | $M | $L |"$'\n'
  fi

  # Also get SARIF for this file
  SARIF_RESPONSE=$(curl -s -X POST "$SARIF_URL" \
    -H "X-Api-Key: $SITESHADOW_API_KEY" \
    -H "Content-Type: application/json" \
    -H "User-Agent: SiteShadow-Action/1.0" \
    --data @<(jq -n \
      --arg text "$CONTENT" \
      --arg filename "$file" \
      --arg language "${LANG:-}" \
      '{text: $text, filename: $filename, language: $language}') \
    2>/dev/null) || true

  # Extract SARIF results array and merge
  FILE_SARIF_RESULTS=$(echo "$SARIF_RESPONSE" | jq '.runs[0].results // []' 2>/dev/null) || FILE_SARIF_RESULTS="[]"
  ALL_SARIF_RESULTS=$(echo "$ALL_SARIF_RESULTS" "$FILE_SARIF_RESULTS" | jq -s '.[0] + .[1]')

  # Rate limit: 100ms between requests
  sleep 0.1
done

echo ""
echo "Total findings: $TOTAL_FINDINGS (${CRITICAL_COUNT} critical, ${HIGH_COUNT} high, ${MEDIUM_COUNT} medium, ${LOW_COUNT} low)"
echo "::endgroup::"

# Write merged SARIF file
cat > "$SARIF_OUT" << SARIFEOF
{
  "version": "2.1.0",
  "\$schema": "https://json.schemastore.org/sarif-2.1.0.json",
  "runs": [{
    "tool": {
      "driver": {
        "name": "SiteShadow",
        "version": "1.0.0",
        "informationUri": "https://siteshadow.com",
        "rules": []
      }
    },
    "results": $(echo "$ALL_SARIF_RESULTS" | jq '.')
  }]
}
SARIFEOF

# Set outputs
echo "findings-count=$TOTAL_FINDINGS" >> "$GITHUB_OUTPUT"
echo "critical-count=$CRITICAL_COUNT" >> "$GITHUB_OUTPUT"
echo "high-count=$HIGH_COUNT" >> "$GITHUB_OUTPUT"
echo "sarif-file=$SARIF_OUT" >> "$GITHUB_OUTPUT"

# Post PR comment
if [[ "${POST_COMMENT:-true}" == "true" ]] && [[ -n "${PR_NUMBER:-}" ]] && [[ "$TOTAL_FINDINGS" -gt 0 ]]; then
  COMMENT="## SiteShadow Security Scan"$'\n\n'

  if [[ "$FAIL" == "true" ]]; then
    COMMENT+="**$TOTAL_FINDINGS findings** — ${CRITICAL_COUNT} critical, ${HIGH_COUNT} high, ${MEDIUM_COUNT} medium, ${LOW_COUNT} low"$'\n\n'
  else
    COMMENT+="**$TOTAL_FINDINGS findings** (below fail threshold)"$'\n\n'
  fi

  COMMENT+="| File | Critical | High | Medium | Low |"$'\n'
  COMMENT+="|------|----------|------|--------|-----|"$'\n'
  COMMENT+="$SUMMARY_LINES"$'\n'
  COMMENT+="<sub>Scanned ${#SCAN_FILES[@]} files with [SiteShadow](https://siteshadow.com)</sub>"

  gh pr comment "$PR_NUMBER" --repo "$REPO" --body "$COMMENT" 2>/dev/null || echo "Could not post PR comment"
fi

# Post clean summary if no findings
if [[ "${POST_COMMENT:-true}" == "true" ]] && [[ -n "${PR_NUMBER:-}" ]] && [[ "$TOTAL_FINDINGS" -eq 0 ]]; then
  gh pr comment "$PR_NUMBER" --repo "$REPO" \
    --body "## SiteShadow Security Scan"$'\n\n'"No security findings in ${#SCAN_FILES[@]} scanned files."$'\n\n'"<sub>Scanned with [SiteShadow](https://siteshadow.com)</sub>" \
    2>/dev/null || true
fi

# Exit with failure if threshold exceeded
if [[ "$FAIL" == "true" ]]; then
  echo "::error::SiteShadow found findings at or above '${FAIL_ON:-critical}' severity"
  exit 1
fi
