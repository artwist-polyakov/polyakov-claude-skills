#!/usr/bin/env bash
# Usage: bash scripts/compare_channels.sh --channels "ch1,ch2,ch3" [--limit 30]

set -eo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
parse_common_params "$@"
require_channels

echo "=== Channel Comparison ==="
echo ""
_format="%-25s %12s %10s %12s %8s\n"
printf "$_format" "Channel" "Subscribers" "Avg Views" "Avg Reactions" "Posts"
printf "$_format" "-------" "-----------" "---------" "-------------" "-----"

_status=0
for _channel in "${CHANNEL_LIST[@]}"; do
    _cache_dir=$(cache_dir_for_channel "$_channel")
    _posts_file="$_cache_dir/posts.tsv"
    if ! fetch_channel_pages "$_channel" "$LIMIT" "" "" > "$_posts_file"; then
        printf "$_format" "@$_channel" "?" "?" "?" "0"
        _status=1
        continue
    fi
    _subs=$(parse_channel_info_from_html "$_cache_dir/raw/page_latest.html" subscribers)
    _metrics=$(summarize_posts "$_posts_file" compare)
    read -r _avg_v _avg_r _post_count <<< "$_metrics"
    printf "$_format" "@$_channel" "${_subs:-?}" "$_avg_v" "$_avg_r" "$_post_count"
done

echo ""
echo "(based on last $LIMIT posts per channel)"
exit "$_status"
