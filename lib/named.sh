# BIND 설정 공용 (U-50 U-51). named.conf 와 include 된 파일(한 단계)을 합쳐 주석을 뺀 본문을 낸다
named_conf() { echo "${KISA_NAMED_CONF:-${ETC}/named.conf}"; }
named_text() {
    local c; c="$(named_conf)"; [ -r "$c" ] || return 1
    { cat "$c"; grep -oE 'include[[:space:]]+"[^"]+"' "$c" | sed -E 's/include[[:space:]]+"([^"]+)"/\1/' | while read -r f; do [ -r "$f" ] && cat "$f"; done; } |
      sed -e 's#//.*##' -e 's/#.*//' | tr '\n' ' ' | sed 's#/\*[^*]*\*/##g'
}
