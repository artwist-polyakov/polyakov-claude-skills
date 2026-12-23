#!/usr/bin/env bash
set -e

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$TEST_DIR/helpers.sh"

run_sample() {
    local command="$1"
    shift
    LC_ALL=C bash "$TMP_DIR/scripts/$command.sh" --channel sample "$@" > "$TMP_DIR/result" 2> "$TMP_DIR/log" || {
        cat "$TMP_DIR/log" >&2
        fail "$command: $*"
    }
}

page sample 100
post sample 11 2025-01-01T00:00:00+00:00 200 '<a href="https://example.com/hidden">КРЕПКАЯ</a> тема в <b>команде</b>, "Штирлиц"'
cat >> "$TG_TEST_FIXTURES/sample" <<'HTML'
<div data-post="sample/12">
<time datetime="2025-01-02T00:00:00+00:00"></time>
<span class="tgme_widget_message_views">400</span>
<a class="tgme_widget_message_forwarded_from_name" href="https://t.me/kino/92"><span dir="auto">Кино, "Первое"</span></a>
<a class="tgme_widget_message_photo_wrap" style="background-image:url('https://example.com/photo,2.jpg')"></a>
<div class="tgme_widget_message_text">-test [12]</div>
</div>
HTML

# Поля с запятыми и кавычками должны сохраняться в обоих форматах CSV.
header='id,date,views,reactions,fwd_from,fwd_link,text_preview,media_url'
new='12,2025-01-02T00:00:00+00:00,400,,"Кино, ""Первое""",https://t.me/kino/92,"-test [12]","https://example.com/photo,2.jpg"'
old='11,2025-01-01T00:00:00+00:00,200,,,,"<a href=""https://example.com/hidden"">КРЕПКАЯ</a> тема в <b>команде</b>, ""Штирлиц""",'
csv="$TMP_DIR/export.csv"

run_sample fetch_posts --limit 2 --csv "$csv"
printf '%s\n' "$header" "$new" "$old" | diff -u - "$csv" || fail "повреждён CSV из fetch_posts"

# Предыдущая выборка из двух постов не должна подменять новый запрос.
run_sample export_csv --limit 1 --csv "$csv"
printf '%s\n' "$header,url" "$new,https://t.me/sample/12" | diff -u - "$csv" || fail "неверный CSV из export_csv"

expect_search() {
    local ids
    run_sample search_posts --limit 2 --query "$1"
    ids=$(awk -F '\t' 'NR > 1 { print $1 }' "$TMP_DIR/result")
    [ "$ids" = "$2" ] || fail "поиск «$1» вернул [$ids], ожидалось [$2]"
}

expect_search 'крепкая тема' 11
expect_search 'в команде' 11
expect_search '[' 12
expect_search '-test' 12
expect_search 'hidden' ''
expect_search 'Кино' ''
expect_search '2025-01-02' ''

post sample 13 2025-01-03T00:00:00+00:00 100 'AT&amp;T<br/>&lt;код&gt;&nbsp;&#036;7&#33;'
expect_search 'AT&T <код> $7!' 13

# При пустой выборке предыдущий CSV заменяется файлом с одним заголовком.
run_sample fetch_posts --after-date 2026-01-01 --csv "$csv"
printf '%s\n' "$header" | diff -u - "$csv" || fail "после пустой выборки остались старые посты"
