#!/usr/bin/env bash
# Export channel posts to CSV
# Usage: bash scripts/export_csv.sh --channel <username> [--limit 100] --csv path/to/output.csv

set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
parse_common_params "$@"
require_channel
fetch_channel_posts

CSV_OUT="${CSV_OUT:-$_cache_dir/${CHANNEL}_export.csv}"
write_csv "$CHANNEL"

_count=$(wc -l < "$_posts_file" | tr -d ' ')
echo "Exported $_count posts to: $CSV_OUT"
