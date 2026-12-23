#!/usr/bin/env bash
# Usage: bash scripts/posting_schedule.sh --channel <username> [--limit 100]

set -eo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
parse_common_params "$@"
require_channel

fetch_channel_posts
echo "=== Posting schedule for @$CHANNEL ==="
awk -F'\t' '
function bar(label, count,    i) {
    printf "%s  %3d  ", label, count
    for (i = 0; i < count; i++) printf "█"
    print ""
}
BEGIN {
    split("Mon Tue Wed Thu Fri Sat Sun", names, " ")
    # Gregorian weekday (Sakamoto), Sunday = 0.
    split("0 3 2 5 0 3 5 1 4 6 2 4", offset, " ")
}
$2 ~ /^[0-9]+-[0-9]+-[0-9]+T[0-9][0-9]:/ {
    date = substr($2, 1, 10)
    hour = substr($2, 12, 2) + 0
    split(date, parts, "-")
    m = parts[2] + 0
    y = parts[1] - (m < 3)
    day = (y + int(y/4) - int(y/100) + int(y/400) + offset[m] + parts[3]) % 7
    weekdays[day]++
    hours[hour]++
    if (!(date in dates)) active++
    dates[date]++
    if (!total || date < first) first = date
    if (!total || date > last) last = date
    total++
}
END {
    print "\n--- Posts by hour (UTC) ---"
    for (h = 0; h < 24; h++) bar(sprintf("%02d:00", h), hours[h])
    printf "\nTotal posts analyzed: %d\n", total
    print "\n--- Posts by day of week ---"
    for (d = 1; d <= 7; d++) bar(names[d], weekdays[d % 7])
    if (active) {
        print "\n--- Posting frequency ---"
        printf "Period: %s to %s\n", first, last
        printf "Posts: %d over %d unique days\n", total, active
        printf "Avg: %.1f posts/day (on active days)\n", total / active
    }
}
' "$_posts_file"
