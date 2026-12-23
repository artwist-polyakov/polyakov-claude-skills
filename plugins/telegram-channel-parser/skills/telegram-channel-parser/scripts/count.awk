# Telegram displays counts as 1 234, 9.12K or 1.3M.
function parse_count(value,    scale) {
    gsub(/[[:space:]]/, "", value)
    if (value ~ /^[0-9]+$/) return value + 0
    if (value !~ /^[0-9]+([.][0-9]+)?[KkMm]$/) return ""
    scale = value ~ /[Kk]$/ ? 1000 : 1000000
    sub(/[KkMm]$/, "", value)
    return int(value * scale + 0.5)
}
