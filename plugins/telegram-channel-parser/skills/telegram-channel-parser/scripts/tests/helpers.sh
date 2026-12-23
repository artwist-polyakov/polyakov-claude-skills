SCRIPT_DIR="$(cd "$TEST_DIR/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tg_latest_test.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

# Изолируем и конфигурацию, и сохранённые страницы; подменяем только сеть.
mkdir -p "$TMP_DIR/scripts" "$TMP_DIR/fixtures"
cp "$SCRIPT_DIR"/*.sh "$SCRIPT_DIR"/*.awk "$TMP_DIR/scripts/"
export TG_TEST_FIXTURES="$TMP_DIR/fixtures"
export TG_TEST_REQUESTS="$TMP_DIR/requests"
cat >> "$TMP_DIR/scripts/common.sh" <<'EOF'

tg_fetch() {
    local page="${1#"$TG_BASE_URL/"}"
    printf '%s\n' "$page" >> "$TG_TEST_REQUESTS"
    [ -f "$TG_TEST_FIXTURES/$page" ] || return 22
    cp "$TG_TEST_FIXTURES/$page" "$2"
}
EOF

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

page() {
    printf '<span class="tgme_header_counter">%s</span>\n' "$2" > "$TG_TEST_FIXTURES/$1"
    if [ -n "$3" ]; then
        printf '<a data-before="%s"></a>\n' "$3" >> "$TG_TEST_FIXTURES/$1"
    fi
}

post() {
    cat >> "$TG_TEST_FIXTURES/$1" <<EOF
<div data-post="channel/$2">
<time datetime="$3"></time>
<span class="tgme_widget_message_views">$4</span>
<div class="tgme_widget_message_text">$5</div>
</div>
EOF
}
