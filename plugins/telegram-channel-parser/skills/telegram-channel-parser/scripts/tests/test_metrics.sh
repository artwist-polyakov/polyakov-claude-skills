#!/usr/bin/env bash
set -e

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$TEST_DIR/helpers.sh"

page news 1500
post news 7 2024-02-29T23:40:00+00:00 1.23K 'четверг'
echo '<span class="tgme_reaction"><tg-emoji></tg-emoji>2.5K</span>' >> "$TG_TEST_FIXTURES/news"
post news 10 2024-03-03T00:00:00+00:00 1.2M 'воскресенье'
echo '<span class="tgme_reaction"><i>🔥</i>12</span>' >> "$TG_TEST_FIXTURES/news"

result="$TMP_DIR/result"
run() {
    local command="$1"
    shift
    bash "$TMP_DIR/scripts/$command.sh" "$@" > "$result" 2> "$TMP_DIR/log" || {
        cat "$TMP_DIR/log" >&2
        fail "$command: $*"
    }
}

# Одна выборка, разные лидеры и одинаковые средние значения.
run top_posts --channel news
[ "$(sed -n '3p' "$result" | cut -f2)" = 10 ] || fail "ошибка топа по просмотрам"
run top_posts --channel news --sort reactions
[ "$(sed -n '3p' "$result" | cut -f2)" = 7 ] || fail "ошибка топа по реакциям"
grep -Fq 'Avg views: 600615 | Avg reactions: 1256' "$TMP_DIR/log" || fail "неверная сводка"
run compare_channels --channels news
awk '$1=="@news" && $2==1500 && $3==600615 && $4==1256 && $5==2 { ok=1 } END { exit !ok }' "$result" \
    || fail "средние не совпадают со сводкой топа"

run posting_schedule --channel news
for label in Thu Sun 00:00 23:00; do
    grep -Eq "^$label +1 " "$result" || fail "потеряно время публикации $label"
done
run posting_schedule --channel news --limit 1
grep -Fq 'Avg: 1.0 posts/day' "$result" || fail "не рассчитана частота за один день"

# Неподходящий ответ сервера не означает, что у канала нет постов.
echo '<html>Open Telegram</html>' > "$TG_TEST_FIXTURES/news"
if bash "$TMP_DIR/scripts/top_posts.sh" --channel news > "$result" 2> "$TMP_DIR/log"; then
    fail "топ скрыл отсутствие веб-превью"
fi
[ ! -s "$result" ] && grep -Fq '/news' "$TMP_DIR/log" || fail "после ошибки показан старый топ"
