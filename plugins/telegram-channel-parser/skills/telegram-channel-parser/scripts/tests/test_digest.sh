#!/usr/bin/env bash
set -e

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$TEST_DIR/helpers.sh"

today=$(date -u +%Y-%m-%d)
yesterday=$(date -u -d yesterday +%Y-%m-%d 2>/dev/null || date -u -v-1d +%Y-%m-%d)
json="$TMP_DIR/digest.json"
result="$TMP_DIR/result"

# Сортировка между каналами, лимит на канал, кавычки и обратная косая черта.
page alpha 100
printf '%s\n' '<div class="tgme_channel_info_header_title"><span dir="auto">Канал "А" \ Б</span></div>' >> "$TG_TEST_FIXTURES/alpha"
post alpha 10 "${today}T10:00:00+00:00" 9 старый
post alpha 11 "${today}T11:00:00+00:00" 12 '<b>"C:\тест"</b>'
page beta 200
post beta 20 "${today}T12:00:00+00:00" 15 новый

path=$(bash "$TMP_DIR/scripts/digest_json.sh" --channels alpha,beta --limit 1 --csv "$json")
[ "$path" = "$json" ] || fail "в stdout ожидался путь к JSON"
{
    printf '%s' '{"posts":[{"id":"20","channel":"beta","date":"'"$today"'T12:00:00+00:00","views":"15","reactions":"","text":"новый"},'
    printf '%s' '{"id":"11","channel":"alpha","date":"'"$today"'T11:00:00+00:00","views":"12","reactions":"","text":"<b>\"C:\\тест\"</b>"}],'
    printf '%s\n' '"channels":{"alpha":{"title":"Канал \"А\" \\ Б","subscribers":"100"},"beta":{"title":"","subscribers":"200"}}}'
} > "$result"
diff -u "$result" "$json" || fail "повреждён JSON или нарушен порядок постов"

# Вчерашние посты начинаются на второй странице. Не включаем сегодняшние.
page alpha 100 12
post alpha 12 "${today}T01:00:00+00:00" 7 сегодня
page 'alpha?before=12' 100
post 'alpha?before=12' 11 "${yesterday}T23:59:58+00:00" 6 '<b>вчера</b>&nbsp;вечером'
bash "$TMP_DIR/scripts/digest.sh" --channels alpha --period yesterday --limit 1 > "$result"
grep -Fq "$yesterday 23:59 | 6 views | вчера вечером" "$result" || fail "потерян вчерашний пост"
page alpha 100
post alpha 12 "${today}T01:00:00+00:00" 7 сегодня
bash "$TMP_DIR/scripts/digest.sh" --channels alpha --period yesterday > "$result"
[ ! -s "$TMP_DIR/cache/channels/alpha/digest_yesterday.tsv" ] || fail "после пустой выборки остался старый TSV"

# Обрыв связи с одним каналом не скрывает ошибку и не теряет остальные посты.
for command in digest digest_json; do
    if bash "$TMP_DIR/scripts/$command.sh" --channels missing,beta --csv "$json" > "$result" 2> "$TMP_DIR/log"; then
        fail "$command скрыл ошибку загрузки"
    fi
    grep -Fq '@missing' "$TMP_DIR/log" || fail "$command не указал недоступный канал"
    if [ "$command" = digest_json ]; then cp "$json" "$result"; fi
    grep -Fq 'новый' "$result" || fail "$command потерял пост доступного канала"
done

# Текстовый дайджест ограничивает превью, сохраняя полный файл и границы UTF-8.
prefix=$(awk 'BEGIN { for (i=1; i<=119; i++) printf "Я" }')
page alpha 100
for ((i=1; i<=31; i++)); do post alpha "$i" "${today}T12:00:00+00:00" 10 "${prefix}🔥хвост"; done
LC_ALL=C bash "$TMP_DIR/scripts/digest.sh" --channels alpha > "$result"
[ "$(grep -Fc "${prefix}🔥..." "$result")" = 30 ] || fail "неверная длина или количество превью"
[ "$(grep -Fc '🔥хвост' "$TMP_DIR/cache/channels/alpha/digest_today.tsv")" = 31 ] || fail "обрезан TSV"
