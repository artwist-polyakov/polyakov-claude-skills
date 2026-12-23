#!/usr/bin/env bash
# Fetch posts from a public Telegram channel
# Usage: bash scripts/fetch_posts.sh --channel <username> [--limit 50] [--before <id>] [--after-date YYYY-MM-DD] [--csv path]

set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
parse_common_params "$@"
require_channel
fetch_channel_posts

if [ -n "$CSV_OUT" ]; then
    write_csv
    echo "Exported to: $CSV_OUT" >&2
fi

echo "id	date	views	reactions	fwd_from	fwd_link	text_preview	media_url"
if [ ! -s "$_posts_file" ]; then
    echo "(no posts found)" >&2
fi
print_tsv_head "$_posts_file"
