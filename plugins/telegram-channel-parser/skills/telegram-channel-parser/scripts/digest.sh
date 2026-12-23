#!/usr/bin/env bash
# Digest: collect fresh posts from multiple channels for a time period
# Usage: bash scripts/digest.sh --channels "ch1,ch2,ch3" --period today [--limit 50]
# Or:    bash scripts/digest.sh --period yesterday  (uses TG_CHANNELS from config)

set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/common.sh"

load_config
DEFAULT_LIMIT=50
parse_common_params "$@"
require_channels

PERIOD="${PERIOD:-today}"
_after_date=$(period_to_after_date "$PERIOD")
echo "=== Telegram Digest: $PERIOD ($_after_date UTC) ==="
echo ""

_status=0
for _channel in "${CHANNEL_LIST[@]}"; do
    _cache_dir=$(cache_dir_for_channel "$_channel")
    _digest_file="$_cache_dir/digest_${PERIOD}.tsv"
    if ! fetch_channel_pages "$_channel" "$LIMIT" "" "$_after_date" > "$_digest_file"; then
        echo "Error: could not fetch @$_channel" >&2
        _status=1
        continue
    fi
    echo "--- @$_channel ---"
    if [ ! -s "$_digest_file" ]; then
        echo "(no posts for this period)"
        echo ""
        continue
    fi

    _count=$(wc -l < "$_digest_file" | tr -d ' ')
    echo "Posts: $_count"
    echo ""

    awk -F'\t' -f "$SCRIPT_DIR/text.awk" -f - "$_digest_file" <<'AWK'
    NR > 30 { exit }
    {
        text = plain_text($7)
        # Count only UTF-8 leading bytes, including on byte-oriented awk.
        chars = 0
        for (i = 1; i <= length(text); i++) {
            if (substr(text, i, 1) !~ /[\200-\277]/ && ++chars > 120) {
                text = substr(text, 1, i - 1) "..."
                break
            }
        }
        printf "  %s %s | %s views | %s\n", substr($2, 1, 10), substr($2, 12, 5), $3, text
    }
AWK
    if [ "$_count" -gt 30 ]; then
        echo "... $(( _count - 30 )) more posts, full data in: $_digest_file"
    fi
    echo ""
done

echo "=== End of digest ==="
exit "$_status"
