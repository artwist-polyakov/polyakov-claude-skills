# TSV fields contain no newlines or tabs. Escape before interpolating into JSON.
function json_escape(s) {
    gsub(/[[:cntrl:]]/, " ", s)
    gsub(/[\\"]/, "\\\\&", s)
    return s
}
