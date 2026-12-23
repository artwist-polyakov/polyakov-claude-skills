# parse_tg_posts.awk — extract posts from Telegram web preview HTML
# Usage: LC_ALL=C awk -f count.awk -f text.awk -f parse_tg_posts.awk page.html
# Output: id \t date \t views \t reactions \t fwd_from \t fwd_link \t text_html \t media_url
#
# The public web preview does not include a forward count.
# fwd_from = channel name this post was forwarded from (empty if original)
# fwd_link = link to original post (empty if original)
# media_url = first image/video thumbnail URL (empty if no media)

BEGIN { OFS = "\t" }

function has_class(tag, name,    classes) {
    if (!match(tag, /class="[^"]*"/)) return 0
    classes = substr(tag, RSTART + 7, RLENGTH - 8)
    return classes ~ ("(^|[[:space:]])" name "([[:space:]]|$)")
}

# Select the post body, not a reply preview, and track its nested divs.
function collect_text(line,    tag, prefix) {
    while (match(line, /<\/?div([[:space:]][^>]*)?>/)) {
        prefix = substr(line, 1, RSTART - 1)
        tag = substr(line, RSTART, RLENGTH)
        line = substr(line, RSTART + RLENGTH)

        if (has_class(tag, "message_media_not_supported")) unsupported = 1

        if (text_depth > 0) {
            text = text prefix
            if (tag ~ /^<\/div/) {
                if (text_depth > 1) text = text (quote_div[text_depth] ? "</blockquote>" : " ")
                delete quote_div[text_depth]
                text_depth--
                if (text_depth == 0) text_done = 1
            } else {
                text_depth++
                quote_div[text_depth] = tag ~ /class="[^"]*quote[^"]*"/
                text = text (quote_div[text_depth] ? "<blockquote>" : " ")
            }
        } else if (!text_done && has_class(tag, "tgme_widget_message_text") && !has_class(tag, "js-message_reply_text")) {
            text_depth = 1
        }
    }
    if (text_depth > 0) text = text line " "
}

function print_post(    body) {
    if (id == "") return
    body = clean_text(text)
    if (body == "" && unsupported) {
        body = "[Текст недоступен в веб-превью Telegram: https://t.me/" post_path "]"
    }
    gsub(/[[:space:]]/, "", views)
    print id, date, views, (reactions == 0 ? "" : reactions), fwd_from, fwd_link, body, media_url
}

function clean_text(t,    body, tag, depth, spoiler, pre) {
    while (match(t, /<[^>]+>/)) {
        body = body substr(t, 1, RSTART - 1)
        tag = substr(t, RSTART, RLENGTH)
        t = substr(t, RSTART + RLENGTH)

        # Keep a spoiler's own closing tag even when ordinary spans are nested.
        if (tag ~ /^<(span|tg-spoiler)[ >]/) {
            spoiler[++depth] = tag ~ /tg[-_]spoiler/
            if (!spoiler[depth]) continue
            tag = "<span class=\"tg-spoiler\">"
        } else if (tag == "</span>" || tag == "</tg-spoiler>") {
            if (!depth || !spoiler[depth--]) continue
            tag = "</span>"
        }
        if (tag ~ /^<pre[ >]/) pre++
        if (tag == "</pre>") pre--
        gsub(/ (style|dir|onclick)="[^"]*"/, "", tag)
        body = body tag
    }
    t = body t
    while (depth > 0) if (spoiler[depth--]) t = t "</span>"
    while (pre-- > 0) t = t "</pre>"
    gsub(/[[:space:]]+/, " ", t)
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
    return t
}

match($0, /<div [^>]*data-post="[^"]+"[^>]*>/) {
    header = substr($0, RSTART, RLENGTH)
    print_post()
    id = ""; date = ""; views = ""; text = ""; reactions = 0; fwd_from = ""; fwd_link = ""; media_url = ""; text_depth = 0; text_done = 0; unsupported = 0
    if (has_class(header, "service_message")) next
    post_path = header
    sub(/.*data-post="/, "", post_path)
    sub(/".*/, "", post_path)
    tmp = post_path
    sub(/.*\//, "", tmp)
    if (tmp ~ /^[0-9]+$/) id = tmp
}

# The post footer comes after any reply or quote.
id != "" && /<time [^>]*datetime="/ {
    date = $0
    sub(/.*datetime="/, "", date)
    sub(/".*/, "", date)
}

id != "" && match($0, /<span [^>]*tgme_widget_message_views[^>]*>/) {
    views = substr($0, RSTART + RLENGTH)
    sub(/<.*/, "", views)
}

# A signature after the source name belongs to the author.
id != "" && match($0, /<(a|span) [^>]*tgme_widget_message_forwarded_from_name[^>]*>/) {
    tag = substr($0, RSTART, RLENGTH)
    tmp = substr($0, RSTART + RLENGTH)
    if (match(tag, /href="[^"]+"/)) fwd_link = substr(tag, RSTART + 6, RLENGTH - 7)
    sub(/<\/(span|a)>.*/, "", tmp)
    tmp = plain_text(tmp)
    gsub(/[[:space:]]+/, " ", tmp)
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", tmp)
    if (tmp != "") fwd_from = tmp
}

# Other tags on the same line can contain emoji or reply thumbnails.
id != "" && media_url == "" && match($0, /<[^>]*tgme_widget_message_(photo_wrap|video_thumb)[^>]*>/) {
    tag = substr($0, RSTART, RLENGTH)
    if (match(tag, /background-image:url\('[^']+'\)/)) {
        media_url = substr(tag, RSTART + 22, RLENGTH - 24)
    }
}

id != "" { collect_text($0) }

id != "" && /tgme_reaction/ {
    tmp = $0
    while (match(tmp, /<span [^>]*>/)) {
        tag = substr(tmp, RSTART, RLENGTH)
        tmp = substr(tmp, RSTART + RLENGTH)
        if (!has_class(tag, "tgme_reaction")) continue
        # The count follows the emoji, including custom emoji and paid stars.
        val = tmp
        sub(/<\/span>.*/, "", val)
        sub(/.*>/, "", val)
        reactions += parse_count(val)
    }
}

END {
    print_post()
}
