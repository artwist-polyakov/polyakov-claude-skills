#!/usr/bin/env bash
# Usage: bash scripts/top_posts.sh --channel <username> [--limit 50] [--sort views|reactions]

set -eo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
parse_common_params "$@"
require_channel

case "$SORT_BY" in
    views|view)               _sort_col=3 ;;
    reactions|reaction|react) _sort_col=4 ;;
    *)
        echo "Error: unsupported --sort '$SORT_BY'. Use views or reactions." >&2
        exit 1
        ;;
esac

fetch_channel_posts
echo "=== Top posts by $SORT_BY for @$CHANNEL ==="
echo "rank	id	date	views	reactions	fwd_from	fwd_link	text	media_url"

# Preserve the original TSV row and use the newest ID to break ties.
awk -F'\t' -v col="$_sort_col" -f "$SCRIPT_DIR/count.awk" -f - "$_posts_file" <<'AWK' |
{ printf "%.0f\t%s\n", parse_count($col), $0 }
AWK
    sort -t $'\t' -k1,1nr -k2,2nr |
    awk '{ sub(/^[^\t]*\t/, ""); print NR "\t" $0 }' > "$_cache_dir/top.tsv"

print_tsv_head "$_cache_dir/top.tsv"
summarize_posts "$_posts_file" top >&2
