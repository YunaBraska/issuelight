#!/bin/sh

set -eu

usage() {
    echo "Usage: $0 COVERAGE_JSON MINIMUM_LINE_PERCENT MINIMUM_REGION_PERCENT" >&2
    exit 64
}

test "$#" -eq 3 || usage

coverage_json=$1
minimum_lines=$2
minimum_regions=$3

test -f "$coverage_json" || {
    echo "Coverage JSON does not exist: $coverage_json" >&2
    exit 66
}
printf '%s\n' "$minimum_lines" | grep -Eq '^[0-9]+([.][0-9]+)?$' || usage
printf '%s\n' "$minimum_regions" | grep -Eq '^[0-9]+([.][0-9]+)?$' || usage
for minimum in "$minimum_lines" "$minimum_regions"; do
    if ! awk -v value="$minimum" 'BEGIN { exit !(value >= 0 && value <= 100) }'; then
        echo "Coverage thresholds must be between 0 and 100." >&2
        exit 65
    fi
done

line_coverage=$(
    /usr/bin/plutil -extract data.0.totals.lines.percent raw -o - "$coverage_json"
)
region_coverage=$(
    /usr/bin/plutil -extract data.0.totals.regions.percent raw -o - "$coverage_json"
)

awk -v lines="$line_coverage" -v regions="$region_coverage" \
    -v line_goal="$minimum_lines" -v region_goal="$minimum_regions" '
function report(name, actual, goal) {
    if (actual !~ /^[0-9]+([.][0-9]+)?$/ || actual + 0 > 100) {
        print "Invalid " name " coverage"
        exit 1
    }
    if (actual + 0 < goal + 0) printf "::warning title=Coverage::"
    printf "%s: %s%% (target %s%%)\n", name, actual, goal
}
BEGIN {
    report("Lines", lines, line_goal)
    report("Regions", regions, region_goal)
}'
