#!/usr/bin/env bash
# Digest as JSON — ready to inject into React artifact
# Usage: bash scripts/digest_json.sh --period today [--channels "ch1,ch2"] [--limit 50] [--csv path]
# Output: writes JSON file, prints path to stdout
# JSON shape: { "posts": [...], "channels": {...} }

set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
DEFAULT_LIMIT=50
parse_common_params "$@"
require_channels

PERIOD="${PERIOD:-today}"
_after_date=$(period_to_after_date "$PERIOD")
_outfile="${CSV_OUT:-$CACHE_DIR/digest_${PERIOD}.json}"
_tmp=$(mktemp -d "${TMPDIR:-/tmp}/tg_digest.XXXXXXXX")
trap 'rm -rf "$_tmp"' EXIT
: > "$_tmp/posts"
: > "$_tmp/channels"

_status=0
for _channel in "${CHANNEL_LIST[@]}"; do
    if ! fetch_channel_pages "$_channel" "$LIMIT" "" "$_after_date" > "$_tmp/page.tsv"; then
        echo "Error: could not fetch @$_channel" >&2
        _status=1
        continue
    fi

    _html_file="$(cache_dir_for_channel "$_channel")/raw/page_latest.html"
    _info=$(parse_channel_info_from_html "$_html_file" digest)
    printf '"%s":%s\n' "$_channel" "$_info" >> "$_tmp/channels"

    # Prefix each JSON object with the UTC timestamp for sorting across channels.
    awk -F'\t' -v ch="$_channel" -f "$SCRIPT_DIR/json.awk" -f - "$_tmp/page.tsv" >> "$_tmp/posts" <<'AWK'
    {
        for (i = 1; i <= NF; i++) $i = json_escape($i)
        printf "%s\t{\"id\":\"%s\",\"channel\":\"%s\",\"date\":\"%s\",\"views\":\"%s\",\"reactions\":\"%s\"", $2, $1, ch, $2, $3, $4
        if ($5 != "") printf ",\"fwd_from\":\"%s\"", $5
        if ($6 != "") printf ",\"fwd_link\":\"%s\"", $6
        if ($8 != "") printf ",\"mediaUrl\":\"%s\"", $8
        printf ",\"text\":\"%s\"}\n", $7
    }
AWK
done

sort -s -k1,1r -o "$_tmp/posts" "$_tmp/posts"
join_json() {
    awk -F'\t' 'NR>1 {printf ","} {printf "%s", $NF}' "$1"
}

{
    printf '{"posts":['
    join_json "$_tmp/posts"
    printf '],"channels":{'
    join_json "$_tmp/channels"
    printf '}}\n'
} > "$_outfile"

_size=$(wc -c < "$_outfile" | tr -d ' ')
_count=$(wc -l < "$_tmp/posts" | tr -d ' ')
echo "Digest: $_count posts, ${_size} bytes → $_outfile" >&2
printf '%s\n' "$_outfile"
exit "$_status"
