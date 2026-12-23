#!/usr/bin/env bash
# Search posts by text query
# Usage: bash scripts/search_posts.sh --channel <username> --query "text" [--limit 50]

set -eo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
parse_common_params "$@"
require_channel

if [ -z "$QUERY" ]; then
    echo "Error: --query \"text\" is required." >&2
    exit 1
fi

fetch_channel_posts
_matches="$_cache_dir/search.tsv"

# Ищем по видимому тексту. По номерам совпавших строк возвращаем исходные посты.
awk -F '\t' -f "$SCRIPT_DIR/text.awk" -f - "$_posts_file" <<'AWK' |
{ print plain_text($7) }
AWK
    { LC_ALL=C.UTF-8 grep -inF -- "$QUERY" || [ "$?" = 1 ]; } |
    awk -F: 'FILENAME == "-" { hits[$1] = 1; next } FNR in hits' - "$_posts_file" > "$_matches"

echo "id	date	views	reactions	fwd_from	fwd_link	text	media_url"
if [ ! -s "$_matches" ]; then
    echo "(no posts matching '$QUERY')" >&2
    exit 0
fi

print_tsv_head "$_matches"
_count=$(wc -l < "$_matches" | tr -d ' ')
echo "Found $_count posts matching '$QUERY' in @$CHANNEL" >&2
