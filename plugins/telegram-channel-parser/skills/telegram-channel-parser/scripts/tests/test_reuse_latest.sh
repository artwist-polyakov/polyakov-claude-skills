#!/usr/bin/env bash

set -e

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$TEST_DIR/helpers.sh"

run_command() {
    : > "$TG_TEST_REQUESTS"
    local status=0
    bash "$TMP_DIR/scripts/$command.sh" --channels "$1" --limit "${2:-1}" \
        --period today --csv "$TMP_DIR/digest.json" > "$TMP_DIR/result" 2> "$TMP_DIR/stderr" || status=$?
    [ "$status" = "${3:-0}" ] || {
        cat "$TMP_DIR/stderr" >&2
        fail "$command завершился с кодом $status"
    }
    if [ "$command" = digest_json ]; then
        cp "$TMP_DIR/digest.json" "$TMP_DIR/result"
    fi
}

expect_requests() {
    printf '%s\n' "$@" > "$TMP_DIR/expected_requests"
    diff -u "$TMP_DIR/expected_requests" "$TG_TEST_REQUESTS" || fail "$command: лишние или пропущенные запросы"
}

expect_subscribers() {
    local pattern
    if [ "$command" = digest_json ]; then
        pattern="\"$1\":\{[^}]*\"subscribers\":\"$2\""
    else
        pattern="^@$1[[:space:]]+$2[[:space:]]"
    fi
    grep -Eq "$pattern" "$TMP_DIR/result" || fail "$command: неверное число подписчиков @$1"
}

today="$(date -u +%Y-%m-%d)T12:00:00+00:00"
old="2000-01-01T12:00:00+00:00"

expect_fetch_ids() {
    local expected="$1" ids
    shift
    : > "$TG_TEST_REQUESTS"
    bash "$TMP_DIR/scripts/fetch_posts.sh" --channel history "$@" > "$TMP_DIR/result"
    ids=$(awk -F '\t' 'NR > 1 { print $1 }' "$TMP_DIR/result" | paste -sd ' ' -)
    [ "$ids" = "$expected" ] || fail "ожидались ID [$expected], получены [$ids]"
}

# В веб-превью каждая страница идёт от старых постов к новым, ID бывают с пропусками.
command=fetch_posts
page history 100 98
for id in 98 103 106; do post history "$id" "$today" 100 text; done
post 'history?before=98' 89 "$old" 100 text
post 'history?before=98' 93 "$old" 100 text
post 'history?before=98' 96 "$today" 100 text

expect_fetch_ids '106 103' --limit 2
expect_requests history
expect_fetch_ids '106 103 98 96 93' --limit 5
expect_requests history 'history?before=98'
expect_fetch_ids '106 103 98 96' --limit 9 --after-date "${today%%T*}"
expect_requests history 'history?before=98'
expect_fetch_ids '96 93 89' --limit 20 --before 98
expect_requests 'history?before=98'

# Повтор страницы вместо конца истории не должен выдавать дубли за успех.
page 'history?before=98' 100 98
post 'history?before=98' 98 "$today" 100 duplicate
if bash "$TMP_DIR/scripts/fetch_posts.sh" --channel history --limit 10 > "$TMP_DIR/result" 2> "$TMP_DIR/stderr"; then
    fail "повтор страницы принят за корректную историю"
fi
grep -Fq 'repeated page' "$TMP_DIR/stderr" || fail "нет ошибки о повторе страницы"
[ ! -s "$TMP_DIR/result" ] || fail "выведена неполная история после ошибки"

# Проверяем с готовым кешем и без него, до первого запроса.
expect_invalid_sort() {
    local channel="$1"
    shift
    if bash "$TMP_DIR/scripts/top_posts.sh" --channel "$channel" "$@" \
        > "$TMP_DIR/result" 2> "$TMP_DIR/stderr"; then
        fail "принята неверная сортировка $*"
    fi
    [ ! -s "$TMP_DIR/result" ] || fail "выведен топ для $*"
    grep -Fq -- '--sort' "$TMP_DIR/stderr" || fail "нет ошибки о сортировке $*"
}
: > "$TG_TEST_REQUESTS"
expect_invalid_sort history --sort shares
expect_invalid_sort history --sort forwards
expect_invalid_sort unseen --sort=shares
expect_invalid_sort unseen --sort typo
expect_invalid_sort unseen --sort
[ ! -s "$TG_TEST_REQUESTS" ] || fail "запрос при неверной сортировке"

for command in digest_json compare_channels; do
    # Два канала, достаточно первой страницы: по одному запросу на каждый.
    for channel in alpha beta; do
        page "$channel" 100
        post "$channel" 29 "$old" 100 old
        post "$channel" 30 "$today" 300 first
    done
    run_command $'alpha, @Alpha,\n https://t.me/s/beta/?before=2'
    expect_requests alpha beta
    expect_subscribers alpha 100
    expect_subscribers beta 100

    # Следующий запуск получает обновлённые сведения и посты.
    page alpha 101
    post alpha 29 "$old" 100 old
    post alpha 30 "$today" 321 refreshed
    run_command alpha
    expect_requests alpha
    expect_subscribers alpha 101
    if [ "$command" = digest_json ]; then
        grep -Fq '"text":"refreshed"' "$TMP_DIR/result" || fail "дайджест использовал прежние посты"
    else
        grep -Eq '^@alpha[[:space:]]+101[[:space:]]+321[[:space:]]+0[[:space:]]+1$' "$TMP_DIR/result" || fail "сравнение использовало прежние посты"
    fi

    # Для двух постов нужна вторая страница; сведения берутся с первой.
    page alpha 102 30
    post alpha 30 "$today" 300 latest
    page 'alpha?before=30' 999
    post 'alpha?before=30' 19 "$old" 50 old
    post 'alpha?before=30' 20 "$today" 100 previous
    run_command alpha 2
    expect_requests alpha 'alpha?before=30'
    expect_subscribers alpha 102
    if [ "$command" = digest_json ]; then
        grep -Fq '"id":"20"' "$TMP_DIR/result" || fail "дайджест потерял вторую страницу"
        ! grep -Fq '"id":"19"' "$TMP_DIR/result" || fail "дайджест включил старый пост"
    else
        grep -Eq '^@alpha[[:space:]]+102[[:space:]]+200[[:space:]]+0[[:space:]]+2$' "$TMP_DIR/result" || fail "неверные показатели сравнения после пагинации"
    fi

    # После неудачного запроса прежние сведения и посты не возвращаются.
    rm "$TG_TEST_FIXTURES/alpha"
    run_command alpha 1 1
    grep -Fq 'alpha' "$TMP_DIR/stderr" || fail "не указан недоступный канал"
    expect_requests alpha
    if [ "$command" = digest_json ]; then
        grep -Fxq '{"posts":[],"channels":{}}' "$TMP_DIR/result" || fail "дайджест вернул прежние данные после ошибки загрузки"
    else
        grep -Eq '^@alpha[[:space:]]+\?[[:space:]]+\?[[:space:]]+\?[[:space:]]+0$' "$TMP_DIR/result" || fail "сравнение вернуло прежние данные после ошибки загрузки"
    fi
done

# Нулевой лимит отклоняется до чтения сохранённой страницы и запросов.
: > "$TG_TEST_REQUESTS"
if bash "$TMP_DIR/scripts/compare_channels.sh" --channels alpha --limit 0 \
    > "$TMP_DIR/result" 2> "$TMP_DIR/stderr"; then
    fail "сравнение приняло нулевой лимит"
fi
grep -Fq -- '--limit must be a positive integer' "$TMP_DIR/stderr" || fail "нет понятной ошибки для нулевого лимита"
[ ! -s "$TG_TEST_REQUESTS" ] || fail "сравнение отправило запрос при нулевом лимите"

# У канала нет постов за выбранный день, но сведения о нём остаются.
command=digest_json
page alpha 700
post alpha 30 "$old" 300 old
run_command alpha
expect_requests alpha
expect_subscribers alpha 700
grep -Fq '"posts":[]' "$TMP_DIR/result" || fail "дайджест включил пост за другой день"
