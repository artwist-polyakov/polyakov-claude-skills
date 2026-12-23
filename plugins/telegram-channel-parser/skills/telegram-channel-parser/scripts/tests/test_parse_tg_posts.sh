#!/usr/bin/env bash

set -e

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$TEST_DIR/../common.sh"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tg_parser_test.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# Минимальная разметка веб-превью; все тексты синтетические.
cat > "$TMP_DIR/posts.html" <<'EOF'
<div class="tgme_widget_message_wrap"><div class="tgme_widget_message service_message js-widget_message" data-post="channel/100">
<div class="tgme_widget_message_text">Channel created</div>
</div></div>
<div class="tgme_widget_message" data-post="channel/101">
<a class="tgme_widget_message_reply" href="https://t.me/channel/100">
<div class="tgme_widget_message_text js-message_reply_text" dir="auto">Чужой текст ответа</div>
</a><div class="tgme_widget_message_text js-message_text" dir="auto">Собственный <b>текст</b></div>
</div>
<div class="tgme_widget_message" data-post="channel/102">
<div class="tgme_widget_message_text js-message_reply_text">Чужой текст</div><div class="tgme_widget_message_text js-message_text">Основной текст в той же строке</div><div class="tgme_widget_message_footer">Не текст поста</div>
</div>
<div class="tgme_widget_message" data-post="channel/103">
<div class="tgme_widget_message_text" dir="auto">Текст без js-класса</div>
</div>
<div class="tgme_widget_message" data-post="channel/104">
<div class="tgme_widget_message_text js-message_text">Начало <div class="tgme_widget_message_text_quote">Цитата <div><b>внутри</b></div> конец цитаты</div> хвост</div><div class="tgme_widget_message_footer">Не текст поста</div>
</div>
<div class="tgme_widget_message" data-post="channel/105">
<div class="tgme_widget_message_text js-message_text" dir="auto">
Начало
<div class="tgme_widget_message_text_quote">Цитата
<div><i>внутри</i></div>
конец цитаты</div>
хвост <a href="https://example.com/">ссылка</a>
</div>
</div>
<div class="tgme_widget_message" data-post="channel/106">
<div class="tgme_widget_message_text js-message_text">Начало <blockquote>Цитата</blockquote> хвост</div>
</div>
<div class="tgme_widget_message" data-post="countwithsasha/734">
<div class="message_media_not_supported_wrap">
  <div class="message_media_not_supported">
    <div class="message_media_not_supported_label">Please open Telegram to view this post</div>
  </div>
</div>
</div>
<div class="tgme_widget_message" data-post="channel/108">
<a class="tgme_widget_message_photo_wrap" style="background-image:url('https://example.com/photo.jpg')"></a>
</div>
<div class="tgme_widget_message" data-post="channel/109">
<div class="message_media_not_supported"><div class="message_media_not_supported_label">Please open Telegram to view this post</div></div>
<div class="tgme_widget_message_text js-message_text">Подпись доступна</div>
</div>
<div class="tgme_widget_message" data-post="channel/110">
<div class="tgme_widget_message_text js-message_reply_text"><time datetime="2025-01-01T00:00:00+00:00"></time></div>
<div class="tgme_widget_message_text js-message_text">Поля data-post=42 и tgme_widget_message_views</div>
<time datetime="2026-07-28T12:00:00+00:00"></time>
<span class="tgme_widget_message_views">1 234</span>
<span class="tgme_reaction"><i>👍</i>3</span>
</div>
<div class="tgme_widget_message" data-post="channel/111">
<div class="tgme_widget_message_text js-message_reply_text">Только превью ответа</div>
<div class="message_media_not_supported"><div class="message_media_not_supported_label">Please open Telegram to view this post</div></div>
</div>
<div class="tgme_widget_message" data-post="channel/113">
<div class="tgme_widget_message_text"><i class="emoji" style="background-image:url('icon.png')"><b>🚨</b></i> Текст</div><a class="tgme_widget_message_photo_wrap" style="background-image:url('photo.jpg')"></a>
<span class="tgme_reaction tgme_reaction_paid"><i class="icon icon-telegram-stars"></i>9.12K</span><span class="tgme_reaction"><tg-emoji emoji-id="123"></tg-emoji>25K</span><span class="tgme_reaction"><tg-emoji emoji-id="456"></tg-emoji>9.99K</span><span class="tgme_reaction"><tg-emoji emoji-id="789"></tg-emoji>7.78K</span>
</div>
<div class="tgme_widget_message" data-post="channel/114">
<a href="https://t.me/other/1"></a><a class="tgme_widget_message_forwarded_from_name" href="https://t.me/source/99"><span dir="auto">Канал &amp; <i>☀️</i></span></a> (<span class="tgme_widget_message_forwarded_from_author">Автор</span>)
<i class="tgme_widget_message_reply_thumb" style="background-image:url('reply.jpg')"></i><i class="tgme_widget_message_video_thumb" style="background-image:url('video.jpg')"></i>
<span class="tgme_reaction"><i>🔥</i>1.03M</span><span class="tgme_reaction"><i>❤</i>2 346</span>
<span class="tgme_reaction"><i>👍</i>7</span><span class="other"><i></i>55</span><span class="tgme_widget_message_views">100K</span>
</div>
<div class="tgme_widget_message" data-post="channel/115">
<span class="tgme_widget_message_forwarded_from_name"><span dir="auto"></span></span> (<span class="tgme_widget_message_forwarded_from_author">Автор</span>)
<div class="tgme_widget_message_text">До <tg-spoiler>секрет</tg-spoiler> <a href="https://example.com/" onclick="return confirm('Open?');"><tg-spoiler>ссылка</tg-spoiler></a> <span class="tg_spoiler"><span>старый</span></span> после</div>
</div>
<div class="tgme_widget_message" data-post="channel/112">
<div class="tgme_widget_message_text js-message_text">Длинный текст <div class="tgme_widget_message_text_quote">Цитата</div>
EOF

# Проверяем полный длинный хвост, а не только наличие последних слов.
awk 'BEGIN { for (i = 1; i <= 1000; i++) printf "Часть %d. ", i; print "Конец." }' > "$TMP_DIR/long_text"
cat "$TMP_DIR/long_text" >> "$TMP_DIR/posts.html"
printf '%s\n' '</div></div>' >> "$TMP_DIR/posts.html"

parse_posts_from_html "$TMP_DIR/posts.html" "$TMP_DIR/posts.tsv"
awk -F '\t' 'NF != 8 { exit 1 } END { if (NR != 15) exit 1 }' "$TMP_DIR/posts.tsv" \
    || fail "изменилось число постов или TSV-полей"

expect_text() {
    printf '%s\n' "$2" > "$TMP_DIR/expected_text"
    awk -F '\t' -v id="$1" '$1 == id { print $7 }' "$TMP_DIR/posts.tsv" > "$TMP_DIR/actual_text"
    cmp -s "$TMP_DIR/expected_text" "$TMP_DIR/actual_text" || fail "пост $1: $3"
}

expect_text 101 'Собственный <b>текст</b>' 'превью ответа заменило собственный текст'
expect_text 102 'Основной текст в той же строке' 'не выделен собственный блок в общей строке'
expect_text 103 'Текст без js-класса' 'потерян текст со старым набором классов'
expect_text 104 'Начало <blockquote>Цитата <b>внутри</b> конец цитаты</blockquote> хвост' 'потерян хвост или неверно закрыта вложенная цитата'
expect_text 105 'Начало <blockquote>Цитата <i>внутри</i> конец цитаты</blockquote> хвост <a href="https://example.com/">ссылка</a>' 'повреждён многострочный текст с цитатой'
expect_text 106 'Начало <blockquote>Цитата</blockquote> хвост' 'повреждён исходный blockquote'
expect_text 734 '[Текст недоступен в веб-превью Telegram: https://t.me/countwithsasha/734]' 'не сообщено о недоступном тексте'
expect_text 108 '' 'медийный пост без подписи ошибочно признан недоступным'
expect_text 109 'Подпись доступна' 'подпись заменена сообщением о неподдерживаемом медиа'
expect_text 110 'Поля data-post=42 и tgme_widget_message_views' 'текст принят за разметку следующего поста'
expect_text 111 '[Текст недоступен в веб-превью Telegram: https://t.me/channel/111]' 'превью ответа скрывает недоступность собственного текста'
expect_text 112 "Длинный текст <blockquote>Цитата</blockquote> $(cat "$TMP_DIR/long_text")" 'обрезан длинный текст после цитаты'
expect_text 115 'До <span class="tg-spoiler">секрет</span> <a href="https://example.com/"><span class="tg-spoiler">ссылка</span></a> <span class="tg-spoiler">старый</span> после' 'потеряны границы спойлеров или сохранён обработчик ссылки'

awk -F '\t' '
    $1 == 108 && $8 == "https://example.com/photo.jpg" { media_ok = 1 }
    $1 == 110 && $2 == "2026-07-28T12:00:00+00:00" && $3 == "1234" && $4 == 3 && $8 == "" { metadata_ok = 1 }
    END { exit !(media_ok && metadata_ok) }
' "$TMP_DIR/posts.tsv" || fail "потеряны метаданные или адрес медиа перешёл в следующий пост"

awk -F '\t' '
    $1 == 113 && $4 == 51890 { custom_ok = 1 }
    $1 == 114 && $4 == 1032353 && $3 == "100K" { mixed_ok = 1 }
    $1 == 115 && $4 == "" { empty_ok = 1 }
    END { exit !(custom_ok && mixed_ok && empty_ok) }
' "$TMP_DIR/posts.tsv" || fail "неверная сумма обычных, платных и пользовательских реакций"

awk -F '\t' '
    $1 == 113 && $8 == "photo.jpg" { photo_ok = 1 }
    $1 == 114 && $8 == "video.jpg" { video_ok = 1 }
    END { exit !(photo_ok && video_ok) }
' "$TMP_DIR/posts.tsv" || fail "вместо медиа выбран эмодзи или превью ответа"

awk -F '\t' '
    $1 == 114 && $5 == "Канал & ☀️" && $6 == "https://t.me/source/99" { source_ok = 1 }
    $1 == 115 && $5 == "" && $6 == "" { hidden_ok = 1 }
    END { exit !(source_ok && hidden_ok) }
' "$TMP_DIR/posts.tsv" || fail "подмена источника пересылки подписью автора или чужой ссылкой"
