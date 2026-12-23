# Одна строка видимого текста для поиска и краткого дайджеста.
function plain_text(s) {
    gsub(/<br[^>]*>/, " ", s)
    gsub(/<[^>]*>/, "", s)
    gsub(/&nbsp;/, " ", s)
    gsub(/&lt;/, "<", s)
    gsub(/&gt;/, ">", s)
    gsub(/&quot;/, "\"", s)
    gsub(/&apos;|&#39;/, "'", s)
    gsub(/&#33;/, "!", s)
    gsub(/&#036;/, "$", s)
    gsub(/&amp;/, "\\&", s)
    return s
}
