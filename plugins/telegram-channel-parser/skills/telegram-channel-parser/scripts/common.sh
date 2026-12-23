#!/usr/bin/env bash
# Common functions for Telegram Channel Parser skill

set -e

# Telegram uses a decimal point. Byte-wise character classes also keep mawk
# from treating individual UTF-8 bytes as control characters.
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$SCRIPT_DIR/../config/.env"
CACHE_DIR="$SCRIPT_DIR/../cache"

TG_BASE_URL="https://t.me/s"
TG_REQUEST_DELAY="1.5"

load_config() {
    if [ -f "$CONFIG_FILE" ]; then
        if [ -f "$SCRIPT_DIR/sanitize_env.sh" ]; then
            bash "$SCRIPT_DIR/sanitize_env.sh" "$CONFIG_FILE"
        fi
        . "$CONFIG_FILE"
    fi
}

normalize_channel() {
    local input
    input=$(printf '%s' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
    input="${input#@}"
    input="${input#https://}"
    input="${input#http://}"
    input="${input#t.me/s/}"
    input="${input#t.me/}"
    input="${input%%[?#]*}"
    input="${input%/}"
    if ! [[ "$input" =~ ^[a-zA-Z0-9_]+$ ]]; then
        echo "Error: invalid Telegram channel '$1'." >&2
        return 1
    fi
    printf '%s\n' "$input"
}

cache_dir_for_channel() {
    local dir="$CACHE_DIR/channels/$1"
    mkdir -p "$dir/raw" || return 1
    printf '%s\n' "$dir"
}

tg_fetch() {
    sleep "$TG_REQUEST_DELAY"
    curl -fsSL --connect-timeout 10 --max-time 30 --retry 1 --retry-all-errors --retry-delay 2 \
        -H "Accept-Language: ru-RU,ru;q=0.9,en;q=0.5" \
        -H "Accept: text/html" \
        -A "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" \
        -o "$2" "$1"
}

fetch_preview() {
    if ! tg_fetch "$1" "$2" || ! grep -Eq 'tgme_channel_history|tgme_header_counter|data-post="' "$2"; then
        echo "Error: could not load Telegram channel preview at $1" >&2
        return 1
    fi
}

parse_posts_from_html() {
    local html_file="$1" out_file="$2"
    awk -f "$SCRIPT_DIR/count.awk" -f "$SCRIPT_DIR/text.awk" \
        -f "$SCRIPT_DIR/parse_tg_posts.awk" "$html_file" > "$out_file" || return 1
    sort -k1,1nr -o "$out_file" "$out_file"
}

parse_channel_info_from_html() {
    awk -v mode="$2" -f "$SCRIPT_DIR/text.awk" -f "$SCRIPT_DIR/json.awk" -f - "$1" <<'AWK'
function plain(s) {
    s = plain_text(s)
    gsub(/[[:space:]]+/, " ", s)
    sub(/^ /, "", s); sub(/ $/, "", s)
    return s
}
/tgme_channel_info_header_title"/ { title = plain($0) }
/tgme_channel_info_description"/  { desc = plain($0) }
/tgme_header_counter"/ {
    subs = plain($0)
    sub(/[[:space:]]*subscribers?.*/, "", subs)
}
/class="counter_value"/ && /subscribers?/ && subs == "" {
    sub(/^[^>]*>/, "")
    sub(/<\/span>.*/, "")
    subs = plain($0)
}
END {
    if (mode == "subscribers") { print subs; exit }
    if (mode == "text") {
        printf "title: %s\ndescription: %s\nsubscribers: %s\n", title, desc, subs
        exit
    }
    printf "{\"title\":\"%s\",", json_escape(title)
    if (mode != "digest") printf "\"description\":\"%s\",", json_escape(desc)
    printf "\"subscribers\":\"%s\"}\n", json_escape(subs)
}
AWK
}

fetch_channel_pages() {
    local channel="$1" limit="${2:-20}" before="$3" after_date="$4"
    local cache_dir merged url page_file page_tsv next_before oldest
    cache_dir=$(cache_dir_for_channel "$channel") || return 1
    merged="$cache_dir/posts_merged.tsv"
    : > "$merged" || return 1

    while :; do
        url="$TG_BASE_URL/$channel${before:+?before=$before}"
        page_file="$cache_dir/raw/page_${before:-latest}.html"
        page_tsv="$cache_dir/raw/page_${before:-latest}.tsv"
        fetch_preview "$url" "$page_file" || return 1
        parse_posts_from_html "$page_file" "$page_tsv" || return 1

        # Telegram timestamps are UTC. For yesterday skip newer pages, but keep paging.
        awk -F'\t' -v before="$before" -v since="$after_date" -v period="$PERIOD" '
            before && $1 >= before { next }
            since && substr($2, 1, 10) < since { next }
            period == "yesterday" && since && substr($2, 1, 10) != since { next }
            !seen[$1]++
        ' "$page_tsv" >> "$merged" || return 1

        [ "$(wc -l < "$merged")" -lt "$limit" ] || break
        if [ -n "$after_date" ]; then
            oldest=$(tail -1 "$page_tsv" | cut -f2)
            [[ -z "$oldest" || "$oldest" < "$after_date" ]] && break
        fi
        # The oldest page has no link to older messages.
        next_before=$(sed -n 's/.*data-before="\([0-9][0-9]*\)".*/\1/p' "$page_file" | head -1)
        [ -n "$next_before" ] || break
        if [ -n "$before" ] && [ "$next_before" -ge "$before" ]; then
            echo "Error: Telegram returned a repeated page at $url" >&2
            return 1
        fi
        before="$next_before"
    done
    head -n "$limit" "$merged"
}

# Each command uses the current request, never a previous run with different filters.
fetch_channel_posts() {
    _cache_dir=$(cache_dir_for_channel "$CHANNEL")
    _posts_file="$_cache_dir/posts.tsv"
    fetch_channel_pages "$CHANNEL" "$LIMIT" "$BEFORE" "$AFTER_DATE" > "$_posts_file"
}

print_tsv_head() {
    local file="$1"
    local n="${2:-30}"
    if [ -f "$file" ]; then
        head -n "$n" "$file"
        local total
        total=$(wc -l < "$file" | tr -d ' ')
        if [ "$total" -gt "$n" ]; then
            local remaining=$(( total - n ))
            echo "... ${remaining} more rows, full data in: $file"
        fi
    fi
}

parse_common_params() {
    CHANNEL="" CHANNELS="" LIMIT="${DEFAULT_LIMIT:-20}" BEFORE="" AFTER_DATE=""
    QUERY="" SORT_BY="views" CSV_OUT="" PERIOD=""

    while [ $# -gt 0 ]; do
        local key="${1%%=*}" value
        if [[ "$1" == *=* ]]; then
            value="${1#*=}"
        else
            if [ $# -lt 2 ] || [[ "$2" == --* ]]; then
                echo "Error: $key requires a value." >&2
                return 1
            fi
            value="$2"
            shift
        fi
        shift
        case "$key" in
            --channel)    CHANNEL="$value" ;;
            --channels)   CHANNELS="$value" ;;
            --limit)      LIMIT="$value" ;;
            --before)     BEFORE="$value" ;;
            --after-date) AFTER_DATE="$value" ;;
            --query)      QUERY="$value" ;;
            --sort)       SORT_BY="$value" ;;
            --csv)        CSV_OUT="$value" ;;
            --period)     PERIOD="$value" ;;
            *) echo "Error: unknown option '$key'." >&2; return 1 ;;
        esac
    done

    if ! [[ "$LIMIT" =~ ^[1-9][0-9]*$ ]]; then
        echo "Error: --limit must be a positive integer." >&2
        return 1
    fi
    if [ -n "$BEFORE" ] && ! [[ "$BEFORE" =~ ^[1-9][0-9]*$ ]]; then
        echo "Error: --before must be a positive integer." >&2
        return 1
    fi
    if [ -n "$AFTER_DATE" ]; then
        local day
        day=$(date -u -d "$AFTER_DATE" +%F 2>/dev/null || date -u -j -f %Y-%m-%d "$AFTER_DATE" +%F 2>/dev/null) || day=""
        if [ "$day" != "$AFTER_DATE" ]; then
            echo "Error: --after-date must be a valid date (YYYY-MM-DD)." >&2
            return 1
        fi
    fi
}

require_channel() {
    if [ -z "$CHANNEL" ]; then
        echo "Error: --channel <username> is required." >&2
        exit 1
    fi
    CHANNEL=$(normalize_channel "$CHANNEL")
}

require_channels() {
    local category var ch seen="," names
    if [ -z "$CHANNELS" ]; then
        category=$(printf '%s' "${TG_DEFAULT_CATEGORY:-ai}" | tr '[:lower:]' '[:upper:]')
        var="TG_CHANNELS_$category"
        CHANNELS="${!var:-$TG_CHANNELS}"
    fi
    CHANNEL_LIST=()
    IFS=, read -r -a names <<< "${CHANNELS//$'\n'/ }"
    for ch in "${names[@]}"; do
        ch=$(normalize_channel "$ch")
        [[ "$seen" == *",$ch,"* ]] && continue
        seen="$seen$ch,"
        CHANNEL_LIST+=("$ch")
    done
    if [ "${#CHANNEL_LIST[@]}" -eq 0 ]; then
        echo "Error: --channels required. Copy config/.env.example to config/.env or pass --channels \"ch1,ch2\"." >&2
        return 1
    fi
}

period_to_after_date() {
    local days
    case "$1" in
        today)     days=0 ;;
        yesterday) days=1 ;;
        week)      days=6 ;;
        *)
            if ! [[ "$1" =~ ^[1-9][0-9]*$ ]]; then
                echo "Error: invalid --period '$1'. Use today, yesterday, week or a positive number of days." >&2
                return 1
            fi
            days=$(( $1 - 1 ))
            ;;
    esac
    date -u -d "$days days ago" +%F 2>/dev/null || date -u -v-"${days}d" +%F
}

summarize_posts() {
    awk -F'\t' -v mode="$2" -f "$SCRIPT_DIR/count.awk" -f - "$1" <<'AWK'
{ views += parse_count($3); reactions += $4 }
END {
    if (!NR) {
        if (mode == "compare") print "? ? 0"
        exit
    }
    v = int(views / NR)
    r = int(reactions / NR)
    if (mode == "compare") {
        printf "%d %d %d\n", v, r, NR
    } else {
        print "\n--- Engagement summary ---"
        printf "Posts: %d | Avg views: %d | Avg reactions: %d", NR, v, r
        if (views > 0) printf " | Reaction rate: %.1f%%", 100 * reactions / views
        print ""
    }
}
AWK
}

write_csv() {
    awk -F '\t' -v channel="${1:-}" '
    BEGIN {
        OFS = ","
        print "id,date,views,reactions,fwd_from,fwd_link,text_preview,media_url" (channel != "" ? ",url" : "")
    }
    {
        for (i = 1; i <= NF; i++) {
            if (i == 7 || $i ~ /[",]/) {
                gsub(/"/, "\"\"", $i)
                $i = "\"" $i "\""
            }
        }
        if (channel != "") $9 = "https://t.me/" channel "/" $1
        print
    }' "$_posts_file" > "$CSV_OUT"
}
