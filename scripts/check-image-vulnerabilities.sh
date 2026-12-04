#!/usr/bin/env bash
set -euo pipefail

report=${1:?Usage: check-image-vulnerabilities.sh GRYPE_JSON}
policy=.github/container-vulnerability-exceptions.json
today=$(date -u +%F)

jq -e 'type == "array" and all(.[];
  (.id | test("^(CVE|GHSA|ALPINE)-")) and
  (.package | type == "string" and length > 0) and
  (.rationale | type == "string" and length > 0) and
  (.expires | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")))' "$policy" >/dev/null

jq -e --arg today "$today" --slurpfile policy "$policy" '
  .matches as $matches |
  if ($matches | type) != "array" then error("Missing Grype matches") else
    [$matches[] as $match |
      $match.vulnerability as $vulnerability |
      select($vulnerability.severity == "Critical" or
        ($vulnerability.severity == "High" and $vulnerability.fix.state == "fixed")) |
      select(any($policy[0][]; .id == $vulnerability.id and
        .package == $match.artifact.name and .expires >= $today) | not) |
      {id: $vulnerability.id, package: $match.artifact.name, severity: $vulnerability.severity}]
    | if length == 0 then true else error("Blocked findings: " + tostring) end
  end' "$report"
