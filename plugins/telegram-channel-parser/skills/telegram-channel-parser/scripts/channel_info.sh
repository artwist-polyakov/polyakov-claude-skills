#!/usr/bin/env bash
# Usage: bash scripts/channel_info.sh --channel <username>

set -eo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
parse_common_params "$@"
require_channel

_cache_dir=$(cache_dir_for_channel "$CHANNEL")
_html_file="$_cache_dir/raw/page_latest.html"
fetch_preview "$TG_BASE_URL/$CHANNEL" "$_html_file"
parse_channel_info_from_html "$_html_file" > "$_cache_dir/info.json"

echo "Channel: @$CHANNEL"
parse_channel_info_from_html "$_html_file" text
